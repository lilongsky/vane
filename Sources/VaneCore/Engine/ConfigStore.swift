import Foundation
import Darwin

public extension Notification.Name {
    static let vaneConfigDidChange = Notification.Name("com.lilongsky.vane.configDidChange")
    static let vaneOverrideDidChange = Notification.Name("com.lilongsky.vane.overrideDidChange")
}

public struct VaneStatusSnapshot: Codable, Equatable, Sendable {
    public var updatedAt: Date
    public var pid: Int32
    public var rssKB: UInt64
    public var hardware: HardwareIdentity
    public var snapshot: ThermalSnapshot
    public var decision: ControlDecision
    public var helper: HelperStatus
    public var overrideState: OverrideState?

    public init(
        updatedAt: Date = Date(),
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        rssKB: UInt64 = 0,
        hardware: HardwareIdentity,
        snapshot: ThermalSnapshot,
        decision: ControlDecision,
        helper: HelperStatus,
        overrideState: OverrideState?
    ) {
        self.updatedAt = updatedAt
        self.pid = pid
        self.rssKB = rssKB
        self.hardware = hardware
        self.snapshot = snapshot
        self.decision = decision
        self.helper = helper
        self.overrideState = overrideState
    }
}

public enum VaneIPCCommand: Equatable, Sendable {
    case ping
    case status
    case reloadConfig
    case clearOverride
    case resume
    case setOverride(mode: String, minutes: Double?)

    public var wireLine: String {
        switch self {
        case .ping:
            return "PING"
        case .status:
            return "STATUS"
        case .reloadConfig:
            return "RELOAD"
        case .clearOverride:
            return "CLEAR_OVERRIDE"
        case .resume:
            return "RESUME"
        case .setOverride(let mode, let minutes):
            if let minutes {
                return "OVERRIDE \(mode) \(minutes)"
            }
            return "OVERRIDE \(mode)"
        }
    }

    public static func parse(_ line: String) -> VaneIPCCommand? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let verb = parts.first?.uppercased() else { return nil }
        switch verb {
        case "PING":
            return .ping
        case "STATUS":
            return .status
        case "RELOAD":
            return .reloadConfig
        case "CLEAR_OVERRIDE":
            return .clearOverride
        case "RESUME":
            return .resume
        case "OVERRIDE":
            guard parts.count >= 2 else { return nil }
            let mode = parts[1]
            if mode.hasPrefix("fixed:") {
                let raw = String(mode.dropFirst("fixed:".count))
                guard let rpm = Double(raw), rpm.isFinite, rpm >= 0, rpm <= 15000 else {
                    return nil
                }
            }
            var minutes: Double? = nil
            if parts.count >= 3 {
                guard let m = Double(parts[2]), m.isFinite, m > 0 else {
                    return nil
                }
                minutes = m
            }
            return .setOverride(mode: mode, minutes: minutes)
        default:
            return nil
        }
    }
}

