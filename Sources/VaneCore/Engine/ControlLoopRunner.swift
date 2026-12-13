import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt

public enum RunnerLifecycleState: String, Sendable {
    case stopped
    case running
    case sleeping
}

public struct TelemetryHistoryPoint: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var cpuHotC: Double
    public var gpuHotC: Double
    public var rpm0: Double
    public var targetRPM0: Double

    public init(timestamp: Date, cpuHotC: Double, gpuHotC: Double, rpm0: Double, targetRPM0: Double) {
        self.timestamp = timestamp
        self.cpuHotC = cpuHotC
        self.gpuHotC = gpuHotC
        self.rpm0 = rpm0
        self.targetRPM0 = targetRPM0
    }
}

public final class ControlLoopRunner: @unchecked Sendable {
    public let hardware: HardwareProviding
    public let helper: HelperControlling
    public let engine: ThermalEngine
    public let configStore: ConfigStore

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.lilongsky.vane.control-loop", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()

    private var timer: DispatchSourceTimer?
    private var ipcServer: VaneIPCServer?
    private var lifecycleState: RunnerLifecycleState = .stopped
    private var runGeneration: UInt64 = 0

    // IOKit sleep/wake power management observer
    private var sleepRootPort: io_connect_t = 0
    private var sleepNotifyPort: IONotificationPortRef?
    private var sleepNotifier: io_object_t = 0

    // App Nap prevention token while actively controlling manual fans
    private var appNapActivity: NSObjectProtocol?

    private var config: VaneConfig
    private var latestSnapshot: ThermalSnapshot?
    private var latestDecision: ControlDecision?
    private var latestHelperStatus: HelperStatus = HelperStatus(reachable: false, message: "not_checked")
    private var historyRing: [TelemetryHistoryPoint] = []
    private let maxHistoryCount: Int

    private var lastHelperActivityAt: Date?
    private var lastHelperPingAt: Date?
    private var ackedManualFanIndices: Set<Int> = []
    private var potentiallyOwnedFanIndices: Set<Int> = []
    private var pendingRestoreFanIndices: Set<Int> = []
    private var pendingRestoreAll: Bool = false
    private var writeSuspended: Bool = false

    private var tickHandler: ((ThermalSnapshot, ControlDecision, HelperStatus) -> Void)?
    private var configObserver: NSObjectProtocol?
    private var overrideObserver: NSObjectProtocol?

    public init(
        hardware: HardwareProviding,
        helper: HelperControlling,
        engine: ThermalEngine = ThermalEngine(),
        configStore: ConfigStore = ConfigStore(),
        maxHistoryCount: Int = 60
    ) {
        self.hardware = hardware
        self.helper = helper
        self.engine = engine
        self.configStore = configStore
        self.maxHistoryCount = max(10, maxHistoryCount)

        queue.setSpecific(key: queueKey, value: 1)

        let initialSnap = hardware.sampleSnapshot()
        self.config = configStore.loadConfig(
            fallbackHardware: initialSnap.hardware,
            fans: initialSnap.fans,
            saveIfMissing: false
        )
        if let savedOverride = configStore.loadOverride(now: initialSnap.timestamp) {
            self.engine.setOverride(savedOverride)
        }
        self.historyRing.reserveCapacity(self.maxHistoryCount)
    }

    deinit {
        stop(restoreAutomaticOnExit: false)
    }

    public var currentLifecycleState: RunnerLifecycleState {
        lock.lock()
        defer { lock.unlock() }
        return lifecycleState
    }

    // MARK: - Lifecycle

