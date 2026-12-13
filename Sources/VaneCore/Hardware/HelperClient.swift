import Darwin
import Foundation

public struct HelperFanInfo: Codable, Equatable, Sendable {
    public var index: Int
    public var minRPM: Double
    public var maxRPM: Double
    public var actualRPM: Double
    public var targetRPM: Double
    public var mode: FanControlModeKind
    public var modeKnown: Bool
    public var dataType: String

    public init(
        index: Int,
        minRPM: Double,
        maxRPM: Double,
        actualRPM: Double,
        targetRPM: Double,
        mode: FanControlModeKind,
        modeKnown: Bool = true,
        dataType: String
    ) {
        self.index = index
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.actualRPM = actualRPM
        self.targetRPM = targetRPM
        self.mode = mode
        self.modeKnown = modeKnown
        self.dataType = dataType
    }
}

public final class HelperClient: HelperControlling, @unchecked Sendable {
    public static let defaultSocketPath = "/var/run/com.lilongsky.vane.helper.sock"

    public let socketPath: String
    public let requireRootPeer: Bool
    private let timeoutMs: Int32
    private let lock = NSLock()

    public init(
        socketPath: String = HelperClient.defaultSocketPath,
        timeoutSeconds: TimeInterval = 0.5,
        requireRootPeer: Bool? = nil
    ) {
        self.socketPath = socketPath
        self.timeoutMs = max(100, Int32((timeoutSeconds * 1000.0).rounded()))
        self.requireRootPeer = requireRootPeer ?? (socketPath == HelperClient.defaultSocketPath)
    }

    public func ping() -> HelperStatus {
        guard let reply = sendCommand("PING") else {
            return HelperStatus(
                reachable: false,
                version: 0,
                fanCount: 0,
                manualMask: 0,
                watchdogSeconds: 30,
                message: "Helper socket unavailable at \(socketPath)"
            )
        }
        return Self.parsePingReply(reply)
    }

    public func info() -> [HelperFanInfo]? {
        guard let reply = sendCommand("INFO") else { return nil }
        return Self.parseInfoReply(reply)
    }

    public func setFanRPM(fanIndex: Int, rpm: Double) -> Bool {
        guard fanIndex >= 0, rpm.isFinite else { return false }
        let rounded = Int(rpm.rounded())
        guard let reply = sendCommand("SET \(fanIndex) \(rounded)") else { return false }
        let parts = reply.split(separator: " ")
        guard parts.count == 4,
              parts[0] == "OK",
              parts[1] == "SET",
              let echoedIndex = Int(parts[2]),
              echoedIndex == fanIndex,
              let echoedRPM = Double(parts[3]),
              echoedRPM.isFinite else {
            return false
        }
        return true
    }

    public func restoreAutomatic(fanIndex: Int?) -> Bool {
        let cmd: String
        let expectedReply: String
        if let idx = fanIndex {
            guard idx >= 0 else { return false }
            cmd = "AUTO \(idx)"
            expectedReply = "OK AUTO \(idx)"
        } else {
            cmd = "AUTO ALL"
            expectedReply = "OK AUTO ALL"
        }
        guard let reply = sendCommand(cmd) else { return false }
        return reply == expectedReply
    }

    public func heartbeat() -> Bool {
        guard let reply = sendCommand("HEARTBEAT") else { return false }
        return reply == "OK HEARTBEAT"
    }

    public func setWatchdog(seconds: Int) -> Bool {
        let clamped = max(10, min(120, seconds))
        guard let reply = sendCommand("WATCHDOG \(clamped)") else { return false }
        let parts = reply.split(separator: " ")
        return parts.count == 3 && parts[0] == "OK" && parts[1] == "WATCHDOG" && Int(parts[2]) == clamped
    }

    public static func isUpgradeRecommended(_ status: HelperStatus) -> Bool {
        status.reachable && (status.version < 2 || status.message.contains("upgrade_recommended"))
    }

    // MARK: - Reply Parsers

