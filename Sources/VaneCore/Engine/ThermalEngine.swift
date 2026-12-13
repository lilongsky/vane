import Foundation

public final class ThermalEngine: @unchecked Sendable {
    private let lock = NSLock()

    // Timed override state
    private var overrideState: OverrideState?

    // Per-domain safety hysteresis latches (never cleared by missing telemetry)
    private var latchedCPU: Bool = false
    private var latchedGPU: Bool = false
    private var latchedPMU: Bool = false
    private var latchedBattery: Bool = false
    private var latchedSkin: Bool = false
    private var latchedPeakCPUC: Double?
    private var latchedPeakGPUC: Double?
    private var latchedPeakPMUC: Double?
    private var latchedPeakBatteryC: Double?
    private var latchedPeakSkinC: Double?
    private var wasSafetyActive: Bool = false

    // Time-series & filter states
    private var lastWallTimestamp: Date?
    private var lastMonotonicUptime: TimeInterval?
    private var derivativeWindow: [(uptime: TimeInterval, cpuHot: Double, gpuHot: Double)] = []
    private var syntheticUptime: TimeInterval = 0
    private var lastRawCPUHot: Double?
    private var lastRawGPUHot: Double?
    private var cpuSpikeBaseline: Double?
    private var gpuSpikeBaseline: Double?
    private var cpuSpikeStreak: Int = 0
    private var gpuSpikeStreak: Int = 0
    private var soakLevel: Double = 0.0
    private var invalidTelemetryStreak: Int = 0
    private var wakeSettlingRemaining: Int = 0

    // Per-fan control states (keyed by fan.index)
    private var smoothedFanRPM: [Int: Double] = [:]
    private var lastWrittenRPM: [Int: Double] = [:]
    private var lastWriteTime: [Int: Date] = [:]
    private var lastWriteUptime: [Int: TimeInterval] = [:]
    private var zeroRPMStopSince: [Int: TimeInterval] = [:]
    private var zeroRPMHoldingState: [Int: Bool] = [:]

    // Mode & sync tracking
    private var lastProfileID: String?
    private var lastReason: String?
    private var wasExpectedManual: Bool = false
    private var externalRecoveryCount: Int = 0
    private var wakeRecoveryCount: Int = 0

    public init() {}

    // MARK: - Override & Lifecycle Management

    public func setOverride(mode: String, durationSeconds: TimeInterval?, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        let expiresAt = durationSeconds.map { now.addingTimeInterval(max(0, $0)) }
        overrideState = OverrideState(mode: mode, expiresAt: expiresAt)
    }

    public func setOverride(_ state: OverrideState?) {
        lock.lock()
        defer { lock.unlock() }
        overrideState = state
    }

    public func clearOverride() {
        lock.lock()
        defer { lock.unlock() }
        overrideState = nil
    }

    public func currentOverride(at now: Date = Date()) -> OverrideState? {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredOverrideLocked(at: now)
        return overrideState
    }

    /// Resets transient filters (derivative window, EWMA smoothing, 0-RPM timers) and forces re-sync.
    public func resetFilters() {
        lock.lock()
        defer { lock.unlock() }
        resetFiltersLocked(clearLastWritten: true)
    }

    /// Called on `NSWorkspace.willSleepNotification`: releases manual expectation and clears transient filters.
    public func prepareForSleep() {
        lock.lock()
        defer { lock.unlock() }
        wasExpectedManual = false
        resetFiltersLocked(clearLastWritten: true)
    }

    /// Called on `NSWorkspace.didWakeNotification`: waits 2 valid samples before resuming manual writes.
    public func notifyDidWake() {
        lock.lock()
        defer { lock.unlock() }
        resetFiltersLocked(clearLastWritten: true)
        wakeSettlingRemaining = 2
        wakeRecoveryCount += 1
    }

    /// Records the hardware write outcome AFTER `HelperControlling.setFanRPM` is actually invoked.
    /// Failed writes do NOT advance `lastWrittenRPM` or `lastWriteTime`, ensuring retry on the next tick.
    public func commitHardwareWriteResult(
        fanIndex: Int,
        writtenRPM: Double,
        timestamp: Date,
        monotonicUptimeSec: TimeInterval? = nil,
        success: Bool
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard success else { return }
        lastWrittenRPM[fanIndex] = writtenRPM
        lastWriteTime[fanIndex] = timestamp
        if let monotonicUptimeSec {
            lastWriteUptime[fanIndex] = monotonicUptimeSec
        }
    }

    public var recoveryMetrics: (wakeRecoveries: Int, externalModeRecoveries: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (wakeRecoveryCount, externalRecoveryCount)
    }

    // MARK: - Core Evaluation Tick