    public func start(
        startIPCServer: Bool = true,
        intervalSeconds: TimeInterval = 1.0,
        observeSleepWake: Bool = true,
        immediateFirstTick: Bool = true
    ) {
        lock.lock()
        if lifecycleState == .running {
            lock.unlock()
            return
        }
        lifecycleState = .running
        runGeneration &+= 1
        let gen = runGeneration

        if startIPCServer && ipcServer == nil {
            let server = VaneIPCServer(socketURL: configStore.socketURL) { [weak self] command in
                guard let self else { return "ERR stopped" }
                return self.handleIPC(command)
            }
            if server.start() {
                ipcServer = server
            }
        }

        let center = DistributedNotificationCenter.default()
        if configObserver == nil {
            configObserver = center.addObserver(forName: .vaneConfigDidChange, object: nil, queue: nil) { [weak self] _ in
                self?.reloadConfig()
            }
        }
        if overrideObserver == nil {
            overrideObserver = center.addObserver(forName: .vaneOverrideDidChange, object: nil, queue: nil) { [weak self] _ in
                self?.reloadOverrideFromDisk()
            }
        }

        if observeSleepWake {
            registerPowerNotificationsLocked()
        }

        timer?.cancel()
        let timerSource = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(100, Int((intervalSeconds * 1000.0).rounded()))
        let deadline: DispatchTime = immediateFirstTick ? .now() : (.now() + .milliseconds(intervalMs))
        timerSource.schedule(
            deadline: deadline,
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(50)
        )
        timerSource.setEventHandler { [weak self] in
            self?.performTick(expectedGeneration: gen)
        }
        timer = timerSource
        lock.unlock()

        timerSource.resume()
    }

    public func stop(restoreAutomaticOnExit: Bool = true) {
        lock.lock()
        let wasActive = (lifecycleState != .stopped)
        lifecycleState = .stopped
        runGeneration &+= 1

        timer?.cancel()
        timer = nil

        ipcServer?.stop()
        ipcServer = nil

        deregisterPowerNotificationsLocked()

        let center = DistributedNotificationCenter.default()
        if let obs = configObserver {
            center.removeObserver(obs)
            configObserver = nil
        }
        if let obs = overrideObserver {
            center.removeObserver(obs)
            overrideObserver = nil
        }
        endAppNapActivityLocked()
        lock.unlock()

        // Drain behind any in-flight tick on `queue`, then check ownership & restore AUTO ALL.
        let drainAndRestore = { [self] in
            lock.lock()
            let anyOwned = !ackedManualFanIndices.isEmpty
                || !potentiallyOwnedFanIndices.isEmpty
                || !pendingRestoreFanIndices.isEmpty
                || pendingRestoreAll
            let needsRestore = restoreAutomaticOnExit && (wasActive || anyOwned)
            lock.unlock()

            if needsRestore {
                let ok = helper.restoreAutomatic(fanIndex: nil)
                lock.lock()
                if ok {
                    ackedManualFanIndices.removeAll()
                    potentiallyOwnedFanIndices.removeAll()
                    pendingRestoreFanIndices.removeAll()
                    pendingRestoreAll = false
                } else {
                    pendingRestoreAll = true
                    latestHelperStatus = HelperStatus(
                        reachable: false,
                        version: latestHelperStatus.version,
                        fanCount: latestHelperStatus.fanCount,
                        manualMask: latestHelperStatus.manualMask,
                        watchdogSeconds: latestHelperStatus.watchdogSeconds,
                        message: "command_failed:restore_auto"
                    )
                }
                lock.unlock()
            } else {
                lock.lock()
                ackedManualFanIndices.removeAll()
                potentiallyOwnedFanIndices.removeAll()
                pendingRestoreFanIndices.removeAll()
                pendingRestoreAll = false
                lock.unlock()
            }
        }

        if DispatchQueue.getSpecific(key: queueKey) != nil {
            drainAndRestore()
        } else {
            queue.sync(execute: drainAndRestore)
        }
    }

    // MARK: - Sleep / Wake Handlers