    public static func parsePingReply(_ reply: String) -> HelperStatus {
        let parts = reply.split(separator: " ")
        guard parts.count >= 3, parts[0] == "OK", parts[1] == "VANE_HELPER", let version = Int(parts[2]) else {
            return HelperStatus(reachable: false, message: reply)
        }
        var buildTag: String?
        var fans = 0
        var mask: UInt32 = 0
        var watchdog = 30

        for part in parts.dropFirst(3) {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "build":
                buildTag = String(kv[1])
            case "fans":
                fans = Int(kv[1]) ?? 0
            case "manual_mask":
                mask = UInt32(kv[1]) ?? 0
            case "watchdog":
                watchdog = Int(kv[1]) ?? 30
            default:
                break
            }
        }

        let needsUpgrade = version < 2 || buildTag != "r4"
        let msg = needsUpgrade ? "upgrade_recommended: \(reply)" : reply

        return HelperStatus(
            reachable: true,
            version: version,
            fanCount: fans,
            manualMask: mask,
            watchdogSeconds: watchdog,
            message: msg
        )
    }

    public static func parseInfoReply(_ reply: String) -> [HelperFanInfo]? {
        let parts = reply.split(separator: " ")
        guard parts.count >= 3, parts[0] == "OK", parts[1] == "INFO" else {
            return nil
        }
        var fans: [HelperFanInfo] = []
        for part in parts.dropFirst(2) {
            guard part.hasPrefix("f"), let eqIdx = part.firstIndex(of: "=") else { continue }
            let idxStr = part[part.index(after: part.startIndex)..<eqIdx]
            guard let fanIdx = Int(idxStr) else { continue }
            let vals = part[part.index(after: eqIdx)...].split(separator: ":", omittingEmptySubsequences: false)
            guard vals.count >= 6 else { continue }
            let minRPM = Double(vals[0]) ?? 0
            let maxRPM = Double(vals[1]) ?? 6000
            let acRPM = Double(vals[2]) ?? 0
            let tgRPM = Double(vals[3]) ?? 0
            let modeInt = Int(vals[4]) ?? -1
            let modeKnown = modeInt >= 0
            let mode: FanControlModeKind = (modeInt == 0) ? .automatic : .manual
            let dtype = String(vals[5])

            fans.append(
                HelperFanInfo(
                    index: fanIdx,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    actualRPM: acRPM,
                    targetRPM: tgRPM,
                    mode: mode,
                    modeKnown: modeKnown,
                    dataType: dtype
                )
            )
        }
        return fans
    }

    // MARK: - POSIX UNIX Socket I/O

    private func sendCommand(_ command: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        var st = stat()
        guard Darwin.lstat(socketPath, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFSOCK else {
            return nil
        }
        if requireRootPeer {
            // Socket must be owned by either root or current UID, group wheel (0), and not world-writable
            let uid = getuid()
            guard (st.st_uid == 0 || st.st_uid == uid),
                  (st.st_mode & S_IWOTH) == 0 else {
                return nil
            }
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(
            tv_sec: __darwin_time_t(timeoutMs / 1000),
            tv_usec: __darwin_suseconds_t((timeoutMs % 1000) * 1000)
        )
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxSunPath else { return nil }

        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (idx, byte) in pathBytes.enumerated() {
                raw[idx] = UInt8(bitPattern: byte)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + pathBytes.count)
        let connectRC = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, addrLen)
            }
        }
        guard connectRC == 0 else { return nil }

        if requireRootPeer {
            var peerUID: uid_t = uid_t.max
            var peerGID: gid_t = gid_t.max
            guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == 0 else {
                return nil
            }
        }

        let payload = Array((command + "\n").utf8)
        var sent = 0
        while sent < payload.count {
            let n = payload.withUnsafeBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: sent), payload.count - sent, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return nil }
            sent += n
        }

        var responseBytes: [UInt8] = []
        responseBytes.reserveCapacity(128)
        var buf = [UInt8](repeating: 0, count: 512)

        while responseBytes.count < 4096 {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, timeoutMs)
            if pr < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if pr == 0 {
                return nil
            }
            let n = buf.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            responseBytes.append(contentsOf: buf.prefix(n))
            if responseBytes.contains(0x0A) {
                break
            }
        }

        guard !responseBytes.isEmpty else { return nil }
        let line = String(decoding: responseBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }
}