    public func evaluate(
        snapshot: ThermalSnapshot,
        config: VaneConfig,
        calendar: Calendar = .current
    ) -> ControlDecision {
        lock.lock()
        defer { lock.unlock() }

        let now = snapshot.timestamp
        let topology = config.topologyOverride ?? snapshot.hardware.detectedTopology
        pruneExpiredOverrideLocked(at: now)

        // 1. Detect sleep/wake wall-clock jump (> 5s) & compute monotonic dt
        var forceWriteAll = false
        let wallDelta = lastWallTimestamp.map { now.timeIntervalSince($0) }
        let monoDelta = (snapshot.monotonicUptimeSec != nil && lastMonotonicUptime != nil)
            ? (snapshot.monotonicUptimeSec! - lastMonotonicUptime!)
            : nil

        let dt: Double
        if let wallDelta {
            if wallDelta > 5.0 || wallDelta < -1.0 {
                resetFiltersLocked(clearLastWritten: false)
                if wallDelta > 5.0 {
                    soakLevel *= exp(-wallDelta / 120.0)
                }
                forceWriteAll = true
                wakeRecoveryCount += 1
                dt = 1.0
            } else {
                let rawDt = monoDelta ?? wallDelta
                dt = max(0.1, min(5.0, rawDt > 0 ? rawDt : 1.0))
            }
        } else {
            dt = 1.0
            forceWriteAll = true
        }

        let currentUptime: TimeInterval
        if let mono = snapshot.monotonicUptimeSec {
            currentUptime = mono
        } else {
            syntheticUptime += dt
            currentUptime = syntheticUptime
        }
        lastWallTimestamp = now
        lastMonotonicUptime = snapshot.monotonicUptimeSec

        // 2. Telemetry validity & coverage check (including usable fan check)
        let hasUsableFans = (topology == .fanlessPassive || snapshot.fans.isEmpty || snapshot.fans.contains { $0.isValid && $0.maxRPM > 0 })
        let hasCoreTelemetry = snapshot.smcConnected && hasUsableFans && (snapshot.hasCPUTelemetry || snapshot.hasGPUTelemetry)
        if hasCoreTelemetry {
            invalidTelemetryStreak = 0
        } else {
            invalidTelemetryStreak += 1
        }

        let isLaptop = topology.isLaptopTopology || snapshot.hardware.isLaptop

        // 3. 5°C Safety Override Hysteresis (never cleared on missing telemetry)
        let safetyNow = updateSafetyHysteresisLocked(
            snapshot: snapshot,
            safety: config.safety,
            isLaptop: isLaptop
        )
        let safetyJustActivated = safetyNow && !wasSafetyActive
        wasSafetyActive = safetyNow

        // 4. Cooling headroom estimation across valid domains
        let coolingHeadroomC = computeCoolingHeadroom(
            snapshot: snapshot,
            safety: config.safety,
            isLaptop: isLaptop
        )

        // 5. Fail-safe fallback when SMC disconnected or CPU+GPU telemetry missing for >= 2 ticks
        if invalidTelemetryStreak >= 2 {
            wasExpectedManual = false
            return ControlDecision(
                timestamp: now,
                topology: topology,
                activeProfileID: config.defaultProfileID,
                activeProfileNameZH: "自动保护回退",
                activeProfileNameEN: "Auto Fallback (Invalid Telemetry)",
                reason: "auto_fallback_invalid_telemetry",
                primaryDriver: "auto",
                safetyActive: safetyNow,
                zeroRPMHolding: false,
                overrideExpiresAt: overrideState?.expiresAt,
                rawCPUHotC: snapshot.cpuHot,
                rawGPUHotC: snapshot.gpuHot,
                comboBoostC: 0,
                derivativeBoostC: 0,
                soakBoostC: soakLevel * 6.0,
                ambientDeltaC: 0,
                effectiveCPUC: snapshot.cpuHot,
                effectiveGPUC: snapshot.gpuHot,
                perFanTargetRPM: snapshot.fans.map { $0.targetRPM > 0 ? $0.targetRPM : $0.actualRPM },
                perFanShouldWrite: Array(repeating: false, count: snapshot.fans.count),
                coolingHeadroomC: coolingHeadroomC
            )
        }

        // 6. Post-wake settling window (wait 2 valid samples after didWakeNotification unless safety active)
        if wakeSettlingRemaining > 0 {
            if hasCoreTelemetry {
                wakeSettlingRemaining -= 1
            }
            if !safetyNow {
                if wakeSettlingRemaining == 0 {
                    forceWriteAll = true
                }
                wasExpectedManual = false
                return ControlDecision(
                    timestamp: now,
                    topology: topology,
                    activeProfileID: config.defaultProfileID,
                    activeProfileNameZH: "唤醒稳定中",
                    activeProfileNameEN: "Wake Settling",
                    reason: "wake_settling",
                    primaryDriver: "auto",
                    safetyActive: false,
                    zeroRPMHolding: false,
                    overrideExpiresAt: overrideState?.expiresAt,
                    rawCPUHotC: snapshot.cpuHot,
                    rawGPUHotC: snapshot.gpuHot,
                    comboBoostC: 0,
                    derivativeBoostC: 0,
                    soakBoostC: soakLevel * 6.0,
                    ambientDeltaC: 0,
                    effectiveCPUC: snapshot.cpuHot,
                    effectiveGPUC: snapshot.gpuHot,
                    perFanTargetRPM: snapshot.fans.map { $0.targetRPM > 0 ? $0.targetRPM : $0.actualRPM },
                    perFanShouldWrite: Array(repeating: false, count: snapshot.fans.count),
                    coolingHeadroomC: coolingHeadroomC
                )
            } else {
                wakeSettlingRemaining = 0
                forceWriteAll = true
            }
        }

        // 7. Detect unexpected external reset to automatic mode (e.g. F0md=0 while manual expected)
        if wasExpectedManual && topology != .fanlessPassive {
            let unexpectedAuto = snapshot.fans.contains { fan in
                guard fan.isValid && fan.maxRPM > 0 else { return false }
                let isZeroHeld = zeroRPMHoldingState[fan.index] ?? false
                return !isZeroHeld && fan.mode == .automatic
            }
            if unexpectedAuto {
                resetFiltersLocked(clearLastWritten: false)
                forceWriteAll = true
                externalRecoveryCount += 1
            }
        }

        // 8. Resolve active profile, override, or auto/passive mode (`enabled == false` beats override)
        let availableProfiles = config.profiles.isEmpty
            ? TopologyProfiles.defaultProfiles(for: topology, fans: snapshot.fans)
            : config.profiles

        let resolution = resolveProfileAndReason(
            config: config,
            topology: topology,
            profiles: availableProfiles,
            now: now,
            calendar: calendar
        )
        let activeProfile = resolution.profile

        if lastProfileID != activeProfile.id || lastReason != resolution.reason {
            forceWriteAll = true
            lastProfileID = activeProfile.id
            lastReason = resolution.reason
        }

        // 9. Spike guard & 3-second sliding window dT/dt feedforward (ignoring invalid domains)
        let validCPU = snapshot.hasCPUTelemetry ? snapshot.cpuHot : (lastRawCPUHot ?? 45.0)
        let validGPU = snapshot.hasGPUTelemetry ? snapshot.gpuHot : (lastRawGPUHot ?? 42.0)

        let (cpuForEval, gpuForEval, derivativeBoostCPU, derivativeBoostGPU) = updateDerivativeAndSpikeFilterLocked(
            uptime: currentUptime,
            rawCPU: validCPU,
            rawGPU: validGPU,
            hasCPU: snapshot.hasCPUTelemetry,
            hasGPU: snapshot.hasGPUTelemetry,
            profile: activeProfile
        )
        let derivativeBoostC = max(derivativeBoostCPU, derivativeBoostGPU)

        // 10. 90-second thermal-soak estimator (TVS0 chassis skin + sustained load)
        let soakBoostC = updateThermalSoakLocked(dt: dt, snapshot: snapshot, cpuTemp: validCPU, gpuTemp: validGPU)

        // 11. Ambient TA0P compensation (only when valid ambient telemetry present)
        let ambientDeltaC = snapshot.hasAmbientTelemetry ? computeAmbientDelta(ambientTemp: snapshot.ambientTemp) : 0.0

        // 12. Shared-heatsink CPU x GPU synergy combo boost
        let comboBoostC = (snapshot.hasCPUTelemetry && snapshot.hasGPUTelemetry)
            ? computeComboBoost(cpuTemp: cpuForEval, gpuTemp: gpuForEval, profile: activeProfile)
            : 0.0

        let effectiveCPUC = cpuForEval + derivativeBoostCPU + soakBoostC + comboBoostC + ambientDeltaC
        let effectiveGPUC = gpuForEval + derivativeBoostGPU + soakBoostC + comboBoostC + ambientDeltaC
        let effectivePMUC = (snapshot.hasPMUTelemetry ? snapshot.pmuMax : 40.0) + soakBoostC * 0.5 + ambientDeltaC * 0.5
        let effectiveSSDC = (snapshot.hasSSDTelemetry ? snapshot.ssdMax : 38.0) + ambientDeltaC * 0.3

        // 13. Handle Fanless Passive OR Apple Automatic / Disabled mode
        if topology == .fanlessPassive || snapshot.fans.isEmpty {
            wasExpectedManual = false
            return ControlDecision(
                timestamp: now,
                topology: topology,
                activeProfileID: activeProfile.id,
                activeProfileNameZH: activeProfile.displayNameZH,
                activeProfileNameEN: activeProfile.displayNameEN,
                reason: "passive",
                primaryDriver: safetyNow ? "safety" : "passive",
                safetyActive: safetyNow,
                zeroRPMHolding: false,
                overrideExpiresAt: overrideState?.expiresAt,
                rawCPUHotC: snapshot.cpuHot,
                rawGPUHotC: snapshot.gpuHot,
                comboBoostC: comboBoostC,
                derivativeBoostC: derivativeBoostC,
                soakBoostC: soakBoostC,
                ambientDeltaC: ambientDeltaC,
                effectiveCPUC: effectiveCPUC,
                effectiveGPUC: effectiveGPUC,
                perFanTargetRPM: [],
                perFanShouldWrite: [],
                coolingHeadroomC: coolingHeadroomC
            )
        }

        if resolution.isAppleAuto {
            wasExpectedManual = false
            let currentTargets = snapshot.fans.map { $0.targetRPM > 0 ? $0.targetRPM : $0.actualRPM }
            return ControlDecision(
                timestamp: now,
                topology: topology,
                activeProfileID: activeProfile.id,
                activeProfileNameZH: activeProfile.displayNameZH,
                activeProfileNameEN: activeProfile.displayNameEN,
                reason: resolution.reason,
                primaryDriver: "auto",
                safetyActive: safetyNow,
                zeroRPMHolding: false,
                overrideExpiresAt: overrideState?.expiresAt,
                rawCPUHotC: snapshot.cpuHot,
                rawGPUHotC: snapshot.gpuHot,
                comboBoostC: comboBoostC,
                derivativeBoostC: derivativeBoostC,
                soakBoostC: soakBoostC,
                ambientDeltaC: ambientDeltaC,
                effectiveCPUC: effectiveCPUC,
                effectiveGPUC: effectiveGPUC,
                perFanTargetRPM: currentTargets,
                perFanShouldWrite: Array(repeating: false, count: snapshot.fans.count),
                coolingHeadroomC: coolingHeadroomC
            )
        }

        // 14. Curve-driven / fixed desired targets (safety floor will be enforced AFTER filtering/deadband!)
        var primaryDriver = "cpu"
        var desiredPerFan: [Double]
        let isFixedMode = resolution.fixedRPM != nil

        if let fixedRPM = resolution.fixedRPM {
            primaryDriver = safetyNow ? "safety" : "fixed"
            desiredPerFan = snapshot.fans.map { fan in
                clampFanRPM(fixedRPM, fan: fan)
            }
        } else {
            let cpuRPM = snapshot.hasCPUTelemetry ? activeProfile.cpuCurve.evaluate(at: effectiveCPUC) : 0
            let gpuRPM = snapshot.hasGPUTelemetry ? activeProfile.gpuCurve.evaluate(at: effectiveGPUC) : 0
            let pmuRPM = snapshot.hasPMUTelemetry ? activeProfile.pmuCurve.evaluate(at: effectivePMUC) : 0
            let ssdRPM = snapshot.hasSSDTelemetry ? activeProfile.ssdCurve.evaluate(at: effectiveSSDC) : 0

            primaryDriver = dominantDriver(cpu: cpuRPM, gpu: gpuRPM, pmu: pmuRPM, ssd: ssdRPM)
            if safetyNow {
                primaryDriver = "safety"
            }

            let batteryOffset: Double
            if !safetyNow && isLaptop && (snapshot.powerSource == .battery || snapshot.lowPowerMode) {
                batteryOffset = config.batteryQuietOffsetRPM
            } else {
                batteryOffset = 0
            }

            if snapshot.fans.count >= 2 {
                desiredPerFan = computeMultiFanTargets(
                    fans: snapshot.fans,
                    profile: activeProfile,
                    topology: topology,
                    cpuRPM: max(0, cpuRPM - batteryOffset),
                    gpuRPM: max(0, gpuRPM - batteryOffset),
                    pmuRPM: max(0, pmuRPM - batteryOffset),
                    ssdRPM: max(0, ssdRPM - batteryOffset),
                    safetyNow: safetyNow
                )
            } else if let fan = snapshot.fans.first {
                var target = max(cpuRPM, max(gpuRPM, max(pmuRPM, ssdRPM)))
                if batteryOffset > 0 && target > 0 {
                    target = max(activeProfile.minRPM, target - batteryOffset)
                }
                if !safetyNow {
                    target = min(activeProfile.maxRPM, max(activeProfile.minRPM, target))
                }
                // Pass unclamped target into 0-RPM hysteresis so low interpolated RPMs (e.g. 67 RPM) do not prematurely jump to minRunningRPM
                desiredPerFan = [min(fan.maxRPM, max(0, target))]
            } else {
                desiredPerFan = []
            }
        }

        // 15. Apply Zero-RPM Start/Stop Hysteresis + Continuous-Time Asymmetric EWMA + Slew-Rate Limiter
        var finalTargets: [Double] = []
        var anyZeroRPMHold = false

        let alphaUp = safetyNow ? max(config.alphaUp, 0.72) : config.alphaUp
        let alphaDown = config.alphaDown
        let slewMultiplier: Double = (safetyNow || derivativeBoostC >= 4.0) ? 3.2 : 1.0

        for (idx, fan) in snapshot.fans.enumerated() {
            guard fan.isValid && fan.maxRPM > 0 else {
                finalTargets.append(fan.actualRPM)
                continue
            }
            let desired = desiredPerFan[idx]
            let (resolvedTarget, isZeroHeld) = applyZeroRPMAndFiltersLocked(
                fan: fan,
                desiredRPM: desired,
                profile: activeProfile,
                dt: dt,
                uptime: currentUptime,
                alphaUp: alphaUp,
                alphaDown: alphaDown,
                slewMultiplier: slewMultiplier,
                safetyActive: safetyNow,
                isFixedMode: isFixedMode
            )

            if isZeroHeld {
                anyZeroRPMHold = true
            }
            finalTargets.append(resolvedTarget)
        }

        // 16. Deadband & Keepalive write decision (against committed lastWrittenRPM)
        var shouldWrites: [Bool] = []
        for (idx, fan) in snapshot.fans.enumerated() {
            guard fan.isValid && fan.maxRPM > 0 else {
                shouldWrites.append(false)
                continue
            }
            let resolvedTarget = finalTargets[idx]
            let prevWritten = lastWrittenRPM[fan.index]
            let keepaliveDue: Bool
            if let lastMono = lastWriteUptime[fan.index], snapshot.monotonicUptimeSec != nil {
                keepaliveDue = (currentUptime - lastMono) >= config.keepaliveSec
            } else if let lastTime = lastWriteTime[fan.index] {
                keepaliveDue = now.timeIntervalSince(lastTime) >= config.keepaliveSec
            } else {
                keepaliveDue = true
            }
            let changedBeyondDeadband = prevWritten.map { abs(resolvedTarget - $0) >= config.deadbandRPM } ?? true
            let zeroTransition = (prevWritten == 0 && resolvedTarget > 0) || ((prevWritten ?? 0) > 0 && resolvedTarget == 0)

            let writeNow = forceWriteAll || keepaliveDue || changedBeyondDeadband || zeroTransition || fan.mode == .automatic
            shouldWrites.append(writeNow)
        }

        // 17. Post-deadband <= 12% normalized span delta clamp across active multi-fan units
        enforcePostDeadband12PercentClamp(
            fans: snapshot.fans,
            finalTargets: &finalTargets,
            shouldWrites: &shouldWrites,
            isFixedMode: isFixedMode,
            anyZeroRPMHold: anyZeroRPMHold
        )

        // 18. Hard Final Safety RPM Floor AFTER EWMA, slew, deadband, and dual-fan clamping (zero lag at 96C!)
        if safetyNow {
            for (idx, fan) in snapshot.fans.enumerated() {
                guard fan.isValid && fan.maxRPM > 0 else { continue }
                let safetyFloor = computeSafetyRPMFloor(
                    snapshot: snapshot,
                    safety: config.safety,
                    fan: fan,
                    isLaptop: isLaptop
                )
                if safetyFloor > finalTargets[idx] {
                    finalTargets[idx] = clampFanRPM(safetyFloor, fan: fan)
                    smoothedFanRPM[fan.index] = finalTargets[idx]
                }
                let prevWritten = lastWrittenRPM[fan.index]
                if safetyJustActivated || prevWritten == nil || finalTargets[idx] > (prevWritten ?? 0) {
                    shouldWrites[idx] = true
                }
            }

            // Maintain <= 12% normalized delta even after safety floor elevation
            enforcePostDeadband12PercentClamp(
                fans: snapshot.fans,
                finalTargets: &finalTargets,
                shouldWrites: &shouldWrites,
                isFixedMode: isFixedMode,
                anyZeroRPMHold: false
            )
        }

        wasExpectedManual = snapshot.fans.contains { $0.isValid && $0.maxRPM > 0 }

        return ControlDecision(
            timestamp: now,
            topology: topology,
            activeProfileID: activeProfile.id,
            activeProfileNameZH: activeProfile.displayNameZH,
            activeProfileNameEN: activeProfile.displayNameEN,
            reason: resolution.reason,
            primaryDriver: primaryDriver,
            safetyActive: safetyNow,
            zeroRPMHolding: anyZeroRPMHold,
            overrideExpiresAt: overrideState?.expiresAt,
            rawCPUHotC: snapshot.cpuHot,
            rawGPUHotC: snapshot.gpuHot,
            comboBoostC: comboBoostC,
            derivativeBoostC: derivativeBoostC,
            soakBoostC: soakBoostC,
            ambientDeltaC: ambientDeltaC,
            effectiveCPUC: effectiveCPUC,
            effectiveGPUC: effectiveGPUC,
            perFanTargetRPM: finalTargets,
            perFanShouldWrite: shouldWrites,
            coolingHeadroomC: coolingHeadroomC
        )
    }