    public func handleWillSleep() {
        lock.lock()
        guard lifecycleState != .stopped else {
            lock.unlock()
            return
        }
        lifecycleState = .sleeping
        runGeneration &+= 1
        endAppNapActivityLocked()
        lock.unlock()

        engine.prepareForSleep()

        // Run synchronously on `queue` so any in-flight tick completes BEFORE we read ownership and issue AUTO ALL.
        let release = { [self] in
            lock.lock()
            let shouldRestore = !ackedManualFanIndices.isEmpty
                || !potentiallyOwnedFanIndices.isEmpty
                || !pendingRestoreFanIndices.isEmpty
                || pendingRestoreAll
            lock.unlock()

            if shouldRestore {
                let ok = helper.restoreAutomatic(fanIndex: nil)
                lock.lock()
                if ok {
                    ackedManualFanIndices.removeAll()
                    potentiallyOwnedFanIndices.removeAll()
                    pendingRestoreFanIndices.removeAll()
                    pendingRestoreAll = false
                } else {
                    pendingRestoreAll = true
                }
                lock.unlock()
            }
        }

        if DispatchQueue.getSpecific(key: queueKey) != nil {
            release()
        } else {
            queue.sync(execute: release)
        }
    }

    public func handleDidWake() {
        lock.lock()
        guard lifecycleState != .stopped else {
            lock.unlock()
            return
        }
        lifecycleState = .running
        runGeneration &+= 1
        let gen = runGeneration
        timer?.cancel()
        let timerSource = DispatchSource.makeTimerSource(queue: queue)
        timerSource.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(50))
        timerSource.setEventHandler { [weak self] in
            self?.performTick(expectedGeneration: gen)
        }
        timer = timerSource
        lock.unlock()