public final class ConfigStore: @unchecked Sendable {
    public static var defaultDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Vane", isDirectory: true)
    }

    public let baseDirectory: URL
    public let configURL: URL
    public let statusURL: URL
    public let overrideURL: URL
    public let socketURL: URL
    public let lockURL: URL

    private let lock = NSLock()
    private var lastStatusWriteAt: Date?

    public init(baseDirectory: URL = ConfigStore.defaultDirectory) {
        self.baseDirectory = baseDirectory
        self.configURL = baseDirectory.appendingPathComponent("config.json", isDirectory: false)
        self.statusURL = baseDirectory.appendingPathComponent("status.json", isDirectory: false)
        self.overrideURL = baseDirectory.appendingPathComponent("override.json", isDirectory: false)
        self.socketURL = baseDirectory.appendingPathComponent("vane.sock", isDirectory: false)
        self.lockURL = baseDirectory.appendingPathComponent("vane.lock", isDirectory: false)
    }

    public func acquireInstanceLock() -> VaneInstanceLock? {
        let instanceLock = VaneInstanceLock(lockURL: lockURL)
        return instanceLock.acquire() ? instanceLock : nil
    }

    // MARK: - Config Persistence

    public func loadConfig(
        fallbackHardware: HardwareIdentity,
        fans: [FanReading] = [],
        saveIfMissing: Bool = false
    ) -> VaneConfig {
        lock.lock()
        let url = configURL
        lock.unlock()

        let defaults = TopologyProfiles.defaultConfig(for: fallbackHardware, fans: fans)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if saveIfMissing {
                try? saveConfig(defaults, notify: false)
            }
            return defaults
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = makeDecoder()
            let decoded = try decoder.decode(VaneConfig.self, from: data)
            let sanitized = TopologyProfiles.sanitizedConfig(
                decoded,
                fallbackTopology: fallbackHardware.detectedTopology,
                fans: fans
            )
            if saveIfMissing && decoded.schemaVersion < sanitized.schemaVersion {
                try? saveConfig(sanitized, notify: false)
            }
            return sanitized
        } catch {
            return defaults
        }
    }

    public func saveConfig(_ config: VaneConfig, notify: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        try ensureDirectoryLocked()
        let cleaned = TopologyProfiles.sanitizedConfig(
            config,
            fallbackTopology: config.topologyOverride ?? .compactSingleFanDesktop
        )
        let data = try makeEncoder().encode(cleaned)
        try data.write(to: configURL, options: .atomic)
        if notify {
            DistributedNotificationCenter.default().post(name: .vaneConfigDidChange, object: nil)
        }
    }

    // MARK: - Status Snapshot Persistence (Throttled Read-Only Cache)

    public func saveStatus(
        _ status: VaneStatusSnapshot,
        minInterval: TimeInterval = 2.0,
        force: Bool = false
    ) {
        lock.lock()
        if !force, let last = lastStatusWriteAt, status.updatedAt.timeIntervalSince(last) < minInterval {
            lock.unlock()
            return
        }
        lastStatusWriteAt = status.updatedAt
        do {
            try ensureDirectoryLocked()
            let data = try makeEncoder().encode(status)
            try data.write(to: statusURL, options: .atomic)
        } catch {
            // Non-fatal cache write error
        }
        lock.unlock()
    }

    public func loadStatus() -> VaneStatusSnapshot? {
        guard FileManager.default.fileExists(atPath: statusURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: statusURL)
            return try makeDecoder().decode(VaneStatusSnapshot.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Override File Persistence

    public func saveOverride(_ overrideState: OverrideState?, notify: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        try ensureDirectoryLocked()
        if let state = overrideState {
            let data = try makeEncoder().encode(state)
            try data.write(to: overrideURL, options: .atomic)
        } else if FileManager.default.fileExists(atPath: overrideURL.path) {
            try FileManager.default.removeItem(at: overrideURL)
        }
        if notify {
            DistributedNotificationCenter.default().post(name: .vaneOverrideDidChange, object: nil)
        }
    }

    public func loadOverride(now: Date = Date()) -> OverrideState? {
        guard FileManager.default.fileExists(atPath: overrideURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: overrideURL)
            let state = try makeDecoder().decode(OverrideState.self, from: data)
            if let expiresAt = state.expiresAt, now >= expiresAt {
                try? FileManager.default.removeItem(at: overrideURL)
                return nil
            }
            return state
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func ensureDirectoryLocked() throws {
        if !FileManager.default.fileExists(atPath: baseDirectory.path) {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - Local User UNIX Domain Socket IPC (vanectl <-> Vane.app)

public final class VaneIPCServer: @unchecked Sendable {
    private let socketURL: URL
    private let queue = DispatchQueue(label: "com.lilongsky.vane.ipc", qos: .utility)
    private var serverFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private let handler: (VaneIPCCommand) -> String

    public init(socketURL: URL, handler: @escaping (VaneIPCCommand) -> String) {
        self.socketURL = socketURL
        self.handler = handler
    }

    deinit {
        stop()
    }

    @discardableResult
    public func start() -> Bool {
        stop()
        let parent = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        // Never clobber an already-running live IPC server
        if FileManager.default.fileExists(atPath: socketURL.path),
           VaneIPCClient.send(.ping, socketURL: socketURL, timeoutSeconds: 0.15) == "PONG" {
            return false
        }
        unlink(socketURL.path)

        guard socketURL.path.utf8.count < 100 else { return false }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let sunPathSize = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self)
            socketURL.path.withCString { cStr in
                _ = strncpy(raw, cStr, sunPathSize - 1)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            return false
        }

        chmod(socketURL.path, 0o600)
        serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler { [fd] in
            Darwin.close(fd)
        }
        readSource = source
        source.resume()
        return true
    }

    public func stop() {
        let wasActive = (readSource != nil || serverFD >= 0)
        if let source = readSource {
            source.cancel()
            readSource = nil
            serverFD = -1
        } else if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        if wasActive {
            unlink(socketURL.path)
        }
    }

    private func acceptPendingConnections() {
        guard serverFD >= 0 else { return }
        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(serverFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                break
            }
            handleClient(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        // Clear inherited O_NONBLOCK from listening socket so large >8KB responses don't truncate on EAGAIN
        let cFlags = fcntl(clientFD, F_GETFL, 0)
        if cFlags >= 0 {
            _ = fcntl(clientFD, F_SETFL, cFlags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var sndBuf: Int32 = 65536
        setsockopt(clientFD, SOL_SOCKET, SO_SNDBUF, &sndBuf, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = recv(clientFD, &buffer, buffer.count - 1, 0)
        guard n > 0 else { return }
        let request = String(bytes: buffer[0..<n], encoding: .utf8) ?? ""
        let response: String
        if let cmd = VaneIPCCommand.parse(request) {
            response = handler(cmd) + "\n"
        } else {
            response = "ERR unknown_command\n"
        }
        _ = VaneIPCWire.sendAll(fd: clientFD, text: response, timeoutMs: 500)
    }
}

private enum VaneIPCWire {
    static func sendAll(fd: Int32, text: String, timeoutMs: Int32) -> Bool {
        let utf8 = Array(text.utf8)
        guard !utf8.isEmpty else { return true }
        return utf8.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            var sent = 0
            while sent < utf8.count {
                let wrote = Darwin.send(fd, base.advanced(by: sent), utf8.count - sent, 0)
                if wrote > 0 {
                    sent += wrote
                    continue
                }
                if wrote < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ready = poll(&pfd, 1, timeoutMs)
                    if ready > 0 {
                        continue
                    }
                }
                return false
            }
            return true
        }
    }
}

public enum VaneIPCClient {
    public static func send(
        _ command: VaneIPCCommand,
        socketURL: URL = ConfigStore.defaultDirectory.appendingPathComponent("vane.sock"),
        timeoutSeconds: Double = 0.8
    ) -> String? {
        guard socketURL.path.utf8.count < 100 else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let totalUsec = Int(max(50_000, timeoutSeconds * 1_000_000))
        var tv = timeval(tv_sec: totalUsec / 1_000_000, tv_usec: Int32(totalUsec % 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let sunPathSize = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self)
            socketURL.path.withCString { cStr in
                _ = strncpy(raw, cStr, sunPathSize - 1)
            }
        }

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let wire = command.wireLine + "\n"
        let timeoutMs = Int32(max(100, timeoutSeconds * 1000))
        guard VaneIPCWire.sendAll(fd: fd, text: wire, timeoutMs: timeoutMs) else { return nil }

        var result = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 {
                result.append(buf, count: n)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        return String(data: result, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func fetchLiveStatus(
        socketURL: URL = ConfigStore.defaultDirectory.appendingPathComponent("vane.sock")
    ) -> VaneStatusSnapshot? {
        guard let raw = send(.status, socketURL: socketURL),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(VaneStatusSnapshot.self, from: data)
    }
}

// MARK: - Single-Instance Advisory File Lock (flock)

public final class VaneInstanceLock: @unchecked Sendable {
    public let lockURL: URL
    private let lock = NSLock()
    private var fd: Int32 = -1

    public init(lockURL: URL = ConfigStore.defaultDirectory.appendingPathComponent("vane.lock", isDirectory: false)) {
        self.lockURL = lockURL
    }

    deinit {
        release()
    }

    @discardableResult
    public func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 { return true }

        let parent = lockURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let opened = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard opened >= 0 else { return false }
        if flock(opened, LOCK_EX | LOCK_NB) != 0 {
            Darwin.close(opened)
            return false
        }
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = ftruncate(opened, 0)
        pidStr.withCString { cStr in
            _ = write(opened, cStr, strlen(cStr))
        }
        fd = opened
        return true
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        Darwin.close(fd)
        fd = -1
    }
}