    // MARK: - Private Helpers

    private func effectiveMinSpin(for fan: FanReading) -> Double {
        fan.supportsZeroRPM ? max(fan.minRunningRPM, fan.minRPM) : max(0, fan.minRPM)
    }

    private func pruneExpiredOverrideLocked(at now: Date) {
        if let state = overrideState, let expiresAt = state.expiresAt, now >= expiresAt {
            overrideState = nil
        }
    }

    private func resetFiltersLocked(clearLastWritten: Bool) {
        derivativeWindow.removeAll(keepingCapacity: true)
        lastRawCPUHot = nil
        lastRawGPUHot = nil
        cpuSpikeBaseline = nil
        gpuSpikeBaseline = nil
        cpuSpikeStreak = 0
        gpuSpikeStreak = 0
        smoothedFanRPM.removeAll(keepingCapacity: true)
        zeroRPMStopSince.removeAll(keepingCapacity: true)
        if clearLastWritten {
            lastWrittenRPM.removeAll(keepingCapacity: true)
            lastWriteTime.removeAll(keepingCapacity: true)
            lastWriteUptime.removeAll(keepingCapacity: true)
        }
    }

    private struct ProfileResolution {
        var profile: FanProfile
        var reason: String
        var isAppleAuto: Bool
        var fixedRPM: Double?
    }