        engine.notifyDidWake()
        timerSource.resume()
        queue.async { [weak self] in
            self?.performTick(expectedGeneration: gen)
        }
    }

    // MARK: - Configuration & Overrides

    public func currentConfig() -> VaneConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    public func updateConfig(_ newConfig: VaneConfig, save: Bool = true) {
        let hw = hardware.hardwareIdentity()
        let fans = latestFans()
        let sanitized = TopologyProfiles.sanitizedConfig(newConfig, fallbackTopology: hw.detectedTopology, fans: fans)
        lock.lock()
        config = sanitized
        lock.unlock()

        engine.resetFilters()
        if save {
            try? configStore.saveConfig(sanitized, notify: false)
        }
    }

    public func reloadConfig() {
        let hw = hardware.hardwareIdentity()
        let fans = latestFans()
        let loaded = configStore.loadConfig(fallbackHardware: hw, fans: fans, saveIfMissing: false)
        lock.lock()
        config = loaded
        lock.unlock()
        engine.resetFilters()
    }

    public func reloadOverrideFromDisk() {
        let loaded = configStore.loadOverride()
        engine.setOverride(loaded)
    }

    public func setOverride(mode: String, durationSeconds: TimeInterval?, persist: Bool = true) {
        let now = Date()
        engine.setOverride(mode: mode, durationSeconds: durationSeconds, now: now)
        if persist {
            try? configStore.saveOverride(engine.currentOverride(at: now), notify: false)
        }
    }

    public func clearOverride(persist: Bool = true) {
        engine.clearOverride()
        if persist {
            try? configStore.saveOverride(nil, notify: false)
        }
    }

    public func setTickHandler(_ handler: ((ThermalSnapshot, ControlDecision, HelperStatus) -> Void)?) {
        lock.lock()
        tickHandler = handler
        lock.unlock()
    }

    /// Suspends manual fan writes (e.g., during privileged helper uninstall) and restores Apple Automatic on `queue`.
    public func setWriteSuspended(_ suspended: Bool) {
        lock.lock()
        writeSuspended = suspended
        if suspended {
            endAppNapActivityLocked()
        }
        lock.unlock()

        if suspended {
            let release = { [self] in
                lock.lock()
                let anyOwned = !ackedManualFanIndices.isEmpty
                    || !potentiallyOwnedFanIndices.isEmpty
                    || !pendingRestoreFanIndices.isEmpty
                    || pendingRestoreAll
                lock.unlock()
                if anyOwned {
                    let ok = helper.restoreAutomatic(fanIndex: nil)
                    lock.lock()
                    if ok {
                        ackedManualFanIndices.removeAll()
                        potentiallyOwnedFanIndices.removeAll()
                        pendingRestoreFanIndices.removeAll()
                        pendingRestoreAll = false
                    } else {
                        pendingRestoreAll = true
                    }
                    lock.unlock()
                }
                engine.resetFilters()
            }
            if DispatchQueue.getSpecific(key: queueKey) != nil {
                release()
            } else {
                queue.sync(execute: release)
            }
        } else {
            engine.resetFilters()
            triggerTickAsync()
        }
    }

    // MARK: - Telemetry & History Accessors

    public func latestState() -> (snapshot: ThermalSnapshot?, decision: ControlDecision?, helper: HelperStatus) {
        lock.lock()
        defer { lock.unlock() }
        return (latestSnapshot, latestDecision, latestHelperStatus)
    }

    public func recentHistory() -> [TelemetryHistoryPoint] {
        lock.lock()
        defer { lock.unlock() }
        return historyRing
    }

    public static func currentProcessRSSKB() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return info.resident_size / 1024
    }

    // MARK: - Single Tick Execution

    public func triggerTickAsync() {
        lock.lock()
        guard lifecycleState == .running else {
            lock.unlock()
            return
        }
        let gen = runGeneration
        lock.unlock()

        queue.async { [weak self] in
            self?.performTick(expectedGeneration: gen)
        }
    }

    @discardableResult
    public func performTick(expectedGeneration: UInt64? = nil) -> (snapshot: ThermalSnapshot, decision: ControlDecision, helper: HelperStatus) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return executeTickOnQueue(expectedGeneration: expectedGeneration)
        } else {
            return queue.sync {
                executeTickOnQueue(expectedGeneration: expectedGeneration)
            }
        }
    }

    private func executeTickOnQueue(expectedGeneration: UInt64?) -> (snapshot: ThermalSnapshot, decision: ControlDecision, helper: HelperStatus) {
        lock.lock()
        let generationMatches = expectedGeneration.map { $0 == runGeneration } ?? true
        guard lifecycleState == .running && generationMatches else {
            let fallbackSnap = latestSnapshot ?? hardware.sampleSnapshot()
            let fallbackDec = latestDecision ?? ThermalEngine().evaluate(snapshot: fallbackSnap, config: config)
            let fallbackHelper = latestHelperStatus
            lock.unlock()
            return (fallbackSnap, fallbackDec, fallbackHelper)
        }
        let activeConfig = config
        let isSuspended = writeSuspended
        var ackedFans = ackedManualFanIndices
        var potentiallyOwned = potentiallyOwnedFanIndices
        var pendingRestoreFans = pendingRestoreFanIndices
        var needsRestoreAll = pendingRestoreAll
        let prevPingAt = lastHelperPingAt
        let prevActivityAt = lastHelperActivityAt
        lock.unlock()

        let snapshot = hardware.sampleSnapshot()

        // Re-check lifecycle & generation after hardware sampling before issuing any commands
        lock.lock()
        let stillRunning = (lifecycleState == .running) && (expectedGeneration.map { $0 == runGeneration } ?? true)
        let suspendedNow = writeSuspended || isSuspended
        lock.unlock()
        if !stillRunning {
            return (snapshot, ThermalEngine().evaluate(snapshot: snapshot, config: activeConfig), latestHelperStatus)
        }

        // Reconcile actual helper manual ownership via PING manualMask (and INFO if HelperClient)
        var reconciledPing: HelperStatus?
        let needsReconcile = !potentiallyOwned.subtracting(ackedFans).isEmpty || !pendingRestoreFans.isEmpty
        if needsReconcile {
            let p = helper.ping()
            reconciledPing = p
            let infoFans = (helper as? HelperClient)?.info()
            Self.reconcilePendingOwnership(
                pingStatus: p,
                infoFans: infoFans,
                fanCount: snapshot.fans.count,
                ackedFans: &ackedFans,
                potentiallyOwned: &potentiallyOwned,
                pendingRestoreFans: &pendingRestoreFans
            )
        }

        var decision = engine.evaluate(snapshot: snapshot, config: activeConfig)
        let isPassiveOrAuto = (
            suspendedNow
            || decision.topology == .fanlessPassive
            || snapshot.fans.isEmpty
            || decision.reason == "apple_auto"
            || decision.reason == "auto_fallback_invalid_telemetry"
            || decision.reason == "wake_settling"
        )

        var wroteOrHeartbeated = false
        var helperFailure = false
        var failureDetail: String?
        var anyWriteFailed = false
        var newActivityAt = prevActivityAt

        if isPassiveOrAuto {
            if !ackedFans.isEmpty || !potentiallyOwned.isEmpty || !pendingRestoreFans.isEmpty || needsRestoreAll {
                let ok = helper.restoreAutomatic(fanIndex: nil)
                if ok {
                    ackedFans.removeAll()
                    potentiallyOwned.removeAll()
                    pendingRestoreFans.removeAll()
                    needsRestoreAll = false
                    engine.resetFilters()
                } else {
                    needsRestoreAll = true
                    helperFailure = true
                    failureDetail = "command_failed:restore_auto"
                }
            }
        } else {
            // 0. If a prior AUTO ALL failed, confirm AUTO ALL first before resuming active/safety control
            if needsRestoreAll {
                if helper.restoreAutomatic(fanIndex: nil) {
                    ackedFans.removeAll()
                    potentiallyOwned.removeAll()
                    pendingRestoreFans.removeAll()
                    needsRestoreAll = false
                    engine.resetFilters()
                    decision = engine.evaluate(snapshot: snapshot, config: activeConfig)
                } else {
                    helperFailure = true
                    failureDetail = "command_failed:restore_auto"
                }
            }

            // 1. Immediately release ANY controlled or potentially-owned fan whose telemetry became invalid/unusable
            if !needsRestoreAll {
                for fan in snapshot.fans where !(fan.isValid && fan.maxRPM > 0) {
                    if ackedFans.contains(fan.index) || potentiallyOwned.contains(fan.index) || pendingRestoreFans.contains(fan.index) {
                        let ok = helper.restoreAutomatic(fanIndex: fan.index)
                        if ok {
                            ackedFans.remove(fan.index)
                            potentiallyOwned.remove(fan.index)
                            pendingRestoreFans.remove(fan.index)
                        } else {
                            ackedFans.remove(fan.index)
                            pendingRestoreFans.insert(fan.index)
                            helperFailure = true
                            failureDetail = "command_failed:restore_invalid_fan_\(fan.index)"
                        }
                    }
                }
            }

            // 2. Retry any pending individual fan AUTO restores (including ambiguous lost-ack fans)
            if !needsRestoreAll {
                for pendingIdx in Array(pendingRestoreFans) {
                    let ok = helper.restoreAutomatic(fanIndex: pendingIdx)
                    if ok {
                        ackedFans.remove(pendingIdx)
                        potentiallyOwned.remove(pendingIdx)
                        pendingRestoreFans.remove(pendingIdx)
                    } else {
                        helperFailure = true
                        failureDetail = "command_failed:restore_fan_\(pendingIdx)"
                    }
                }
                if !pendingRestoreFans.isEmpty {
                    // Escalate to AUTO ALL if an individual restore remained stuck
                    if helper.restoreAutomatic(fanIndex: nil) {
                        ackedFans.removeAll()
                        potentiallyOwned.removeAll()
                        pendingRestoreFans.removeAll()
                        needsRestoreAll = false
                        engine.resetFilters()
                        decision = engine.evaluate(snapshot: snapshot, config: activeConfig)
                    } else {
                        needsRestoreAll = true
                    }
                }
            }

            // 3. Issue SET for valid fans only when no fan is stuck pending AUTO restore
            let validFans = snapshot.fans.filter { $0.isValid && $0.maxRPM > 0 }
            var didWriteFan = false
            if pendingRestoreFans.isEmpty && !needsRestoreAll {
                for (idx, fan) in snapshot.fans.enumerated() where fan.isValid && fan.maxRPM > 0 && idx < decision.perFanShouldWrite.count && decision.perFanShouldWrite[idx] {
                    lock.lock()
                    let stillValid = (lifecycleState == .running) && (expectedGeneration.map { $0 == runGeneration } ?? true)
                    lock.unlock()
                    if !stillValid {
                        break
                    }

                    let targetRPM = decision.perFanTargetRPM[idx]
                    // Record potential ownership BEFORE issuing SET so lost socket acks are still tracked
                    potentiallyOwned.insert(fan.index)
                    let ok = helper.setFanRPM(fanIndex: fan.index, rpm: targetRPM)
                    engine.commitHardwareWriteResult(
                        fanIndex: fan.index,
                        writtenRPM: targetRPM,
                        timestamp: snapshot.timestamp,
                        monotonicUptimeSec: snapshot.monotonicUptimeSec,
                        success: ok
                    )
                    if ok {
                        ackedFans.insert(fan.index)
                        pendingRestoreFans.remove(fan.index)
                        didWriteFan = true
                        wroteOrHeartbeated = true
                    } else {
                        anyWriteFailed = true
                        helperFailure = true
                        failureDetail = "command_failed:set_fan_\(fan.index)"
                        ackedFans.remove(fan.index)
                        // Escalate immediately to AUTO ALL after ANY partial SET failure so no previously-written
                        // fan (e.g. fan 0) or skipped fan (e.g. fan 2 in 3-fan) stays stuck at stale RPM or renews watchdog!
                        if helper.restoreAutomatic(fanIndex: nil) {
                            ackedFans.removeAll()
                            potentiallyOwned.removeAll()
                            pendingRestoreFans.removeAll()
                            needsRestoreAll = false
                            engine.resetFilters()
                        } else {
                            // Retain full ownership/pending obligations across all tracked fans until AUTO ALL succeeds
                            for fIdx in ackedFans.union(potentiallyOwned) {
                                pendingRestoreFans.insert(fIdx)
                            }
                            pendingRestoreFans.insert(fan.index)
                            needsRestoreAll = true
                        }
                        // Never write remaining healthy fans in the same tick after a fan SET failure
                        break
                    }
                }
            }

            // 4. 15s keepalive heartbeat ONLY when ALL valid fans are acked, none failed, and none are pending restore
            let allValidFansAcked = !validFans.isEmpty && ackedFans.count == validFans.count && potentiallyOwned.isSubset(of: ackedFans)
            let keepaliveElapsed = prevActivityAt.map { snapshot.timestamp.timeIntervalSince($0) >= activeConfig.keepaliveSec } ?? true
            if !didWriteFan && !anyWriteFailed && pendingRestoreFans.isEmpty && !needsRestoreAll && allValidFansAcked && keepaliveElapsed {
                let ok = helper.heartbeat()
                if ok {
                    wroteOrHeartbeated = true
                } else {
                    helperFailure = true
                    failureDetail = "command_failed:heartbeat"
                }
            }

            if wroteOrHeartbeated {
                newActivityAt = snapshot.timestamp
            }
        }

        // 5. Truthful helper status reporting (never show reachable=true on rejected SET/AUTO/HEARTBEAT!)
        lock.lock()
        let prevHelperUnhealthy = !latestHelperStatus.reachable
        lock.unlock()
        let pingDue = prevHelperUnhealthy || (prevPingAt.map { snapshot.timestamp.timeIntervalSince($0) >= 10.0 } ?? true)
        let helperStatus: HelperStatus
        if helperFailure {
            let pinged = reconciledPing ?? helper.ping()
            helperStatus = HelperStatus(
                reachable: false,
                version: pinged.version,
                fanCount: pinged.fanCount,
                manualMask: pinged.manualMask,
                watchdogSeconds: pinged.watchdogSeconds,
                message: failureDetail ?? "command_failed"
            )
        } else if let reconciledPing {
            helperStatus = reconciledPing
        } else if pingDue {
            helperStatus = helper.ping()
        } else {
            lock.lock()
            helperStatus = latestHelperStatus
            lock.unlock()
        }

        let point = TelemetryHistoryPoint(
            timestamp: snapshot.timestamp,
            cpuHotC: snapshot.cpuHot,
            gpuHotC: snapshot.gpuHot,
            rpm0: snapshot.fans.first?.actualRPM ?? 0,
            targetRPM0: decision.perFanTargetRPM.first ?? 0
        )

        lock.lock()
        latestSnapshot = snapshot
        latestDecision = decision
        latestHelperStatus = helperStatus
        ackedManualFanIndices = ackedFans
        potentiallyOwnedFanIndices = potentiallyOwned
        pendingRestoreFanIndices = pendingRestoreFans
        pendingRestoreAll = needsRestoreAll
        lastHelperActivityAt = newActivityAt
        if helperFailure || pingDue || reconciledPing != nil {
            lastHelperPingAt = snapshot.timestamp
        }

        if lifecycleState == .running && !isPassiveOrAuto && !ackedFans.isEmpty {
            beginAppNapActivityLocked()
        } else {
            endAppNapActivityLocked()
        }

        if historyRing.count >= maxHistoryCount {
            historyRing.removeFirst(historyRing.count - maxHistoryCount + 1)
        }
        historyRing.append(point)
        let handler = tickHandler
        lock.unlock()

        handler?(snapshot, decision, helperStatus)
        return (snapshot, decision, helperStatus)
    }

    // MARK: - App Nap Activity Token

    private func beginAppNapActivityLocked() {
        guard appNapActivity == nil else { return }
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Vane active thermal fan control"
        )
    }

    private func endAppNapActivityLocked() {
        guard let token = appNapActivity else { return }
        ProcessInfo.processInfo.endActivity(token)
        appNapActivity = nil
    }

    // MARK: - IOKit Power Management (Sleep / Wake)

    private func registerPowerNotificationsLocked() {
        guard sleepRootPort == 0 else { return }
        var notifyPort: IONotificationPortRef?
        var notifier: io_object_t = 0
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let rootPort = IORegisterForSystemPower(refcon, &notifyPort, { refcon, _, messageType, messageArgument in
            guard let refcon else { return }
            let runner = Unmanaged<ControlLoopRunner>.fromOpaque(refcon).takeUnretainedValue()
            runner.handlePowerMessage(messageType: messageType, messageArgument: messageArgument)
        }, &notifier)

        guard rootPort != 0, let port = notifyPort else { return }
        sleepRootPort = rootPort
        sleepNotifyPort = port
        sleepNotifier = notifier
        IONotificationPortSetDispatchQueue(port, queue)
    }

    private func deregisterPowerNotificationsLocked() {
        if sleepNotifier != 0 {
            IODeregisterForSystemPower(&sleepNotifier)
            sleepNotifier = 0
        }
        if let port = sleepNotifyPort {
            IONotificationPortDestroy(port)
            sleepNotifyPort = nil
        }
        if sleepRootPort != 0 {
            IOServiceClose(sleepRootPort)
            sleepRootPort = 0
        }
    }

    private func handlePowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        let kCanSystemSleep: UInt32 = 0xE0000270
        let kSystemWillSleep: UInt32 = 0xE0000280
        let kSystemHasPoweredOn: UInt32 = 0xE0000300

        switch messageType {
        case kCanSystemSleep:
            if sleepRootPort != 0 {
                IOAllowPowerChange(sleepRootPort, Int(bitPattern: messageArgument))
            }
        case kSystemWillSleep:
            handleWillSleep()
            if sleepRootPort != 0 {
                IOAllowPowerChange(sleepRootPort, Int(bitPattern: messageArgument))
            }
        case kSystemHasPoweredOn:
            handleDidWake()
        default:
            break
        }
    }

    // MARK: - Private Helpers

    private func latestFans() -> [FanReading] {
        lock.lock()
        let fans = latestSnapshot?.fans
        lock.unlock()
        return fans ?? hardware.sampleSnapshot().fans
    }

    private func handleIPC(_ command: VaneIPCCommand) -> String {
        switch command {
        case .ping:
            return "PONG"
        case .status:
            let state = latestState()
            let snapshot = state.snapshot ?? hardware.sampleSnapshot()
            let decision = state.decision ?? ThermalEngine().evaluate(snapshot: snapshot, config: currentConfig())
            let payload = VaneStatusSnapshot(
                updatedAt: Date(),
                pid: ProcessInfo.processInfo.processIdentifier,
                rssKB: ControlLoopRunner.currentProcessRSSKB(),
                hardware: snapshot.hardware,
                snapshot: snapshot,
                decision: decision,
                helper: state.helper,
                overrideState: engine.currentOverride()
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(payload), let text = String(data: data, encoding: .utf8) {
                return text
            }
            return "ERR encode_failed"
        case .reloadConfig:
            reloadConfig()
            triggerTickAsync()
            return "OK"
        case .clearOverride:
            clearOverride(persist: true)
            triggerTickAsync()
            return "OK"
        case .resume:
            clearOverride(persist: true)
            var cfg = currentConfig()
            cfg.enabled = true
            cfg.controlMode = .smartSchedule
            updateConfig(cfg, save: true)
            triggerTickAsync()
            return "OK"
        case .setOverride(let mode, let minutes):
            let duration = minutes.map { $0 * 60.0 }
            setOverride(mode: mode, durationSeconds: duration, persist: true)
            triggerTickAsync()
            return "OK"
        }
    }

    internal static func reconcilePendingOwnership(
        pingStatus: HelperStatus,
        infoFans: [HelperFanInfo]?,
        fanCount: Int,
        ackedFans: inout Set<Int>,
        potentiallyOwned: inout Set<Int>,
        pendingRestoreFans: inout Set<Int>
    ) {
        if pingStatus.reachable {
            for idx in 0..<max(fanCount, pingStatus.fanCount) {
                if (pingStatus.manualMask & (1 << UInt32(idx))) != 0 {
                    potentiallyOwned.insert(idx)
                }
            }
        }
        guard pingStatus.reachable, let infoFans else { return }

        var infoByIndex: [Int: HelperFanInfo] = [:]
        for f in infoFans {
            infoByIndex[f.index] = f
        }

        for infoFan in infoFans where !infoFan.modeKnown || infoFan.mode == .manual {
            potentiallyOwned.insert(infoFan.index)
        }

        // Remove from pendingRestoreFans ONLY when BOTH ping.manualMask bit == 0 AND INFO reports modeKnown && .automatic
        let allTracked = ackedFans.union(potentiallyOwned).union(pendingRestoreFans)
        for idx in allTracked {
            let maskBitClear = (pingStatus.manualMask & (1 << UInt32(idx))) == 0
            if maskBitClear, let infoFan = infoByIndex[idx], infoFan.modeKnown, infoFan.mode == .automatic {
                ackedFans.remove(idx)
                potentiallyOwned.remove(idx)
                pendingRestoreFans.remove(idx)
            }
        }
    }
}