    private func resolveProfileAndReason(
        config: VaneConfig,
        topology: MacTopology,
        profiles: [FanProfile],
        now: Date,
        calendar: Calendar
    ) -> ProfileResolution {
        let fallback = profiles.first(where: { $0.id == config.defaultProfileID })
            ?? profiles.first
            ?? TopologyProfiles.defaultProfiles(for: topology).first!

        // Master enable switch always overrides timed overrides
        if !config.enabled {
            return ProfileResolution(profile: fallback, reason: "apple_auto", isAppleAuto: true, fixedRPM: nil)
        }

        // Timed override has priority while enabled
        if let override = overrideState {
            if override.mode == "auto" {
                return ProfileResolution(profile: fallback, reason: "apple_auto", isAppleAuto: true, fixedRPM: nil)
            }
            if override.mode.hasPrefix("fixed:") {
                let rawValue = String(override.mode.dropFirst("fixed:".count))
                if let rpm = Double(rawValue) {
                    return ProfileResolution(profile: fallback, reason: "override_fixed", isAppleAuto: false, fixedRPM: rpm)
                }
            }
            if let match = profiles.first(where: { $0.id == override.mode }) {
                return ProfileResolution(profile: match, reason: "override", isAppleAuto: false, fixedRPM: nil)
            }
        }

        if config.controlMode == .appleAutomatic {
            return ProfileResolution(profile: fallback, reason: "apple_auto", isAppleAuto: true, fixedRPM: nil)
        }

        if config.controlMode == .fixedProfile {
            let match = profiles.first(where: { $0.id == config.fixedProfileID }) ?? fallback
            return ProfileResolution(profile: match, reason: "default", isAppleAuto: false, fixedRPM: nil)
        }

        // Smart schedule mode
        if let rule = TopologyProfiles.matchingScheduleRule(in: config.schedules, at: now, calendar: calendar),
           let scheduled = profiles.first(where: { $0.id == rule.profileID }) {
            return ProfileResolution(profile: scheduled, reason: "schedule", isAppleAuto: false, fixedRPM: nil)
        }

        return ProfileResolution(profile: fallback, reason: "default", isAppleAuto: false, fixedRPM: nil)
    }

    private func updateDerivativeAndSpikeFilterLocked(
        uptime: TimeInterval,
        rawCPU: Double,
        rawGPU: Double,
        hasCPU: Bool,
        hasGPU: Bool,
        profile: FanProfile
    ) -> (cpuEval: Double, gpuEval: Double, derivCPU: Double, derivGPU: Double) {
        let cpuJump = (hasCPU && lastRawCPUHot != nil) ? (rawCPU - lastRawCPUHot!) : 0
        let gpuJump = (hasGPU && lastRawGPUHot != nil) ? (rawGPU - lastRawGPUHot!) : 0

        if hasCPU {
            if cpuSpikeStreak == 0 {
                if cpuJump > 10.0 {
                    cpuSpikeBaseline = lastRawCPUHot
                    cpuSpikeStreak = 1
                }
            } else {
                let base = cpuSpikeBaseline ?? lastRawCPUHot ?? rawCPU
                if rawCPU >= base + 8.0 || (rawCPU >= (lastRawCPUHot ?? rawCPU) - 3.0 && rawCPU >= 72.0) {
                    cpuSpikeStreak += 1
                } else {
                    cpuSpikeBaseline = nil
                    cpuSpikeStreak = 0
                }
            }
        }

        if hasGPU {
            if gpuSpikeStreak == 0 {
                if gpuJump > 10.0 {
                    gpuSpikeBaseline = lastRawGPUHot
                    gpuSpikeStreak = 1
                }
            } else {
                let base = gpuSpikeBaseline ?? lastRawGPUHot ?? rawGPU
                if rawGPU >= base + 8.0 || (rawGPU >= (lastRawGPUHot ?? rawGPU) - 3.0 && rawGPU >= 70.0) {
                    gpuSpikeStreak += 1
                } else {
                    gpuSpikeBaseline = nil
                    gpuSpikeStreak = 0
                }
            }
        }

        let cpuUnconfirmedTransient = hasCPU && (cpuSpikeStreak == 1)
        let gpuUnconfirmedTransient = hasGPU && (gpuSpikeStreak == 1)

        let cpuEval: Double
        if cpuUnconfirmedTransient, let prev = lastRawCPUHot {
            cpuEval = prev + min(cpuJump, 4.0)
        } else {
            cpuEval = rawCPU
        }

        let gpuEval: Double
        if gpuUnconfirmedTransient, let prev = lastRawGPUHot {
            gpuEval = prev + min(gpuJump, 4.0)
        } else {
            gpuEval = rawGPU
        }

        if hasCPU || hasGPU {
            derivativeWindow.append((uptime: uptime, cpuHot: cpuEval, gpuHot: gpuEval))
            derivativeWindow.removeAll { (uptime - $0.uptime) > 4.0 }
        }

        if hasCPU {
            lastRawCPUHot = rawCPU
        }
        if hasGPU {
            lastRawGPUHot = rawGPU
        }

        let derivCPU = (hasCPU && !cpuUnconfirmedTransient)
            ? computeWindowDerivative(uptime: uptime, current: cpuEval, selector: \.cpuHot, profile: profile)
            : 0
        let derivGPU = (hasGPU && !gpuUnconfirmedTransient)
            ? computeWindowDerivative(uptime: uptime, current: gpuEval, selector: \.gpuHot, profile: profile)
            : 0

        return (cpuEval, gpuEval, derivCPU, derivGPU)
    }

    private func computeWindowDerivative(
        uptime: TimeInterval,
        current: Double,
        selector: KeyPath<(uptime: TimeInterval, cpuHot: Double, gpuHot: Double), Double>,
        profile: FanProfile
    ) -> Double {
        guard derivativeWindow.count >= 2 else { return 0 }
        let candidates = derivativeWindow.filter { (uptime - $0.uptime) >= 0.8 }
        guard let anchor = candidates.min(by: {
            abs((uptime - $0.uptime) - 3.0) < abs((uptime - $1.uptime) - 3.0)
        }) else {
            return 0
        }
        let elapsed = max(1.0, uptime - anchor.uptime)
        let dTdt = (current - anchor[keyPath: selector]) / elapsed
        guard dTdt > 1.2 else { return 0 }
        return min(profile.derivativeMaxBoostC, (dTdt - 1.2) * profile.derivativeGain)
    }

    private func updateThermalSoakLocked(
        dt: Double,
        snapshot: ThermalSnapshot,
        cpuTemp: Double,
        gpuTemp: Double
    ) -> Double {
        let skinPressure = snapshot.hasSkinTelemetry
            ? min(1.0, max(0.0, (snapshot.skinTemp - 33.0) / 10.0))
            : 0.0
        let peakChip = max(
            snapshot.hasCPUTelemetry ? cpuTemp : 0.0,
            snapshot.hasGPUTelemetry ? gpuTemp : 0.0
        )
        let loadPressure = min(1.0, max(0.0, (peakChip - 62.0) / 28.0))
        let targetSoak = max(skinPressure, loadPressure * 0.85)

        let tau = targetSoak >= soakLevel ? 90.0 : 120.0
        let alpha = 1.0 - exp(-dt / tau)
        soakLevel += alpha * (targetSoak - soakLevel)
        soakLevel = min(1.0, max(0.0, soakLevel))
        return soakLevel * 6.0
    }

    private func computeAmbientDelta(ambientTemp: Double) -> Double {
        guard ambientTemp > 5.0 && ambientTemp < 65.0 else { return 0 }
        let excess = max(0.0, ambientTemp - 22.0)
        return min(6.0, excess * 0.35)
    }

    private func computeComboBoost(cpuTemp: Double, gpuTemp: Double, profile: FanProfile) -> Double {
        let cpuExcess = max(0.0, cpuTemp - profile.comboThresholdC)
        let gpuExcess = max(0.0, gpuTemp - profile.comboThresholdC)
        let minExcess = min(cpuExcess, gpuExcess)
        guard minExcess > 0 else { return 0 }
        let geo = sqrt(cpuExcess * gpuExcess)
        let boost = minExcess * profile.comboWeight + geo * profile.comboWeight * 0.15
        return min(profile.comboMaxBoostC, boost)
    }

    private func updateSafetyHysteresisLocked(
        snapshot: ThermalSnapshot,
        safety: SafetyConfig,
        isLaptop: Bool
    ) -> Bool {
        let h = safety.hysteresisC

        if snapshot.hasCPUTelemetry {
            if snapshot.cpuHot >= safety.cpuStartC {
                latchedCPU = true
                latchedPeakCPUC = max(latchedPeakCPUC ?? snapshot.cpuHot, snapshot.cpuHot)
            } else if latchedCPU {
                if snapshot.cpuHot < (safety.cpuStartC - h) {
                    latchedCPU = false
                    latchedPeakCPUC = nil
                } else {
                    latchedPeakCPUC = snapshot.cpuHot
                }
            }
        }

        if snapshot.hasGPUTelemetry {
            if snapshot.gpuHot >= safety.gpuStartC {
                latchedGPU = true
                latchedPeakGPUC = max(latchedPeakGPUC ?? snapshot.gpuHot, snapshot.gpuHot)
            } else if latchedGPU {
                if snapshot.gpuHot < (safety.gpuStartC - h) {
                    latchedGPU = false
                    latchedPeakGPUC = nil
                } else {
                    latchedPeakGPUC = snapshot.gpuHot
                }
            }
        }

        if snapshot.hasPMUTelemetry {
            if snapshot.pmuMax >= safety.pmuStartC {
                latchedPMU = true
                latchedPeakPMUC = max(latchedPeakPMUC ?? snapshot.pmuMax, snapshot.pmuMax)
            } else if latchedPMU {
                if snapshot.pmuMax < (safety.pmuStartC - h) {
                    latchedPMU = false
                    latchedPeakPMUC = nil
                } else {
                    latchedPeakPMUC = snapshot.pmuMax
                }
            }
        }

        if isLaptop {
            if snapshot.hasBatteryTelemetry {
                if snapshot.batteryTemp >= safety.batteryMaxC {
                    latchedBattery = true
                    latchedPeakBatteryC = max(latchedPeakBatteryC ?? snapshot.batteryTemp, snapshot.batteryTemp)
                } else if latchedBattery {
                    if snapshot.batteryTemp < (safety.batteryMaxC - h) {
                        latchedBattery = false
                        latchedPeakBatteryC = nil
                    } else {
                        latchedPeakBatteryC = snapshot.batteryTemp
                    }
                }
            }
            if snapshot.hasSkinTelemetry {
                if snapshot.skinTemp >= safety.skinMaxC {
                    latchedSkin = true
                    latchedPeakSkinC = max(latchedPeakSkinC ?? snapshot.skinTemp, snapshot.skinTemp)
                } else if latchedSkin {
                    if snapshot.skinTemp < (safety.skinMaxC - h) {
                        latchedSkin = false
                        latchedPeakSkinC = nil
                    } else {
                        latchedPeakSkinC = snapshot.skinTemp
                    }
                }
            }
        } else {
            latchedBattery = false
            latchedSkin = false
            latchedPeakBatteryC = nil
            latchedPeakSkinC = nil
        }

        return latchedCPU || latchedGPU || latchedPMU || latchedBattery || latchedSkin
    }

    private func computeCoolingHeadroom(
        snapshot: ThermalSnapshot,
        safety: SafetyConfig,
        isLaptop: Bool
    ) -> Double {
        var margin: Double?
        func include(_ candidate: Double) {
            margin = margin.map { min($0, candidate) } ?? candidate
        }
        if snapshot.hasCPUTelemetry {
            include(safety.cpuStartC - snapshot.cpuHot)
        }
        if snapshot.hasGPUTelemetry {
            include(safety.gpuStartC - snapshot.gpuHot)
        }
        if snapshot.hasPMUTelemetry {
            include(safety.pmuStartC - snapshot.pmuMax)
        }
        if isLaptop {
            if snapshot.hasBatteryTelemetry {
                include(safety.batteryMaxC - snapshot.batteryTemp)
            }
            if snapshot.hasSkinTelemetry {
                include(safety.skinMaxC - snapshot.skinTemp)
            }
        }
        return margin ?? 0.0
    }

    private func computeSafetyRPMFloor(
        snapshot: ThermalSnapshot,
        safety: SafetyConfig,
        fan: FanReading,
        isLaptop: Bool
    ) -> Double {
        let minSpin = effectiveMinSpin(for: fan)
        let maxSpin = max(minSpin + 100, fan.maxRPM)

        var maxFrac = 0.0
        if snapshot.hasCPUTelemetry || latchedCPU {
            let t = snapshot.hasCPUTelemetry ? snapshot.cpuHot : (latchedPeakCPUC ?? safety.cpuFullC)
            maxFrac = max(maxFrac, progressFraction(t, start: safety.cpuStartC - safety.hysteresisC, full: safety.cpuFullC))
        }
        if snapshot.hasGPUTelemetry || latchedGPU {
            let t = snapshot.hasGPUTelemetry ? snapshot.gpuHot : (latchedPeakGPUC ?? safety.gpuFullC)
            maxFrac = max(maxFrac, progressFraction(t, start: safety.gpuStartC - safety.hysteresisC, full: safety.gpuFullC))
        }
        if snapshot.hasPMUTelemetry || latchedPMU {
            let t = snapshot.hasPMUTelemetry ? snapshot.pmuMax : (latchedPeakPMUC ?? (safety.pmuStartC + 8.0))
            maxFrac = max(maxFrac, progressFraction(t, start: safety.pmuStartC - safety.hysteresisC, full: safety.pmuStartC + 8.0))
        }
        if isLaptop {
            if snapshot.hasBatteryTelemetry || latchedBattery {
                let t = snapshot.hasBatteryTelemetry ? snapshot.batteryTemp : (latchedPeakBatteryC ?? (safety.batteryMaxC + 4.0))
                maxFrac = max(maxFrac, progressFraction(t, start: safety.batteryMaxC - safety.hysteresisC, full: safety.batteryMaxC + 4.0))
            }
            if snapshot.hasSkinTelemetry || latchedSkin {
                let t = snapshot.hasSkinTelemetry ? snapshot.skinTemp : (latchedPeakSkinC ?? (safety.skinMaxC + 4.0))
                maxFrac = max(maxFrac, progressFraction(t, start: safety.skinMaxC - safety.hysteresisC, full: safety.skinMaxC + 4.0))
            }
        }

        let effectiveFrac = min(1.0, max(0.72, maxFrac))
        return (minSpin + effectiveFrac * (maxSpin - minSpin)).rounded()
    }

    private func progressFraction(_ value: Double, start: Double, full: Double) -> Double {
        let span = max(1.0, full - start)
        return min(1.0, max(0.0, (value - start) / span))
    }

    private func computeMultiFanTargets(
        fans: [FanReading],
        profile: FanProfile,
        topology: MacTopology,
        cpuRPM: Double,
        gpuRPM: Double,
        pmuRPM: Double,
        ssdRPM: Double,
        safetyNow: Bool
    ) -> [Double] {
        let validFans = fans.filter { $0.isValid && $0.maxRPM > 0 }
        let nonZeroMins = validFans.map { effectiveMinSpin(for: $0) }.filter { $0 > 0 }
        let spinMin = profile.minRPM > 0 ? profile.minRPM : (nonZeroMins.max() ?? 1000)
        let spinSpan = max(1.0, profile.maxRPM - spinMin)

        func norm(_ rpm: Double) -> Double {
            guard rpm > 0 else { return 0 }
            return min(1.0, max(0.0, (rpm - spinMin) / spinSpan))
        }

        let uLeftRaw = max(norm(cpuRPM), norm(pmuRPM))
        let uRightRaw = max(norm(gpuRPM), norm(ssdRPM))

        let coupling = (topology == .multiFanWorkstation) ? 0.85 : 0.80
        var cLeft = max(uLeftRaw, uRightRaw * coupling)
        var cRight = max(uRightRaw, uLeftRaw * coupling)

        if abs(cLeft - cRight) > 0.12 {
            let ceiling = max(cLeft, cRight)
            if cLeft < cRight {
                cLeft = max(0.0, ceiling - 0.12)
            } else {
                cRight = max(0.0, ceiling - 0.12)
            }
        }

        let refMin = spinMin
        let refMax = max(refMin + 100, validFans.map(\.maxRPM).max() ?? profile.maxRPM)
        let profileCeilingFrac = safetyNow ? 1.0 : min(1.0, max(0.0, (profile.maxRPM - refMin) / max(1.0, refMax - refMin)))

        let rawMax = max(cpuRPM, max(gpuRPM, max(pmuRPM, ssdRPM)))
        let subThresholdZero = (cLeft <= 0 && cRight <= 0 && profile.minRPM == 0)

        var targets: [Double] = []
        targets.reserveCapacity(fans.count)

        for (idx, fan) in fans.enumerated() {
            guard fan.isValid && fan.maxRPM > 0 else {
                targets.append(fan.actualRPM)
                continue
            }
            if subThresholdZero && !safetyNow && fan.supportsZeroRPM {
                targets.append(min(fan.maxRPM, max(0, rawMax)))
                continue
            }

            let fanMin = effectiveMinSpin(for: fan)
            let u = (idx % 2 == 0) ? cLeft : cRight
            let scaledU = min(1.0, u * profileCeilingFrac)
            let rpm = fanMin + scaledU * max(0, fan.maxRPM - fanMin)
            targets.append(clampFanRPM(rpm, fan: fan))
        }

        return targets
    }

    private func applyZeroRPMAndFiltersLocked(
        fan: FanReading,
        desiredRPM: Double,
        profile: FanProfile,
        dt: Double,
        uptime: TimeInterval,
        alphaUp: Double,
        alphaDown: Double,
        slewMultiplier: Double,
        safetyActive: Bool,
        isFixedMode: Bool
    ) -> (targetRPM: Double, zeroHolding: Bool) {
        let minSpin = effectiveMinSpin(for: fan)
        let canStop = fan.supportsZeroRPM && !safetyActive && (profile.minRPM == 0 || (isFixedMode && desiredRPM == 0))

        let wasHeld = zeroRPMHoldingState[fan.index] ?? (fan.actualRPM < max(100, minSpin * 0.4))

        if canStop {
            let startThreshold = max(1.0, minSpin * 0.55)
            let stopThreshold = max(1.0, minSpin * 0.40)

            if wasHeld {
                if desiredRPM < startThreshold {
                    zeroRPMHoldingState[fan.index] = true
                    zeroRPMStopSince[fan.index] = nil
                    smoothedFanRPM[fan.index] = 0
                    return (0, true)
                } else {
                    zeroRPMHoldingState[fan.index] = false
                    zeroRPMStopSince[fan.index] = nil
                    let initialSpin = max(minSpin, desiredRPM)
                    smoothedFanRPM[fan.index] = initialSpin
                    return (clampFanRPM(initialSpin, fan: fan), false)
                }
            } else {
                if desiredRPM < stopThreshold {
                    let stopSince = zeroRPMStopSince[fan.index] ?? uptime
                    zeroRPMStopSince[fan.index] = stopSince
                    if !isFixedMode && (uptime - stopSince) < 10.0 {
                        smoothedFanRPM[fan.index] = minSpin
                        return (clampFanRPM(minSpin, fan: fan), false)
                    } else {
                        zeroRPMHoldingState[fan.index] = true
                        zeroRPMStopSince[fan.index] = nil
                        smoothedFanRPM[fan.index] = 0
                        return (0, true)
                    }
                } else {
                    zeroRPMStopSince[fan.index] = nil
                }
            }
        } else {
            zeroRPMHoldingState[fan.index] = false
            zeroRPMStopSince[fan.index] = nil
        }

        // Continuous-time Asymmetric EWMA + Slew-Rate Limiter
        let clampedDesired = clampFanRPM(desiredRPM, fan: fan)
        let prevSmoothed = smoothedFanRPM[fan.index] ?? {
            let seed = fan.actualRPM >= minSpin ? fan.actualRPM : clampedDesired
            return clampFanRPM(seed, fan: fan)
        }()

        let rawAlpha = clampedDesired >= prevSmoothed ? alphaUp : alphaDown
        let boundedAlpha = min(0.999, max(0.001, rawAlpha))
        let effectiveAlpha = 1.0 - pow(1.0 - boundedAlpha, dt)
        let ewmaTarget = prevSmoothed + effectiveAlpha * (clampedDesired - prevSmoothed)

        let maxUp = max(20.0, profile.rampUpPerSec) * slewMultiplier * dt
        let maxDown = max(10.0, profile.rampDownPerSec) * (safetyActive ? 1.5 : 1.0) * dt

        let delta = ewmaTarget - prevSmoothed
        let slewed: Double
        if delta > 0 {
            slewed = prevSmoothed + min(delta, maxUp)
        } else {
            slewed = prevSmoothed + max(delta, -maxDown)
        }

        var finalRPM = clampFanRPM(slewed, fan: fan).rounded()
        if !isFixedMode && profile.minRPM > 0 && finalRPM > 0 {
            let activeFloor = min(fan.maxRPM, max(minSpin, profile.minRPM))
            finalRPM = max(activeFloor, finalRPM)
        }
        smoothedFanRPM[fan.index] = finalRPM
        return (finalRPM, false)
    }

    private func enforcePostDeadband12PercentClamp(
        fans: [FanReading],
        finalTargets: inout [Double],
        shouldWrites: inout [Bool],
        isFixedMode: Bool,
        anyZeroRPMHold: Bool
    ) {
        guard !isFixedMode && !anyZeroRPMHold && fans.count >= 2 else { return }
        let validIndices = fans.indices.filter { fans[$0].isValid && fans[$0].maxRPM > 0 }
        guard validIndices.count >= 2 else { return }

        var appliedNorms = [Double](repeating: 0, count: fans.count)
        var maxNorm = -Double.infinity
        var minNorm = Double.infinity

        for i in validIndices {
            let fan = fans[i]
            let fanMin = effectiveMinSpin(for: fan)
            let span = max(1.0, fan.maxRPM - fanMin)
            let effectiveRPM = shouldWrites[i] ? finalTargets[i] : (lastWrittenRPM[fan.index] ?? finalTargets[i])
            let norm = min(1.0, max(0.0, (effectiveRPM - fanMin) / span))
            appliedNorms[i] = norm
            maxNorm = max(maxNorm, norm)
            minNorm = min(minNorm, norm)
        }

        if (maxNorm - minNorm) > 0.12 {
            let floorNorm = max(0.0, maxNorm - 0.12)
            for i in validIndices where appliedNorms[i] < floorNorm - 0.0001 {
                let fan = fans[i]
                let fanMin = effectiveMinSpin(for: fan)
                let clamped = clampFanRPM(fanMin + floorNorm * max(0, fan.maxRPM - fanMin), fan: fan)
                finalTargets[i] = clamped
                smoothedFanRPM[fan.index] = clamped
                shouldWrites[i] = true
            }
        }
    }

    private func clampFanRPM(_ rpm: Double, fan: FanReading) -> Double {
        if rpm <= 0 && fan.supportsZeroRPM {
            return 0
        }
        let lower = effectiveMinSpin(for: fan)
        let upper = max(lower, fan.maxRPM)
        return min(upper, max(lower, rpm)).rounded()
    }

    private func dominantDriver(cpu: Double, gpu: Double, pmu: Double, ssd: Double) -> String {
        var bestDriver = "cpu"
        var bestRPM = cpu
        if gpu > bestRPM {
            bestRPM = gpu
            bestDriver = "gpu"
        }
        if pmu > bestRPM {
            bestRPM = pmu
            bestDriver = "pmu"
        }
        if ssd > bestRPM {
            bestDriver = "ssd"
        }
        return bestDriver
    }
}
