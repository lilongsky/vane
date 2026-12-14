import Testing
import Foundation
@testable import VaneCore

// MARK: - Mocks

private final class MockHardwareProvider: HardwareProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var identity: HardwareIdentity
    private var nextSnapshot: ThermalSnapshot
    var onSample: (() -> Void)?

    init(identity: HardwareIdentity, initialSnapshot: ThermalSnapshot) {
        self.identity = identity
        self.nextSnapshot = initialSnapshot
    }

    func updateSnapshot(_ snapshot: ThermalSnapshot) {
        lock.lock()
        nextSnapshot = snapshot
        lock.unlock()
    }

    func hardwareIdentity() -> HardwareIdentity {
        lock.lock()
        defer { lock.unlock() }
        return identity
    }

    func sampleSnapshot() -> ThermalSnapshot {
        onSample?()
        lock.lock()
        defer { lock.unlock() }
        return nextSnapshot
    }
}

private final class MockHelperController: HelperControlling, @unchecked Sendable {
    private let lock = NSLock()
    var reachable: Bool = true
    var allowSetFan: Bool = true
    var failingFanIndex: Int?
    var allowRestoreAuto: Bool = true
    var events: [String] = []
    var writtenCommands: [(fanIndex: Int, rpm: Double)] = []
    var restoreAutoCalls: [Int?] = []
    var heartbeatCount: Int = 0
    var pingCount: Int = 0

    func ping() -> HelperStatus {
        lock.lock()
        defer { lock.unlock() }
        pingCount += 1
        return HelperStatus(reachable: reachable, version: 2, fanCount: 1, manualMask: 1, watchdogSeconds: 30, message: reachable ? "OK" : "unreachable")
    }

    func setFanRPM(fanIndex: Int, rpm: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let ok = reachable && allowSetFan && (failingFanIndex != fanIndex)
        events.append("SET:\(fanIndex):\(Int(rpm)):\(ok)")
        if ok {
            writtenCommands.append((fanIndex: fanIndex, rpm: rpm))
        }
        return ok
    }

    func restoreAutomatic(fanIndex: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let ok = reachable && allowRestoreAuto
        events.append("AUTO:\(ok)")
        restoreAutoCalls.append(fanIndex)
        return ok
    }

    func heartbeat() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        heartbeatCount += 1
        events.append("HEARTBEAT:\(reachable)")
        return reachable
    }
}

// MARK: - Test Fixtures

private func makeHardware(
    topology: MacTopology,
    fanCount: Int? = nil,
    isLaptop: Bool? = nil
) -> HardwareIdentity {
    let resolvedLaptop = isLaptop ?? topology.isLaptopTopology
    let resolvedFans: Int
    if let fanCount {
        resolvedFans = fanCount
    } else {
        switch topology {
        case .fanlessPassive: resolvedFans = 0
        case .compactSingleFanDesktop, .singleFanLaptop: resolvedFans = 1
        case .dualFanAsymmetricLaptop, .multiFanWorkstation: resolvedFans = 2
        }
    }
    return HardwareIdentity(
        modelIdentifier: "TestMac1,1",
        machineName: "Test Mac",
        chipName: "Apple Silicon",
        architecture: .appleSilicon,
        isLaptop: resolvedLaptop,
        coreCount: 12,
        fanCount: resolvedFans,
        detectedTopology: topology
    )
}

private func makeSnapshot(
    at date: Date = Date(timeIntervalSince1970: 1_700_000_000),
    monotonicUptimeSec: TimeInterval? = nil,
    topology: MacTopology = .compactSingleFanDesktop,
    fans: [FanReading]? = nil,
    powerSource: PowerSourceKind = .ac,
    lowPowerMode: Bool = false,
    smcConnected: Bool = true,
    hasCPUTelemetry: Bool? = nil,
    hasGPUTelemetry: Bool? = nil,
    hasPMUTelemetry: Bool? = nil,
    hasSSDTelemetry: Bool? = nil,
    hasBatteryTelemetry: Bool? = nil,
    hasSkinTelemetry: Bool? = nil,
    hasAmbientTelemetry: Bool? = nil,
    cpuHot: Double = 45,
    gpuHot: Double = 42,
    pmuMax: Double = 44,
    ssdMax: Double = 40,
    batteryTemp: Double = 30,
    skinTemp: Double = 32,
    ambientTemp: Double = 22
) -> ThermalSnapshot {
    let resolvedFans: [FanReading]
    if let fans {
        resolvedFans = fans
    } else {
        switch topology {
        case .fanlessPassive:
            resolvedFans = []
        case .compactSingleFanDesktop:
            resolvedFans = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1000, targetRPM: 1000, mode: .manual, supportsZeroRPM: false)]
        case .singleFanLaptop:
            resolvedFans = [FanReading(index: 0, label: "Main", minRPM: 0, maxRPM: 6200, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800)]
        case .dualFanAsymmetricLaptop:
            resolvedFans = [
                FanReading(index: 0, label: "Left", minRPM: 0, maxRPM: 6000, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800),
                FanReading(index: 1, label: "Right", minRPM: 0, maxRPM: 6500, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1900)
            ]
        case .multiFanWorkstation:
            resolvedFans = [
                FanReading(index: 0, label: "Left", minRPM: 1100, maxRPM: 3500, actualRPM: 1100, targetRPM: 1100, mode: .manual, supportsZeroRPM: false),
                FanReading(index: 1, label: "Right", minRPM: 1100, maxRPM: 3500, actualRPM: 1100, targetRPM: 1100, mode: .manual, supportsZeroRPM: false)
            ]
        }
    }
    let hw = makeHardware(topology: topology, fanCount: resolvedFans.count)
    return ThermalSnapshot(
        timestamp: date,
        monotonicUptimeSec: monotonicUptimeSec,
        hardware: hw,
        powerSource: powerSource,
        lowPowerMode: lowPowerMode,
        smcConnected: smcConnected,
        fans: resolvedFans,
        sensors: [],
        hasCPUTelemetry: hasCPUTelemetry,
        hasGPUTelemetry: hasGPUTelemetry,
        hasPMUTelemetry: hasPMUTelemetry,
        hasSSDTelemetry: hasSSDTelemetry,
        hasBatteryTelemetry: hasBatteryTelemetry,
        hasSkinTelemetry: hasSkinTelemetry,
        hasAmbientTelemetry: hasAmbientTelemetry,
        cpuHot: cpuHot,
        cpuAverage: cpuHot - 4,
        cpuEfficiencyMax: cpuHot - 8,
        cpuVirtualHot: cpuHot,
        gpuHot: gpuHot,
        gpuAverage: gpuHot - 3,
        gpuVirtualHot: gpuHot,
        pmuMax: pmuMax,
        ssdMax: ssdMax,
        batteryTemp: batteryTemp,
        skinTemp: skinTemp,
        ambientTemp: ambientTemp
    )
}

private func makeDate(year: Int = 2026, month: Int = 12, day: Int = 14, hour: Int, minute: Int) -> Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone.current
    comps.year = year
    comps.month = month // 2026-12-14 is Monday
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    return comps.date!
}

private func evaluateAndCommit(
    engine: ThermalEngine,
    snapshot: ThermalSnapshot,
    config: VaneConfig,
    calendar: Calendar = .current
) -> ControlDecision {
    let d = engine.evaluate(snapshot: snapshot, config: config, calendar: calendar)
    for (idx, fan) in snapshot.fans.enumerated() where idx < d.perFanShouldWrite.count && d.perFanShouldWrite[idx] {
        engine.commitHardwareWriteResult(
            fanIndex: fan.index,
            writtenRPM: d.perFanTargetRPM[idx],
            timestamp: snapshot.timestamp,
            monotonicUptimeSec: snapshot.monotonicUptimeSec,
            success: true
        )
    }
    return d
}

// MARK: - Tests

@Suite("ThermalEngine & Multi-Topology Simulation Tests")
struct ThermalEngineTests {

    // 1. Curve interpolation & clamping
    @Test func curveEvaluationClampingAndInterpolation() {
        let curve = ThermalCurve(points: [
            CurvePoint(tempC: 40, rpm: 1000),
            CurvePoint(tempC: 60, rpm: 2000),
            CurvePoint(tempC: 80, rpm: 4000)
        ])
        #expect(abs(curve.evaluate(at: 25) - 1000) <= 0.01)
        #expect(abs(curve.evaluate(at: 50) - 1500) <= 0.01)
        #expect(abs(curve.evaluate(at: 70) - 3000) <= 0.01)
        #expect(abs(curve.evaluate(at: 95) - 4000) <= 0.01)
        #expect(abs(ThermalCurve(points: []).evaluate(at: 50)) <= 0.01)
    }

    // 2. Compact single-fan desktop profiles & real fan bound scaling
    @Test func compactSingleFanDesktopProfilesAndScaling() {
        let miniFan = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1000, targetRPM: 1000, mode: .manual, supportsZeroRPM: false)]
        let miniProfiles = TopologyProfiles.defaultProfiles(for: .compactSingleFanDesktop, fans: miniFan)
        let byID = Dictionary(uniqueKeysWithValues: miniProfiles.map { ($0.id, $0) })

        #expect(byID["day_balanced"]?.minRPM == 1000)
        #expect(byID["day_balanced"]?.maxRPM == 4900)
        #expect(byID["evening_quiet"]?.minRPM == 1000)
        #expect(byID["evening_quiet"]?.maxRPM == 2800)
        #expect(byID["night_silent"]?.minRPM == 1000)
        #expect(byID["night_silent"]?.maxRPM == 2100)
        #expect(byID["performance"]?.minRPM == 1500)
        #expect(byID["performance"]?.maxRPM == 4900)

        let imacFan = [FanReading(index: 0, label: "Main", minRPM: 2100, maxRPM: 4800, actualRPM: 2100, targetRPM: 2100, mode: .manual, supportsZeroRPM: false)]
        let imacProfiles = TopologyProfiles.defaultProfiles(for: .compactSingleFanDesktop, fans: imacFan)
        let imacDay = imacProfiles.first { $0.id == "day_balanced" }!
        #expect(imacDay.minRPM == 2100)
        #expect(imacDay.maxRPM == 4800)
        #expect(imacDay.cpuCurve.points.first?.rpm == 2100)
        #expect(imacDay.cpuCurve.points.last?.rpm == 4800)
    }

    // 3. Single-core 90C sustained burst triggers fast ramp < 2s
    @Test func singleCore90CSustainedBurstFastRampUnder2Seconds() {
        let engine = ThermalEngine()
        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        var config = TopologyProfiles.defaultConfig(for: hw)
        config.controlMode = .fixedProfile
        config.fixedProfileID = "day_balanced"

        var baselineRPM = 0.0
        for s in 0..<3 {
            let d = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(Double(s)), topology: .compactSingleFanDesktop, cpuHot: 45), config: config)
            baselineRPM = d.perFanTargetRPM[0]
        }
        #expect(abs(baselineRPM - 1000) <= 80)

        let burst0 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(3), topology: .compactSingleFanDesktop, cpuHot: 90), config: config)
        let burst1 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(4), topology: .compactSingleFanDesktop, cpuHot: 90), config: config)
        let burst2 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(5), topology: .compactSingleFanDesktop, cpuHot: 90), config: config)

        #expect(burst0.safetyActive)
        #expect(burst1.derivativeBoostC > 3.0)
        #expect(burst0.perFanTargetRPM[0] - baselineRPM > 1000)
        #expect(burst2.perFanTargetRPM[0] >= 3800)
        #expect(burst0.perFanShouldWrite[0])
    }

    // 4. 1-second transient micro-spike does NOT false-trigger noisy fan surge
    @Test func oneSecondTransientMicroSpikeDoesNotSurge() {
        let engine = ThermalEngine()
        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        var config = TopologyProfiles.defaultConfig(for: hw)
        config.controlMode = .fixedProfile
        config.fixedProfileID = "day_balanced"

        var baselineRPM = 0.0
        for s in 0..<4 {
            let d = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(Double(s)), topology: .compactSingleFanDesktop, cpuHot: 45), config: config)
            baselineRPM = d.perFanTargetRPM[0]
        }

        let spike = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(4), topology: .compactSingleFanDesktop, cpuHot: 80), config: config)
        let after = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(5), topology: .compactSingleFanDesktop, cpuHot: 45), config: config)

        #expect(abs(spike.derivativeBoostC) <= 0.01)
        #expect(spike.perFanTargetRPM[0] - baselineRPM < 80)
        #expect(!spike.safetyActive)
        #expect(abs(after.derivativeBoostC) <= 0.01)
        #expect(after.perFanTargetRPM[0] - baselineRPM < 60)
    }

    // 5. CPU + GPU simultaneous moderate load activates synergy combo boost
    @Test func cpuGpuSynergyComboBoostOnlyWhenBothActive() {
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        var config = TopologyProfiles.defaultConfig(for: hw)
        config.controlMode = .fixedProfile
        config.fixedProfileID = "day_balanced"

        let engineSingle = ThermalEngine()
        let t0 = makeDate(hour: 12, minute: 0)
        let singleDomain = engineSingle.evaluate(
            snapshot: makeSnapshot(at: t0, topology: .compactSingleFanDesktop, cpuHot: 72, gpuHot: 40),
            config: config
        )
        #expect(abs(singleDomain.comboBoostC) <= 0.01)

        let engineCombo = ThermalEngine()
        let dualDomain = engineCombo.evaluate(
            snapshot: makeSnapshot(at: t0, topology: .compactSingleFanDesktop, cpuHot: 72, gpuHot: 70),
            config: config
        )
        #expect(dualDomain.comboBoostC > 3.0)
        #expect(dualDomain.effectiveCPUC > singleDomain.effectiveCPUC)
    }

    // 6. Safety hysteresis latches at 88C, holds at 87C and 83.0C, releases at <= 82.9C
    @Test func safetyHysteresisLatchesAt88AndHoldsAt87AndReleasesAt82_9() {
        let engine = ThermalEngine()
        let t0 = makeDate(hour: 23, minute: 50) // night_silent active
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let config = TopologyProfiles.defaultConfig(for: hw)

        let cool = engine.evaluate(snapshot: makeSnapshot(at: t0, topology: .compactSingleFanDesktop, cpuHot: 60), config: config)
        #expect(!cool.safetyActive)

        let trigger = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .compactSingleFanDesktop, cpuHot: 88.0), config: config)
        #expect(trigger.safetyActive)
        #expect(trigger.primaryDriver == "safety")

        let hold87 = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(2), topology: .compactSingleFanDesktop, cpuHot: 87.0), config: config)
        #expect(hold87.safetyActive)

        let hold83 = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(3), topology: .compactSingleFanDesktop, cpuHot: 83.0), config: config)
        #expect(hold83.safetyActive)

        let release82_9 = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(4), topology: .compactSingleFanDesktop, cpuHot: 82.9), config: config)
        #expect(!release82_9.safetyActive)
    }

    // 7. GPU and PMU safety hysteresis
    @Test func gpuAndPmuSafetyHysteresis() {
        let engine = ThermalEngine()
        let t0 = makeDate(hour: 14, minute: 0)
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))

        #expect(engine.evaluate(snapshot: makeSnapshot(at: t0, cpuHot: 50, gpuHot: 84.0), config: config).safetyActive)
        #expect(engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 50, gpuHot: 80.0), config: config).safetyActive)
        #expect(!engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(2), cpuHot: 50, gpuHot: 78.9), config: config).safetyActive)

        #expect(engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(3), cpuHot: 50, gpuHot: 50, pmuMax: 90.0), config: config).safetyActive)
        #expect(engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(4), cpuHot: 50, gpuHot: 50, pmuMax: 86.0), config: config).safetyActive)
        #expect(!engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(5), cpuHot: 50, gpuHot: 50, pmuMax: 84.9), config: config).safetyActive)
    }

    // 8. Laptop battery & skin safety override
    @Test func laptopBatteryAndSkinSafetyProtection() {
        let engine = ThermalEngine()
        let t0 = makeDate(hour: 12, minute: 0)
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .singleFanLaptop))

        let hotBattery = engine.evaluate(
            snapshot: makeSnapshot(at: t0, topology: .singleFanLaptop, cpuHot: 48, gpuHot: 45, batteryTemp: 39.0, skinTemp: 35),
            config: config
        )
        #expect(hotBattery.safetyActive)
        #expect(!hotBattery.zeroRPMHolding)
        #expect(hotBattery.perFanTargetRPM[0] >= 4500)

        let holdBattery = engine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .singleFanLaptop, cpuHot: 48, gpuHot: 45, batteryTemp: 35.0, skinTemp: 35),
            config: config
        )
        #expect(holdBattery.safetyActive)

        let coolBattery = engine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(2), topology: .singleFanLaptop, cpuHot: 48, gpuHot: 45, batteryTemp: 32.9, skinTemp: 35),
            config: config
        )
        #expect(!coolBattery.safetyActive)

        let hotSkin = engine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(3), topology: .singleFanLaptop, cpuHot: 48, gpuHot: 45, batteryTemp: 30, skinTemp: 44.5),
            config: config
        )
        #expect(hotSkin.safetyActive)
    }

    // 9. Ambient TA0P compensation bounded
    @Test func ambientCompensationBounded() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        let normal = engine.evaluate(snapshot: makeSnapshot(at: t0, ambientTemp: 22), config: config)
        #expect(abs(normal.ambientDeltaC) <= 0.01)

        let warm = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), ambientTemp: 32), config: config)
        #expect(abs(warm.ambientDeltaC - 3.5) <= 0.01)

        let extreme = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(2), ambientTemp: 55), config: config)
        #expect(abs(extreme.ambientDeltaC - 6.0) <= 0.01)
    }

    // 10. 90-second thermal soak estimator
    @Test func thermalSoakEstimator90SecondBuildAndCoolDecay() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        var lastSoak = 0.0
        for step in 0..<90 {
            let t = t0.addingTimeInterval(Double(step) * 2.0)
            let d = engine.evaluate(
                snapshot: makeSnapshot(at: t, cpuHot: 78, gpuHot: 75, skinTemp: 41),
                config: config
            )
            lastSoak = d.soakBoostC
        }
        #expect(lastSoak > 4.0)

        var cooledSoak = lastSoak
        for step in 1...10 {
            let t = t0.addingTimeInterval(180 + Double(step) * 2.0)
            let d = engine.evaluate(
                snapshot: makeSnapshot(at: t, cpuHot: 42, gpuHot: 40, skinTemp: 32),
                config: config
            )
            cooledSoak = d.soakBoostC
        }
        #expect(cooledSoak < lastSoak)
        #expect(cooledSoak > 2.5)
    }

    // 11. Overnight wraparound schedule (23:30 -> 08:00) & weekday vs weekend selection
    @Test func overnightScheduleWraparoundAndWeekdayWeekend() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let cal = Calendar(identifier: .gregorian)

        let monDay = makeDate(year: 2026, month: 12, day: 14, hour: 14, minute: 0)
        let monEvening = makeDate(year: 2026, month: 12, day: 14, hour: 22, minute: 15)
        let monLate = makeDate(year: 2026, month: 12, day: 14, hour: 23, minute: 45)
        let tueEarly = makeDate(year: 2026, month: 12, day: 15, hour: 3, minute: 30)
        let tuePreOpen = makeDate(year: 2026, month: 12, day: 15, hour: 7, minute: 59)
        let tueOpen = makeDate(year: 2026, month: 12, day: 15, hour: 8, minute: 0)

        #expect(engine.evaluate(snapshot: makeSnapshot(at: monDay), config: config, calendar: cal).activeProfileID == "day_balanced")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: monEvening), config: config, calendar: cal).activeProfileID == "evening_quiet")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: monLate), config: config, calendar: cal).activeProfileID == "night_silent")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: tueEarly), config: config, calendar: cal).activeProfileID == "night_silent")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: tuePreOpen), config: config, calendar: cal).activeProfileID == "night_silent")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: tueOpen), config: config, calendar: cal).activeProfileID == "day_balanced")

        let satMorning = makeDate(year: 2026, month: 12, day: 19, hour: 9, minute: 0)
        let satLateMorning = makeDate(year: 2026, month: 12, day: 19, hour: 10, minute: 30)
        #expect(engine.evaluate(snapshot: makeSnapshot(at: satMorning), config: config, calendar: cal).activeProfileID == "night_silent")
        #expect(engine.evaluate(snapshot: makeSnapshot(at: satLateMorning), config: config, calendar: cal).activeProfileID == "day_balanced")
    }

    // 12. Schedule validator detects gaps & overlaps
    @Test func scheduleValidatorDetectsGapsAndOverlaps() {
        let defaultRules = TopologyProfiles.defaultSchedules(for: .compactSingleFanDesktop)
        let valid = TopologyProfiles.validateSchedules(defaultRules)
        #expect(valid.isValid)
        #expect(valid.uncoveredMinutesWeekday == 0)
        #expect(valid.overlappingMinutesWeekend == 0)

        let gapped = [ScheduleRule(startMinute: 480, endMinute: 1200, days: .all, profileID: "day_balanced")]
        let gapResult = TopologyProfiles.validateSchedules(gapped)
        #expect(gapResult.hasGaps)
        #expect(!gapResult.hasOverlaps)
        #expect(gapResult.uncoveredMinutesWeekday == 1440 - 720)

        let overlapped = [
            ScheduleRule(startMinute: 0, endMinute: 900, days: .weekday, profileID: "day_balanced"),
            ScheduleRule(startMinute: 600, endMinute: 1440, days: .weekday, profileID: "evening_quiet")
        ]
        let overlapResult = TopologyProfiles.validateSchedules(overlapped)
        #expect(overlapResult.hasOverlaps)
        #expect(overlapResult.overlappingMinutesWeekday == 300)
    }

    // 13. Laptop 0-RPM start/stop hysteresis using production F*Mn=0 + minRunningRPM=1800
    @Test func laptopZeroRPMStartStopHysteresisPreventsChattering() {
        let engine = ThermalEngine()
        let fans = [FanReading(index: 0, label: "Main", minRPM: 0, maxRPM: 6200, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800)]
        let config = TopologyProfiles.defaultConfig(for: .singleFanLaptop, fans: fans)
        let t0 = makeDate(hour: 12, minute: 0)

        let cool = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0, topology: .singleFanLaptop, fans: fans, cpuHot: 45, gpuHot: 42), config: config)
        #expect(cool.perFanTargetRPM[0] == 0)
        #expect(cool.zeroRPMHolding)

        _ = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .singleFanLaptop, fans: fans, cpuHot: 66, gpuHot: 45), config: config)
        let warm2 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(2), topology: .singleFanLaptop, fans: fans, cpuHot: 68, gpuHot: 45), config: config)
        #expect(!warm2.zeroRPMHolding)
        #expect(warm2.perFanTargetRPM[0] >= 1800)

        for sec in 3...11 {
            let hold = evaluateAndCommit(
                engine: engine,
                snapshot: makeSnapshot(at: t0.addingTimeInterval(Double(sec)), topology: .singleFanLaptop, fans: fans, cpuHot: 45, gpuHot: 42),
                config: config
            )
            #expect(hold.perFanTargetRPM[0] >= 1800)
            #expect(!hold.zeroRPMHolding)
        }

        let stopped = evaluateAndCommit(
            engine: engine,
            snapshot: makeSnapshot(at: t0.addingTimeInterval(13), topology: .singleFanLaptop, fans: fans, cpuHot: 45, gpuHot: 42),
            config: config
        )
        #expect(stopped.perFanTargetRPM[0] == 0)
        #expect(stopped.zeroRPMHolding)
    }

    // 14. Laptop battery quiet offset
    @Test func laptopBatteryQuietOffset() {
        let hw = makeHardware(topology: .singleFanLaptop)
        var config = TopologyProfiles.defaultConfig(for: hw)
        config.controlMode = .fixedProfile
        config.fixedProfileID = "performance"
        config.batteryQuietOffsetRPM = 300

        let t0 = makeDate(hour: 12, minute: 0)
        let acEngine = ThermalEngine()
        let batEngine = ThermalEngine()

        var acRPM = 0.0
        var batRPM = 0.0
        for s in 0..<8 {
            let t = t0.addingTimeInterval(Double(s))
            acRPM = acEngine.evaluate(snapshot: makeSnapshot(at: t, topology: .singleFanLaptop, powerSource: .ac, cpuHot: 72, gpuHot: 45), config: config).perFanTargetRPM[0]
            batRPM = batEngine.evaluate(snapshot: makeSnapshot(at: t, topology: .singleFanLaptop, powerSource: .battery, cpuHot: 72, gpuHot: 45), config: config).perFanTargetRPM[0]
        }
        #expect(batRPM < acRPM)
    }

    // 15. Dual-fan asymmetric F0Mx != F1Mx normalization & post-deadband <= 12% beat-frequency clamp
    @Test func dualFanAsymmetricNormalizationAndPostDeadband12PercentClamp() {
        let engine = ThermalEngine()
        let fans = [
            FanReading(index: 0, label: "Left", minRPM: 0, maxRPM: 6000, actualRPM: 2000, targetRPM: 2000, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800),
            FanReading(index: 1, label: "Right", minRPM: 0, maxRPM: 6500, actualRPM: 2100, targetRPM: 2100, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1900)
        ]
        var config = TopologyProfiles.defaultConfig(for: .dualFanAsymmetricLaptop, fans: fans)
        config.controlMode = .fixedProfile
        config.fixedProfileID = "day_balanced"
        config.deadbandRPM = 80 // Large deadband to verify post-deadband clamp prevents >12% applied skew

        let t0 = makeDate(hour: 12, minute: 0)
        var lastDecision: ControlDecision?
        var applied = [2000.0, 2100.0]

        for s in 0..<30 {
            let d = evaluateAndCommit(
                engine: engine,
                snapshot: makeSnapshot(at: t0.addingTimeInterval(Double(s)), topology: .dualFanAsymmetricLaptop, fans: fans, cpuHot: 84, gpuHot: 42),
                config: config
            )
            lastDecision = d
            for i in 0..<2 where d.perFanShouldWrite[i] {
                applied[i] = d.perFanTargetRPM[i]
            }
            let n0 = (applied[0] - 1800.0) / (6000.0 - 1800.0)
            let n1 = (applied[1] - 1900.0) / (6500.0 - 1900.0)
            #expect(abs(n0 - n1) <= 0.1205)
        }
        let d = lastDecision!
        #expect(d.perFanTargetRPM[0] != d.perFanTargetRPM[1])
    }

    // 16. Multi-fan workstation smoothing and continuous baseline
    @Test func multiFanWorkstationSmoothingAndBaseline() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .multiFanWorkstation))
        let t0 = makeDate(hour: 12, minute: 0)

        let idle = engine.evaluate(snapshot: makeSnapshot(at: t0, topology: .multiFanWorkstation, cpuHot: 42, gpuHot: 40), config: config)
        #expect(idle.perFanTargetRPM.count == 2)
        #expect(idle.perFanTargetRPM[0] >= 1100)
        #expect(!idle.zeroRPMHolding)

        let warm = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .multiFanWorkstation, cpuHot: 72, gpuHot: 70), config: config)
        #expect(warm.perFanTargetRPM[0] - idle.perFanTargetRPM[0] <= 150)
    }

    // 17. Fanless MacBook Air passive headroom & never writes RPM
    @Test func fanlessPassiveHeadroomAndNeverWritesRPM() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .fanlessPassive))
        let t0 = makeDate(hour: 12, minute: 0)

        let d = engine.evaluate(snapshot: makeSnapshot(at: t0, topology: .fanlessPassive, cpuHot: 75, gpuHot: 70, pmuMax: 60, batteryTemp: 34, skinTemp: 39), config: config)
        #expect(d.reason == "passive")
        #expect(d.perFanTargetRPM.isEmpty)
        #expect(d.perFanShouldWrite.isEmpty)
        #expect(abs(d.coolingHeadroomC - 5.0) <= 0.01)
        #expect(!d.safetyActive)
    }

    // 18. Sleep/wake wall-clock jump > 5s recovery
    @Test func sleepWakeWallClockJumpRecovery() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        _ = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        let steady = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(!steady.perFanShouldWrite[0])

        let afterWake = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(31), cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(afterWake.perFanShouldWrite[0])
        #expect(engine.recoveryMetrics.wakeRecoveries == 1)
    }

    // 19. External F0md=0 automatic drop recovery
    @Test func externalAutomaticResetF0md0Recovery() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        _ = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        let steady = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(!steady.perFanShouldWrite[0])

        let droppedFan = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1000, targetRPM: 1000, mode: .automatic, supportsZeroRPM: false)]
        let recovered = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(2), fans: droppedFan, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(recovered.perFanShouldWrite[0])
        #expect(engine.recoveryMetrics.externalModeRecoveries == 1)
    }

    // 20. Temporary timed override (profile, fixed:<rpm>, auto) and expiration
    @Test func timedOverrideProfileFixedAndExpiration() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        engine.setOverride(mode: "performance", durationSeconds: 60, now: t0)
        let perf = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 45), config: config)
        #expect(perf.reason == "override")
        #expect(perf.activeProfileID == "performance")
        #expect(perf.perFanTargetRPM[0] >= 1500)

        engine.setOverride(mode: "fixed:3200", durationSeconds: 30, now: t0.addingTimeInterval(2))
        let fixed = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(10), cpuHot: 45), config: config)
        #expect(fixed.reason == "override_fixed")
        #expect(fixed.primaryDriver == "fixed")

        let expired = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(35), cpuHot: 45), config: config)
        #expect(expired.reason == "schedule")
        #expect(expired.activeProfileID == "day_balanced")
    }

    // 21. Fixed RPM override still protected by 5C safety hysteresis
    @Test func fixedOverrideStillProtectedBySafety() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        engine.setOverride(mode: "fixed:1000", durationSeconds: 300, now: t0)
        let hot = engine.evaluate(snapshot: makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 92), config: config)
        #expect(hot.safetyActive)
        #expect(hot.primaryDriver == "safety")
        #expect(hot.perFanTargetRPM[0] > 3500)
    }

    // 22. Topology override takes precedence over detected topology
    @Test func topologyOverrideTakesPrecedence() {
        let engine = ThermalEngine()
        let hw = makeHardware(topology: .fanlessPassive)
        var config = TopologyProfiles.defaultConfig(for: .compactSingleFanDesktop)
        config.topologyOverride = .compactSingleFanDesktop
        let snap = ThermalSnapshot(
            timestamp: makeDate(hour: 12, minute: 0),
            hardware: hw,
            powerSource: .ac,
            lowPowerMode: false,
            smcConnected: true,
            fans: [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1200, targetRPM: 1200, mode: .manual, supportsZeroRPM: false)],
            sensors: [],
            cpuHot: 55, cpuAverage: 50, cpuEfficiencyMax: 45, cpuVirtualHot: 55,
            gpuHot: 45, gpuAverage: 42, gpuVirtualHot: 45,
            pmuMax: 44, ssdMax: 40, batteryTemp: 0, skinTemp: 33, ambientTemp: 22
        )
        let d = engine.evaluate(snapshot: snap, config: config)
        #expect(d.topology == .compactSingleFanDesktop)
        #expect(d.perFanTargetRPM.count == 1)
    }

    // 23. Apple Automatic mode & disabled master switch never write manual RPM
    @Test func appleAutomaticAndDisabledOverrideNeverWriteManualRPM() {
        let engine = ThermalEngine()
        var config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        config.controlMode = .appleAutomatic

        let autoDec = engine.evaluate(snapshot: makeSnapshot(at: makeDate(hour: 12, minute: 0), cpuHot: 75), config: config)
        #expect(autoDec.reason == "apple_auto")
        #expect(autoDec.primaryDriver == "auto")
        #expect(autoDec.perFanShouldWrite == [false])

        // enabled == false MUST override an active timed override
        config.controlMode = .smartSchedule
        config.enabled = false
        engine.setOverride(mode: "performance", durationSeconds: 600, now: makeDate(hour: 12, minute: 0))
        let disabledDec = engine.evaluate(snapshot: makeSnapshot(at: makeDate(hour: 12, minute: 1), cpuHot: 75), config: config)
        #expect(disabledDec.reason == "apple_auto")
        #expect(disabledDec.perFanShouldWrite == [false])
    }

    // 24. Deadband and 15-second keepalive heartbeat write policy
    @Test func deadbandAnd15sKeepalive() {
        let engine = ThermalEngine()
        var config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        config.keepaliveSec = 15
        config.deadbandRPM = 25
        let t0 = makeDate(hour: 12, minute: 0)

        let first = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0, monotonicUptimeSec: 100, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(first.perFanShouldWrite[0])

        for sec in 1...14 {
            let tick = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(Double(sec)), monotonicUptimeSec: 100 + Double(sec), cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
            #expect(!tick.perFanShouldWrite[0])
        }

        let at15 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(15), monotonicUptimeSec: 115, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38), config: config)
        #expect(at15.perFanShouldWrite[0])
    }

    // 25. ConfigStore atomic round-trip persistence + invalid JSON fallback
    @Test func configStoreAtomicRoundTripAndInvalidFallback() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(baseDirectory: tmpDir)
        let hw = makeHardware(topology: .compactSingleFanDesktop)

        var cfg = TopologyProfiles.defaultConfig(for: hw)
        cfg.deadbandRPM = 42
        cfg.languageCode = "zh-Hans"
        try store.saveConfig(cfg, notify: false)

        let loaded = store.loadConfig(fallbackHardware: hw)
        #expect(loaded.deadbandRPM == 42)
        #expect(loaded.languageCode == "zh-Hans")
        #expect(loaded.profiles.count == cfg.profiles.count)

        try Data("{ invalid json !!!".utf8).write(to: store.configURL, options: .atomic)
        let fallback = store.loadConfig(fallbackHardware: hw)
        #expect(fallback.deadbandRPM == 25)
        #expect(!fallback.profiles.isEmpty)
    }

    // 26. ConfigStore status throttling & override file persistence
    @Test func configStoreStatusAndOverridePersistence() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-status-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(baseDirectory: tmpDir)
        let t0 = makeDate(hour: 12, minute: 0)
        let snap = makeSnapshot(at: t0)
        let dec = ThermalEngine().evaluate(snapshot: snap, config: TopologyProfiles.defaultConfig(for: snap.hardware))
        let helper = HelperStatus(reachable: true, version: 1, fanCount: 1, manualMask: 1, watchdogSeconds: 30, message: "OK")

        let s1 = VaneStatusSnapshot(updatedAt: t0, rssKB: 18000, hardware: snap.hardware, snapshot: snap, decision: dec, helper: helper, overrideState: nil)
        store.saveStatus(s1, minInterval: 5.0, force: false)
        XCTAssertOrExpect: do {
            #expect(store.loadStatus()?.rssKB == 18000)
        }

        let s2 = VaneStatusSnapshot(updatedAt: t0.addingTimeInterval(1), rssKB: 22000, hardware: snap.hardware, snapshot: snap, decision: dec, helper: helper, overrideState: nil)
        store.saveStatus(s2, minInterval: 5.0, force: false)
        #expect(store.loadStatus()?.rssKB == 18000)

        store.saveStatus(s2, minInterval: 5.0, force: true)
        #expect(store.loadStatus()?.rssKB == 22000)

        try store.saveOverride(OverrideState(mode: "performance", expiresAt: t0.addingTimeInterval(60)), notify: false)
        #expect(store.loadOverride(now: t0.addingTimeInterval(10))?.mode == "performance")
        #expect(store.loadOverride(now: t0.addingTimeInterval(65)) == nil)
    }

    // 27. IPC command parsing & UNIX socket round-trip
    @Test func ipcCommandParsingAndRoundTrip() throws {
        #expect(VaneIPCCommand.parse("PING") == .ping)
        #expect(VaneIPCCommand.parse("STATUS") == .status)
        #expect(VaneIPCCommand.parse("OVERRIDE performance 60") == .setOverride(mode: "performance", minutes: 60))
        #expect(VaneIPCCommand.parse("CLEAR_OVERRIDE") == .clearOverride)
        #expect(VaneIPCCommand.parse("RESUME") == .resume)
        #expect(VaneIPCCommand.parse("") == nil)

        let shortDir = URL(fileURLWithPath: "/tmp/vane-ipc-\(Int.random(in: 1000...99999))", isDirectory: true)
        try FileManager.default.createDirectory(at: shortDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shortDir) }
        let sockURL = shortDir.appendingPathComponent("v.sock")

        let server = VaneIPCServer(socketURL: sockURL) { cmd in
            switch cmd {
            case .ping: return "PONG"
            case .setOverride(let mode, let mins): return "SET:\(mode):\(Int(mins ?? 0))"
            case .resume: return "RESUMED"
            default: return "OK"
            }
        }
        #expect(server.start())
        defer { server.stop() }

        #expect(VaneIPCClient.send(.ping, socketURL: sockURL) == "PONG")
        #expect(VaneIPCClient.send(.setOverride(mode: "night_silent", minutes: 120), socketURL: sockURL) == "SET:night_silent:120")
        #expect(VaneIPCClient.send(.resume, socketURL: sockURL) == "RESUMED")
    }

    // 28. LaunchAtLoginManager plist lifecycle
    @Test func launchAtLoginManagerPlistLifecycle() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-launch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let plistURL = tmpDir.appendingPathComponent("com.lilongsky.vane.plist")

        let manager = LaunchAtLoginManager(plistURL: plistURL)
        #expect(!manager.isEnabled())

        try manager.setEnabled(true, executablePath: "/Applications/Vane.app/Contents/MacOS/Vane", runLaunchctl: false)
        #expect(manager.isEnabled())

        let data = try Data(contentsOf: plistURL)
        let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(dict?["Label"] as? String == "com.lilongsky.vane")
        #expect(dict?["RunAtLoad"] as? Bool == true)
        #expect((dict?["ProgramArguments"] as? [String])?.first == "/Applications/Vane.app/Contents/MacOS/Vane")

        try manager.setEnabled(false, runLaunchctl: false)
        #expect(!manager.isEnabled())
    }

    // 29. ControlLoopRunner tick orchestration, keepalive heartbeat, history ring & restoreAutomatic on stop
    @Test func controlLoopRunnerOrchestratesWritesKeepaliveAndRestoreAutomaticOnStop() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-loop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 100, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38))
        let helper = MockHelperController()
        let store = ConfigStore(baseDirectory: tmpDir)
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: store, maxHistoryCount: 15)
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)

        let r0 = runner.performTick()
        #expect(r0.decision.perFanShouldWrite[0])
        #expect(helper.writtenCommands.count == 1)

        for sec in 1...14 {
            provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(Double(sec)), monotonicUptimeSec: 100 + Double(sec), cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38))
            _ = runner.performTick()
        }
        #expect(helper.writtenCommands.count == 1)

        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(15), monotonicUptimeSec: 115, cpuHot: 40, gpuHot: 38, pmuMax: 42, ssdMax: 38))
        _ = runner.performTick()
        #expect(helper.writtenCommands.count + helper.heartbeatCount >= 2)
        #expect(runner.recentHistory().count == 15)
        // Verify 2s status.json polling disk writes are disabled
        #expect(store.loadStatus() == nil)

        runner.stop(restoreAutomaticOnExit: true)
        #expect(helper.restoreAutoCalls.count == 1)
    }

    // 30. Round 1 Regression: Missing telemetry fails safe to AUTO and NEVER clears active safety latch
    @Test func missingTelemetryFailSafeDropsToAutoAndPreservesSafetyLatch() {
        let engine = ThermalEngine()
        let hw = makeHardware(topology: .singleFanLaptop)
        let config = TopologyProfiles.defaultConfig(for: hw)
        let t0 = makeDate(hour: 12, minute: 0)

        // Latch safety at 96C CPU
        let hot = engine.evaluate(snapshot: makeSnapshot(at: t0, topology: .singleFanLaptop, cpuHot: 96, gpuHot: 55, batteryTemp: 32, skinTemp: 35), config: config)
        #expect(hot.safetyActive)
        #expect(hot.perFanTargetRPM[0] == 6200)

        // Tick 1 of missing CPU+GPU telemetry (sensor dropout reporting 0C) -> latch MUST stay active!
        let drop1 = engine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .singleFanLaptop, hasCPUTelemetry: false, hasGPUTelemetry: false, cpuHot: 0, gpuHot: 0, batteryTemp: 32, skinTemp: 35),
            config: config
        )
        #expect(drop1.safetyActive)

        // Tick 2 of missing CPU+GPU telemetry -> drops manual control to auto_fallback_invalid_telemetry, latch STILL preserved!
        let drop2 = engine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(2), topology: .singleFanLaptop, hasCPUTelemetry: false, hasGPUTelemetry: false, cpuHot: 0, gpuHot: 0, batteryTemp: 32, skinTemp: 35),
            config: config
        )
        #expect(drop2.reason == "auto_fallback_invalid_telemetry")
        #expect(drop2.perFanShouldWrite == [false])
        #expect(drop2.safetyActive)

        // Also verify battery latch cannot clear when battery telemetry drops out
        let batEngine = ThermalEngine()
        let batHot = batEngine.evaluate(snapshot: makeSnapshot(at: t0, topology: .singleFanLaptop, cpuHot: 50, batteryTemp: 39.5, skinTemp: 34), config: config)
        #expect(batHot.safetyActive)
        let batDrop = batEngine.evaluate(
            snapshot: makeSnapshot(at: t0.addingTimeInterval(1), topology: .singleFanLaptop, hasBatteryTelemetry: false, cpuHot: 50, batteryTemp: 0, skinTemp: 34),
            config: config
        )
        #expect(batDrop.safetyActive)
    }

    // 31. Round 1 Regression: Night Silent 96C reaches full RPM IMMEDIATELY on tick 1 (no 17s slew lag!)
    @Test func safetyFloorBypassesNightSilentSlewForInstant96CResponse() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let night = makeDate(hour: 23, minute: 50) // night_silent (rampUpPerSec=75, maxRPM=2100)

        _ = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: night, cpuHot: 45), config: config)
        let emergency = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: night.addingTimeInterval(1), cpuHot: 96), config: config)
        #expect(emergency.activeProfileID == "night_silent")
        #expect(emergency.safetyActive)
        #expect(emergency.perFanTargetRPM[0] == 4900)
        #expect(emergency.perFanShouldWrite[0])
    }

    // 32. Round 1 Regression: Failed helper SET retries on next tick and is NOT masked by heartbeat
    @Test func failedHardwareWriteRetriesOnNextTickAndNotMaskedByHeartbeat() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, cpuHot: 65))
        let helper = MockHelperController()
        helper.allowSetFan = false // SET fails while heartbeat succeeds

        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }
        let tick1 = runner.performTick()
        #expect(tick1.decision.perFanShouldWrite[0])
        #expect(helper.writtenCommands.isEmpty)
        #expect(helper.heartbeatCount == 0) // heartbeat must NOT mask a failed SET!

        // Next tick with SET restored -> MUST retry immediately without waiting 15s keepalive!
        helper.allowSetFan = true
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(1), cpuHot: 65))
        let tick2 = runner.performTick()
        #expect(tick2.decision.perFanShouldWrite[0])
        #expect(helper.writtenCommands.count == 1)
    }

    // 33. Round 1 Regression: stop() serializes behind in-flight performTick() and retries failed AUTO
    @Test func stopSerializedBehindInFlightTickAndRetriesFailedAuto() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, cpuHot: 65))
        let helper = MockHelperController()
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))

        let tickEntered = DispatchSemaphore(value: 0)
        let allowTickContinue = DispatchSemaphore(value: 0)
        provider.onSample = {
            tickEntered.signal()
            _ = allowTickContinue.wait(timeout: .now() + 2.0)
        }

        runner.start(startIPCServer: false, intervalSeconds: 10.0, observeSleepWake: false)
        #expect(tickEntered.wait(timeout: .now() + 2.0) == .success)

        // While performTick is mid-flight before writing SET, call stop() on another thread
        let stopFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            runner.stop(restoreAutomaticOnExit: true)
            stopFinished.signal()
        }

        // Release in-flight sample; stop() should wait, and in-flight tick should see invalidated generation and NOT write SET after AUTO!
        Thread.sleep(forTimeInterval: 0.05)
        provider.onSample = nil
        allowTickContinue.signal()
        #expect(stopFinished.wait(timeout: .now() + 2.0) == .success)

        // Last event MUST be AUTO:true (never SET after AUTO!)
        #expect(helper.events.last == "AUTO:true")

        // Also verify failed AUTO retries when switching to appleAutomatic
        let runner2 = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner2.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner2.stop(restoreAutomaticOnExit: false) }
        _ = runner2.performTick()
        helper.allowRestoreAuto = false
        var cfg = runner2.currentConfig()
        cfg.controlMode = .appleAutomatic
        runner2.updateConfig(cfg, save: false)
        _ = runner2.performTick() // AUTO fails
        let autoCountBefore = helper.restoreAutoCalls.count

        helper.allowRestoreAuto = true
        _ = runner2.performTick() // Retries AUTO cleanly!
        #expect(helper.restoreAutoCalls.count == autoCountBefore + 1)
    }

    // 34. Round 1 Regression: Consecutive >10C ramp confirms instead of resetting spike streak
    @Test func consecutiveLargeRampDoesNotSuppressDerivativeBoost() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        _ = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, cpuHot: 45), config: config)
        let ramp1 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(1), monotonicUptimeSec: 11, cpuHot: 58), config: config)
        #expect(abs(ramp1.derivativeBoostC) <= 0.01) // 1st jump guarded

        // 2nd consecutive +13C jump (58 -> 71) MUST confirm and fire derivative boost!
        let ramp2 = evaluateAndCommit(engine: engine, snapshot: makeSnapshot(at: t0.addingTimeInterval(2), monotonicUptimeSec: 12, cpuHot: 71), config: config)
        #expect(ramp2.derivativeBoostC > 4.0)
    }

    // 35. Round 1/2 Regression: Explicit handleWillSleep & handleDidWake 2-tick settling + sleeping blocks late SET
    @Test func explicitWillSleepAndDidWakeSettling() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-sleep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 100, cpuHot: 65))
        let helper = MockHelperController()
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))

        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }

        // Wait for initial tick
        let initDeadline = Date().addingTimeInterval(1.0)
        while helper.writtenCommands.isEmpty && Date() < initDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(helper.writtenCommands.count == 1)

        runner.handleWillSleep()
        #expect(runner.currentLifecycleState == .sleeping)
        #expect(helper.restoreAutoCalls.count == 1)

        // Any queued triggerTickAsync during .sleeping MUST NOT write SET
        let writesBeforeSleepTrigger = helper.writtenCommands.count
        runner.triggerTickAsync()
        Thread.sleep(forTimeInterval: 0.05)
        #expect(helper.writtenCommands.count == writesBeforeSleepTrigger)

        // Wake up via handleDidWake(): transitions .sleeping -> .running and settles for 2 ticks
        runner.handleDidWake()
        #expect(runner.currentLifecycleState == .running)
        // handleDidWake runs 1 tick asynchronously; wait briefly for tick 1 (wake_settling)
        Thread.sleep(forTimeInterval: 0.05)
        #expect(helper.writtenCommands.count == writesBeforeSleepTrigger)

        let w2 = runner.performTick()
        #expect(w2.decision.reason == "wake_settling")
        #expect(w2.decision.perFanShouldWrite == [false])

        let w3 = runner.performTick()
        #expect(w3.decision.reason == "schedule")
        #expect(w3.decision.perFanShouldWrite == [true])
        #expect(helper.writtenCommands.count == writesBeforeSleepTrigger + 1)
    }

    // 36. Gate 2 Regression: VaneIPCServer sends >12KB (85-sensor) STATUS JSON without 8192-byte EAGAIN truncation
    @Test func ipcLarge85SensorStatusJSONRoundTripWithoutTruncation() throws {
        let shortDir = URL(fileURLWithPath: "/tmp/vane-ipc-large-\(Int.random(in: 1000...99999))", isDirectory: true)
        try FileManager.default.createDirectory(at: shortDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shortDir) }
        let sockURL = shortDir.appendingPathComponent("v.sock")

        let sensors = (0..<110).map { idx in
            SensorReading(key: String(format: "Tp%02X", idx), label: "Apple Silicon Sensor Cluster \(idx)", domain: .cpu, celsius: 45.0 + Double(idx) * 0.1)
        }
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let fans = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1100, targetRPM: 1100, mode: .manual, supportsZeroRPM: false)]
        let snap = ThermalSnapshot(
            timestamp: makeDate(hour: 12, minute: 0),
            monotonicUptimeSec: 1234,
            hardware: hw,
            powerSource: .ac,
            lowPowerMode: false,
            smcConnected: true,
            fans: fans,
            sensors: sensors,
            cpuHot: 52, cpuAverage: 48, cpuEfficiencyMax: 44, cpuVirtualHot: 52,
            gpuHot: 46, gpuAverage: 44, gpuVirtualHot: 46,
            pmuMax: 45, ssdMax: 41, batteryTemp: 0, skinTemp: 33, ambientTemp: 24
        )
        let dec = ThermalEngine().evaluate(snapshot: snap, config: TopologyProfiles.defaultConfig(for: hw, fans: fans))
        let status = VaneStatusSnapshot(
            updatedAt: snap.timestamp,
            pid: 4242,
            rssKB: 15360,
            hardware: hw,
            snapshot: snap,
            decision: dec,
            helper: HelperStatus(reachable: true, version: 1, fanCount: 1, manualMask: 1, watchdogSeconds: 30, message: "OK"),
            overrideState: nil
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(status)
        #expect(encoded.count > 12_000)
        let jsonString = String(data: encoded, encoding: .utf8)!

        let server = VaneIPCServer(socketURL: sockURL) { cmd in
            switch cmd {
            case .status: return jsonString
            default: return "OK"
            }
        }
        #expect(server.start())
        defer { server.stop() }

        let fetched = VaneIPCClient.fetchLiveStatus(socketURL: sockURL)
        #expect(fetched != nil)
        #expect(fetched?.pid == 4242)
        #expect(fetched?.snapshot.sensors.count == 110)
    }

    // 37. Round 2 Regression: 0-RPM hysteresis evaluates unclamped curve RPM (67 RPM stays 0, does NOT jump to 1800)
    @Test func zeroRPMLowInterpolatedRPMHoldsZeroUntilStartThreshold() {
        let engine = ThermalEngine()
        let fans = [FanReading(index: 0, label: "Main", minRPM: 0, maxRPM: 6200, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800)]
        let config = TopologyProfiles.defaultConfig(for: .singleFanLaptop, fans: fans)
        let t0 = makeDate(hour: 12, minute: 0)

        // At 53.5C, linear interpolation between (53, 0) and (56, 2020) is ~336 RPM (< startThreshold 990 RPM)
        let lowWarm = evaluateAndCommit(
            engine: engine,
            snapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, topology: .singleFanLaptop, fans: fans, cpuHot: 53.5, gpuHot: 42),
            config: config
        )
        #expect(lowWarm.zeroRPMHolding)
        #expect(lowWarm.perFanTargetRPM[0] == 0)

        // Same check on dual-fan laptop
        let dualEngine = ThermalEngine()
        let dualFans = [
            FanReading(index: 0, label: "Left", minRPM: 0, maxRPM: 6000, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800),
            FanReading(index: 1, label: "Right", minRPM: 0, maxRPM: 6500, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1900)
        ]
        let dualConfig = TopologyProfiles.defaultConfig(for: .dualFanAsymmetricLaptop, fans: dualFans)
        let dualLow = evaluateAndCommit(
            engine: dualEngine,
            snapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, topology: .dualFanAsymmetricLaptop, fans: dualFans, cpuHot: 53.5, gpuHot: 42),
            config: dualConfig
        )
        #expect(dualLow.zeroRPMHolding)
        #expect(dualLow.perFanTargetRPM == [0, 0])
    }

    // 38. Round 2 Regression: Partial CPU dropout under active CPU safety latch holds peak 4900 RPM (no 4900->3808 drop)
    @Test func partialCPUDropoutUnderLatchedSafetyPreservesPeakSafetyRPM() {
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: makeHardware(topology: .compactSingleFanDesktop))
        let t0 = makeDate(hour: 12, minute: 0)

        let hot = evaluateAndCommit(
            engine: engine,
            snapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, cpuHot: 96, gpuHot: 55),
            config: config
        )
        #expect(hot.safetyActive)
        #expect(hot.perFanTargetRPM[0] == 4900)

        // Partial dropout: CPU drops out (hasCPUTelemetry=false, cpuHot=0) while GPU remains valid at 55C
        let partialDrop = evaluateAndCommit(
            engine: engine,
            snapshot: makeSnapshot(at: t0.addingTimeInterval(1), monotonicUptimeSec: 11, hasCPUTelemetry: false, hasGPUTelemetry: true, cpuHot: 0, gpuHot: 55),
            config: config
        )
        #expect(partialDrop.safetyActive)
        #expect(partialDrop.perFanTargetRPM[0] == 4900)
    }

    // 39. Round 2 Regression: Invalid fan feedback immediately releases to AUTO and blocks HEARTBEAT
    @Test func invalidFanFeedbackReleasesToAutoAndBlocksHeartbeat() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-invfan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let goodFan = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1200, targetRPM: 1200, mode: .manual, supportsZeroRPM: false, isValid: true)]
        let badFan = [FanReading(index: 0, label: "Exhaust", minRPM: 0, maxRPM: 0, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: false, isValid: false)]

        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, fans: goodFan, cpuHot: 70))
        let helper = MockHelperController()
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }

        _ = runner.performTick()
        #expect(helper.writtenCommands.count == 1)

        // Fan becomes invalid -> must release AUTO without sending HEARTBEAT for 20+ seconds!
        for sec in 1...20 {
            provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(Double(sec)), monotonicUptimeSec: 10 + Double(sec), fans: badFan, cpuHot: 96))
            _ = runner.performTick()
        }
        #expect(helper.restoreAutoCalls.count >= 1)
        #expect(helper.heartbeatCount == 0)
    }

    // 40. Round 2 Regression: Multi-fan partial SET failure releases failed fan, blocks HEARTBEAT, and sets helper.reachable=false
    @Test func multiFanPartialSetFailureDoesNotRenewWatchdogForFailedFan() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-multifail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let fans = [
            FanReading(index: 0, label: "Left", minRPM: 1800, maxRPM: 6000, actualRPM: 2000, targetRPM: 2000, mode: .manual, supportsZeroRPM: false),
            FanReading(index: 1, label: "Right", minRPM: 1900, maxRPM: 6500, actualRPM: 2100, targetRPM: 2100, mode: .manual, supportsZeroRPM: false)
        ]
        let hw = makeHardware(topology: .dualFanAsymmetricLaptop, fanCount: 2)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, topology: .dualFanAsymmetricLaptop, fans: fans, cpuHot: 75, gpuHot: 70))
        let helper = MockHelperController()
        helper.failingFanIndex = 1 // Fan 0 succeeds, Fan 1 SET fails!

        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }
        let r0 = runner.performTick()
        #expect(!r0.helper.reachable)
        #expect(r0.helper.message.contains("command_failed"))

        // Even 20s later, heartbeat MUST NOT renew watchdog while Fan 1 is unacked/failing!
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(20), monotonicUptimeSec: 30, topology: .dualFanAsymmetricLaptop, fans: fans, cpuHot: 75, gpuHot: 70))
        _ = runner.performTick()
        #expect(helper.heartbeatCount == 0)
    }

    // 41. Round 2 Regression: Config sanitization clamps extreme bounds & repoints dangling schedule rules
    @Test func configSanitizationClampsBoundsAndRepointsDanglingScheduleProfileIDs() {
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        var bad = TopologyProfiles.defaultConfig(for: hw)
        bad.alphaUp = 9.9
        bad.alphaDown = -2.0
        bad.keepaliveSec = 999 // Exceeds 30s helper watchdog!
        bad.deadbandRPM = -50
        bad.safety.hysteresisC = 0.0
        bad.profiles.removeAll { $0.id == "night_silent" }

        let cleaned = TopologyProfiles.sanitizedConfig(bad, fallbackTopology: hw.detectedTopology)
        #expect(cleaned.alphaUp <= 1.0)
        #expect(cleaned.alphaDown >= 0.02)
        #expect(cleaned.keepaliveSec <= 25)
        #expect(cleaned.deadbandRPM >= 0)
        #expect(cleaned.safety.hysteresisC >= 1.0)
        // Dangling "night_silent" schedules repointed to valid defaultProfileID
        #expect(cleaned.schedules.allSatisfy { rule in cleaned.profiles.contains { $0.id == rule.profileID } })
    }

    // 42. Round 2 Regression: IPC rejects invalid minutes / fixed RPM & VaneInstanceLock + socket clobber protection
    @Test func ipcRejectsInvalidMinutesAndSingleInstanceLockPreventsSocketClobber() throws {
        #expect(VaneIPCCommand.parse("OVERRIDE performance NaN") == nil)
        #expect(VaneIPCCommand.parse("OVERRIDE performance inf") == nil)
        #expect(VaneIPCCommand.parse("OVERRIDE performance -5") == nil)
        #expect(VaneIPCCommand.parse("OVERRIDE performance 0") == nil)
        #expect(VaneIPCCommand.parse("OVERRIDE fixed:99999 10") == nil)
        #expect(VaneIPCCommand.parse("OVERRIDE fixed:2500 10") == .setOverride(mode: "fixed:2500", minutes: 10))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(baseDirectory: tmpDir)
        let lock1 = store.acquireInstanceLock()
        #expect(lock1 != nil)
        // Second acquire in same/other handle fails non-blockingly!
        let lock2 = store.acquireInstanceLock()
        #expect(lock2 == nil)
        lock1?.release()

        // Verify live VaneIPCServer refuses to clobber an active socket
        let shortDir = URL(fileURLWithPath: "/tmp/vane-clobber-\(Int.random(in: 1000...99999))", isDirectory: true)
        try FileManager.default.createDirectory(at: shortDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shortDir) }
        let sockURL = shortDir.appendingPathComponent("v.sock")

        let server1 = VaneIPCServer(socketURL: sockURL) { _ in "PONG" }
        #expect(server1.start())
        defer { server1.stop() }

        let server2 = VaneIPCServer(socketURL: sockURL) { _ in "HIJACK" }
        #expect(!server2.start())
        #expect(VaneIPCClient.send(.ping, socketURL: sockURL) == "PONG")
    }

    // 43. Round 2/3 Regression: TVDP - 8.5 offset calibration (50.2 - 8.5 = 41.7C baseline) & TVDP-only hotspot safety trigger
    @Test func tvdpOnlyHotspotSafetyTrigger() {
        let normalSensors = [
            SensorReading(key: "Tp01", label: "P-Core 1", domain: .cpu, celsius: 40.0),
            SensorReading(key: "TVDC", label: "CPU Virtual C", domain: .cpu, celsius: 48.0),
            SensorReading(key: "TVDP", label: "CPU Virtual P", domain: .cpu, celsius: 50.2),
            SensorReading(key: "Tg01", label: "GPU 1", domain: .gpu, celsius: 40.0)
        ]
        let normalFused = SMCHardwareProvider.fuseDomainMetrics(sensors: normalSensors)
        #expect(abs(normalFused.cpuVirtualHot - 41.7) <= 0.01)

        let sensors = [
            SensorReading(key: "Tp01", label: "P-Core 1", domain: .cpu, celsius: 48.0),
            SensorReading(key: "TVDC", label: "CPU Virtual C", domain: .cpu, celsius: 55.0),
            SensorReading(key: "TVDP", label: "CPU Virtual P", domain: .cpu, celsius: 97.5),
            SensorReading(key: "Tg01", label: "GPU 1", domain: .gpu, celsius: 42.0)
        ]
        let fused = SMCHardwareProvider.fuseDomainMetrics(sensors: sensors)
        #expect(fused.hasCPUTelemetry)
        #expect(abs(fused.cpuHot - 89.0) <= 0.01)

        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let fans = [FanReading(index: 0, label: "Exhaust", minRPM: 1000, maxRPM: 4900, actualRPM: 1200, targetRPM: 1200, mode: .manual, supportsZeroRPM: false)]
        let snap = ThermalSnapshot(
            timestamp: makeDate(hour: 12, minute: 0),
            monotonicUptimeSec: 100,
            hardware: hw,
            powerSource: .ac,
            lowPowerMode: false,
            smcConnected: true,
            fans: fans,
            sensors: sensors,
            hasCPUTelemetry: fused.hasCPUTelemetry,
            hasGPUTelemetry: fused.hasGPUTelemetry,
            hasPMUTelemetry: fused.hasPMUTelemetry,
            hasSSDTelemetry: fused.hasSSDTelemetry,
            hasBatteryTelemetry: fused.hasBatteryTelemetry,
            hasSkinTelemetry: fused.hasSkinTelemetry,
            hasAmbientTelemetry: fused.hasAmbientTelemetry,
            cpuHot: fused.cpuHot,
            cpuAverage: fused.cpuAverage,
            cpuEfficiencyMax: fused.cpuEfficiencyMax,
            cpuVirtualHot: fused.cpuVirtualHot,
            gpuHot: fused.gpuHot,
            gpuAverage: fused.gpuAverage,
            gpuVirtualHot: fused.gpuVirtualHot,
            pmuMax: fused.pmuMax,
            ssdMax: fused.ssdMax,
            batteryTemp: fused.batteryTemp,
            skinTemp: fused.skinTemp,
            ambientTemp: fused.ambientTemp
        )
        let engine = ThermalEngine()
        let dec = engine.evaluate(snapshot: snap, config: TopologyProfiles.defaultConfig(for: hw, fans: fans))
        #expect(dec.safetyActive)
        #expect(dec.primaryDriver == "safety")
        #expect(dec.perFanTargetRPM[0] > 3000)
    }

    // 44. Round 3/4 Regression: Failing fan 0 aborts fan 1 SET in the same tick and invalidation releases AUTO without fan 1 renewing watchdog
    @Test func lostSetAckOnFan1ThenInvalidFeedbackReleasesAutoInsteadOfRenewingFan0Watchdog() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-lostack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let fans = [
            FanReading(index: 0, label: "Left", minRPM: 1800, maxRPM: 6000, actualRPM: 2000, targetRPM: 2000, mode: .manual, supportsZeroRPM: false),
            FanReading(index: 1, label: "Right", minRPM: 1900, maxRPM: 6500, actualRPM: 2100, targetRPM: 2100, mode: .manual, supportsZeroRPM: false)
        ]
        let hw = makeHardware(topology: .dualFanAsymmetricLaptop, fanCount: 2)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, topology: .dualFanAsymmetricLaptop, fans: fans, cpuHot: 75, gpuHot: 70))
        let helper = MockHelperController()
        // Fail fan 0 (FIRST fan!) and fail initial AUTO retry -> fan 1 MUST NOT receive SET in the same tick!
        helper.failingFanIndex = 0
        helper.allowRestoreAuto = false

        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }

        _ = runner.performTick()
        // Zero SET commands may succeed on fan 1 in the same tick after fan 0 failed!
        #expect(helper.writtenCommands.isEmpty)

        // While AUTO still fails across subsequent ticks, ZERO SET or HEARTBEAT may occur on fan 1
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(1), monotonicUptimeSec: 11, topology: .dualFanAsymmetricLaptop, fans: fans, cpuHot: 78, gpuHot: 72))
        _ = runner.performTick()
        #expect(helper.writtenCommands.isEmpty)
        #expect(helper.heartbeatCount == 0)

        // Fan 0 now reports invalid telemetry and AUTO recovers -> must restore AUTO cleanly without having starved watchdog!
        helper.allowRestoreAuto = true
        helper.failingFanIndex = nil
        let degradedFans = [
            FanReading(index: 0, label: "Left", minRPM: 0, maxRPM: 0, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: false, isValid: false),
            fans[1]
        ]
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(2), monotonicUptimeSec: 12, topology: .dualFanAsymmetricLaptop, fans: degradedFans, cpuHot: 78, gpuHot: 72))
        _ = runner.performTick()

        #expect(!helper.restoreAutoCalls.isEmpty)
        #expect(helper.heartbeatCount == 0)
    }

    // 45. Round 3 Regression: Off-queue handleWillSleep() serializes cleanly and direct performTick() while sleeping/stopped never writes SET
    @Test func offQueueWillSleepAndDirectPerformTickWhileSleepingOrStoppedNeverWriteSet() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-offqueue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 100, cpuHot: 70))
        let helper = MockHelperController()
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))

        // Direct performTick() before start() (.stopped) must NEVER write SET
        _ = runner.performTick()
        #expect(helper.writtenCommands.isEmpty)

        // Race: block inside sampleSnapshot() while off-queue handleWillSleep() is called
        let tickEntered = DispatchSemaphore(value: 0)
        let allowTickContinue = DispatchSemaphore(value: 0)
        provider.onSample = {
            tickEntered.signal()
            _ = allowTickContinue.wait(timeout: .now() + 2.0)
        }

        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: true)
        #expect(tickEntered.wait(timeout: .now() + 2.0) == .success)

        let sleepDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            runner.handleWillSleep()
            sleepDone.signal()
        }

        Thread.sleep(forTimeInterval: 0.05)
        provider.onSample = nil
        allowTickContinue.signal()
        #expect(sleepDone.wait(timeout: .now() + 2.0) == .success)
        #expect(runner.currentLifecycleState == .sleeping)

        // Even direct performTick() while .sleeping must NEVER write SET
        let writesWhileSleeping = helper.writtenCommands.count
        _ = runner.performTick()
        #expect(helper.writtenCommands.count == writesWhileSleeping)

        // Stop and verify direct performTick() while .stopped must NEVER write SET
        runner.stop(restoreAutomaticOnExit: true)
        #expect(runner.currentLifecycleState == .stopped)
        let writesAfterStop = helper.writtenCommands.count
        _ = runner.performTick()
        #expect(helper.writtenCommands.count == writesAfterStop)
    }

    // 46. Round 4 Regression: INFO mode=-1 keeps pendingRestoreFanIndices cautiously (never treats read failure as Automatic)
    @Test func infoUnknownModeMinus1PreservesPendingRestoreFanIndices() {
        let infoUnknown = HelperClient.parseInfoReply("OK INFO f0=1000:4900:1200:1200:-1:flt_")
        #expect(infoUnknown?.count == 1)
        #expect(infoUnknown?.first?.modeKnown == false)
        #expect(infoUnknown?.first?.mode == .manual)

        var acked: Set<Int> = []
        var owned: Set<Int> = [0]
        var pending: Set<Int> = [0]
        let pingCleanMask = HelperStatus(reachable: true, version: 2, fanCount: 1, manualMask: 0, watchdogSeconds: 30, message: "OK")

        ControlLoopRunner.reconcilePendingOwnership(
            pingStatus: pingCleanMask,
            infoFans: infoUnknown,
            fanCount: 1,
            ackedFans: &acked,
            potentiallyOwned: &owned,
            pendingRestoreFans: &pending
        )
        #expect(pending.contains(0))
        #expect(owned.contains(0))

        // Only clears when BOTH ping manualMask==0 AND INFO reports modeKnown && mode==.automatic
        let infoAuto = HelperClient.parseInfoReply("OK INFO f0=1000:4900:1100:1100:0:flt_")
        #expect(infoAuto?.first?.modeKnown == true)
        #expect(infoAuto?.first?.mode == .automatic)
        ControlLoopRunner.reconcilePendingOwnership(
            pingStatus: pingCleanMask,
            infoFans: infoAuto,
            fanCount: 1,
            ackedFans: &acked,
            potentiallyOwned: &owned,
            pendingRestoreFans: &pending
        )
        #expect(pending.isEmpty)
        #expect(owned.isEmpty)
    }

    // 47. Round 4 Regression: Failed AUTO ALL retries cleanly then recovers into 96C safety SET without jamming
    @Test func failedAutoAllRetriesThenRecoversInto96CSafetyControl() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-autoall-rec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, cpuHot: 60))
        let helper = MockHelperController()
        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }

        // Tick 0: initial manual SET succeeds
        _ = runner.performTick()
        #expect(helper.writtenCommands.count == 1)

        // Switch to appleAutomatic while AUTO fails -> sets pendingRestoreAll
        helper.allowRestoreAuto = false
        var cfg = runner.currentConfig()
        cfg.controlMode = .appleAutomatic
        runner.updateConfig(cfg, save: false)
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(1), monotonicUptimeSec: 11, cpuHot: 60))
        let failedAutoTick = runner.performTick()
        #expect(!failedAutoTick.helper.reachable)

        // Return to smartSchedule at 96C while helper recovers -> MUST confirm AUTO ALL then immediately issue 4900 RPM safety SET!
        helper.allowRestoreAuto = true
        cfg.controlMode = .smartSchedule
        runner.updateConfig(cfg, save: false)
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(2), monotonicUptimeSec: 12, cpuHot: 96))
        let recoveredTick = runner.performTick()
        #expect(recoveredTick.helper.reachable)
        #expect(recoveredTick.decision.safetyActive)
        #expect(helper.writtenCommands.last?.rpm == 4900)
    }

    // 48. Round 4 Final Regression: 3-fan partial SET failure escalates to AUTO ALL & setWriteSuspended blocks writes cleanly
    @Test func threeFanPartialSetFailureEscalatesToAutoAllAndWriteSuspendedBlocksWrites() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vane-3fan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let t0 = makeDate(hour: 12, minute: 0)
        let fans = [
            FanReading(index: 0, label: "Intake L", minRPM: 1100, maxRPM: 3500, actualRPM: 1118, targetRPM: 1118, mode: .manual, supportsZeroRPM: false),
            FanReading(index: 1, label: "Intake R", minRPM: 1100, maxRPM: 3500, actualRPM: 1118, targetRPM: 1118, mode: .manual, supportsZeroRPM: false),
            FanReading(index: 2, label: "Exhaust", minRPM: 1100, maxRPM: 3500, actualRPM: 1118, targetRPM: 1118, mode: .manual, supportsZeroRPM: false)
        ]
        let hw = makeHardware(topology: .multiFanWorkstation, fanCount: 3)
        let provider = MockHardwareProvider(identity: hw, initialSnapshot: makeSnapshot(at: t0, monotonicUptimeSec: 10, topology: .multiFanWorkstation, fans: fans, cpuHot: 96, gpuHot: 75))
        let helper = MockHelperController()
        helper.failingFanIndex = 1 // Fan 0 SET 3500 OK -> Fan 1 SET fails -> must escalate to AUTO ALL (nil) so Fan 0 & Fan 2 are NOT left stuck!

        let runner = ControlLoopRunner(hardware: provider, helper: helper, configStore: ConfigStore(baseDirectory: tmpDir))
        runner.start(startIPCServer: false, intervalSeconds: 60.0, observeSleepWake: false, immediateFirstTick: false)
        defer { runner.stop(restoreAutomaticOnExit: false) }

        let tick = runner.performTick()
        #expect(!tick.helper.reachable)
        // Fan 0 succeeded, Fan 1 failed, Fan 2 was NOT written, and AUTO ALL (nil) was immediately called!
        #expect(helper.writtenCommands.map(\.fanIndex) == [0])
        #expect(helper.restoreAutoCalls.contains(where: { $0 == nil }))
        #expect(helper.events.last == "AUTO:true")

        // Verify setWriteSuspended(true) blocks all subsequent SETs & heartbeats during privileged uninstall
        helper.failingFanIndex = nil
        let writesBeforeSuspend = helper.writtenCommands.count
        runner.setWriteSuspended(true)
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(1), monotonicUptimeSec: 11, topology: .multiFanWorkstation, fans: fans, cpuHot: 96, gpuHot: 75))
        _ = runner.performTick()
        #expect(helper.writtenCommands.count == writesBeforeSuspend)

        // Resuming writes allows full 3-fan control again (triggers async tick + immediate tick)
        runner.setWriteSuspended(false)
        provider.updateSnapshot(makeSnapshot(at: t0.addingTimeInterval(2), monotonicUptimeSec: 12, topology: .multiFanWorkstation, fans: fans, cpuHot: 96, gpuHot: 75))
        _ = runner.performTick()
        #expect(helper.writtenCommands.count >= writesBeforeSuspend + 3)
        #expect(Set(helper.writtenCommands.dropFirst(writesBeforeSuspend).map(\.fanIndex)) == Set([0, 1, 2]))
    }

    // 49. PMIC Bare-Die Tj calibration: 82.3C TPD0 under normal load does NOT false-trigger safety override, while 106C extreme Tj DOES
    @Test func pmicDieJunctionCalibrationPreventsFalseSafetyLatchAndProtectsExtremeLoad() {
        let sensors: [SensorReading] = [
            SensorReading(key: "Tp0g", label: "P-Core", domain: .cpu, celsius: 77.6),
            SensorReading(key: "Tg1a", label: "GPU Core", domain: .gpu, celsius: 56.5),
            SensorReading(key: "TMVR", label: "VRM Board", domain: .pmu, celsius: 51.2),
            SensorReading(key: "TPMP", label: "PMU Module", domain: .pmu, celsius: 61.5),
            SensorReading(key: "TPD0", label: "PMIC Die 0", domain: .pmu, celsius: 82.34),
            SensorReading(key: "TPD1", label: "PMIC Die 1", domain: .pmu, celsius: 71.0),
            SensorReading(key: "TPD2", label: "PMIC Die 2", domain: .pmu, celsius: 70.4),
            SensorReading(key: "TPD7", label: "PMIC Die 7", domain: .pmu, celsius: 77.3),
            SensorReading(key: "TPDX", label: "PMIC Max Die", domain: .pmu, celsius: 82.34)
        ]
        let fused = SMCHardwareProvider.fuseDomainMetrics(sensors: sensors)
        #expect(fused.hasPMUTelemetry)
        #expect(abs((fused.pmuDieMax ?? 0) - 82.34) < 0.01)
        #expect(fused.pmuMax >= 64.0 && fused.pmuMax <= 68.5)

        let hw = makeHardware(topology: .compactSingleFanDesktop)
        let fans = [FanReading(index: 0, label: "System Fan", minRPM: 1000, maxRPM: 4900, actualRPM: 1500, targetRPM: 1500, mode: .manual, supportsZeroRPM: false)]
        let normalSnap = ThermalSnapshot(
            timestamp: makeDate(hour: 22, minute: 30),
            monotonicUptimeSec: 100,
            hardware: hw,
            powerSource: .ac,
            lowPowerMode: false,
            smcConnected: true,
            fans: fans,
            sensors: sensors,
            hasCPUTelemetry: fused.hasCPUTelemetry,
            hasGPUTelemetry: fused.hasGPUTelemetry,
            hasPMUTelemetry: fused.hasPMUTelemetry,
            hasSSDTelemetry: false,
            hasBatteryTelemetry: false,
            hasSkinTelemetry: false,
            hasAmbientTelemetry: false,
            cpuHot: fused.cpuHot,
            cpuAverage: fused.cpuAverage,
            cpuEfficiencyMax: fused.cpuEfficiencyMax,
            cpuVirtualHot: fused.cpuVirtualHot,
            gpuHot: fused.gpuHot,
            gpuAverage: fused.gpuAverage,
            gpuVirtualHot: fused.gpuVirtualHot,
            pmuMax: fused.pmuMax,
            ssdMax: 0,
            batteryTemp: 0,
            skinTemp: 35,
            ambientTemp: 22,
            pmuDieMax: fused.pmuDieMax
        )
        let engine = ThermalEngine()
        let config = TopologyProfiles.defaultConfig(for: hw, fans: fans)
        let dec = engine.evaluate(snapshot: normalSnap, config: config)
        #expect(!dec.safetyActive)
        #expect(dec.primaryDriver == "cpu")
        #expect(dec.perFanTargetRPM[0] < 2800)

        // Extreme PMIC junction fault (TPD0 = 106C -> equiv 91C >= pmuStartC 90C) must trigger safety!
        let extremeSensors = sensors.filter { $0.key != "TPD0" && $0.key != "TPDX" } + [
            SensorReading(key: "TPD0", label: "PMIC Die 0", domain: .pmu, celsius: 106.0),
            SensorReading(key: "TPDX", label: "PMIC Max Die", domain: .pmu, celsius: 106.0)
        ]
        let extremeFused = SMCHardwareProvider.fuseDomainMetrics(sensors: extremeSensors)
        #expect(extremeFused.pmuMax >= 90.0)
        let extremeSnap = makeSnapshot(at: makeDate(hour: 22, minute: 31), topology: .compactSingleFanDesktop, fans: fans, cpuHot: 60, gpuHot: 52, pmuMax: extremeFused.pmuMax)
        let extremeDec = engine.evaluate(snapshot: extremeSnap, config: config)
        #expect(extremeDec.safetyActive)
        #expect(extremeDec.primaryDriver == "safety")
    }

    // 50. HID tcal static calibration channels are excluded and v1 config migrates PMU defaults to v2
    @Test func hidTcalFilteredAndSchemaV1ConfigMigratesPmuToV2() {
        let hidSensors: [SensorReading] = [
            SensorReading(key: "HID01", label: "PMU tcal", domain: .pmu, celsius: 51.82, source: "hid"),
            SensorReading(key: "HID02", label: "PMU2 tcal", domain: .pmu, celsius: 51.82, source: "hid"),
            SensorReading(key: "HID03", label: "PMU tdev3", domain: .pmu, celsius: 47.82, source: "hid"),
            SensorReading(key: "HID04", label: "PMU tdie0", domain: .pmu, celsius: 76.21, source: "hid"),
            SensorReading(key: "Tp01", label: "P-Core", domain: .cpu, celsius: 45.0, source: "smc")
        ]
        let fused = SMCHardwareProvider.fuseDomainMetrics(sensors: hidSensors)
        #expect(abs((fused.pmuDieMax ?? 0) - 76.21) < 0.01)
        #expect(fused.pmuMax >= 61.0 && fused.pmuMax <= 67.0)

        let hw = makeHardware(topology: .compactSingleFanDesktop)
        var v1 = TopologyProfiles.defaultConfig(for: hw)
        v1.schemaVersion = 1
        v1.safety.pmuStartC = 78
        if !v1.profiles.isEmpty {
            v1.profiles[0].pmuCurve = ThermalCurve(points: [
                CurvePoint(tempC: 42, rpm: 1000),
                CurvePoint(tempC: 76, rpm: 3800),
                CurvePoint(tempC: 82, rpm: 4900)
            ])
            v1.profiles[0].cpuCurve = ThermalCurve(points: [
                CurvePoint(tempC: 45, rpm: 1111),
                CurvePoint(tempC: 90, rpm: 4888)
            ])
            var custom = v1.profiles[0]
            custom.id = "user_custom"
            custom.pmuCurve = ThermalCurve(points: [
                CurvePoint(tempC: 45, rpm: 1200),
                CurvePoint(tempC: 80, rpm: 4500)
            ])
            v1.profiles.append(custom)
        }

        let migrated = TopologyProfiles.sanitizedConfig(v1, fallbackTopology: .compactSingleFanDesktop)
        #expect(migrated.schemaVersion == VaneConfig.currentSchemaVersion)
        #expect(migrated.safety.pmuStartC == 90)
        #expect((migrated.profiles.first?.pmuCurve.points.last?.tempC ?? 0) >= 90)
        // User-edited cpuCurve & custom profile must stay intact!
        #expect(migrated.profiles.first?.cpuCurve.points.first?.rpm == 1111)
        #expect(migrated.profiles.last?.id == "user_custom")
        #expect(migrated.profiles.last?.pmuCurve.points.last?.tempC == 80)
    }

    // 51. Portable Strategy Share Codec round-trips vane1: codes, extracts from text, adapts across fan bounds, and rejects invalid inputs
    @Test func portableStrategyShareCodecRoundTripAndHardwareAdaptation() throws {
        let miniHW = makeHardware(topology: .compactSingleFanDesktop, fanCount: 1)
        let miniFans = [FanReading(index: 0, label: "System Fan", minRPM: 1000, maxRPM: 4900, actualRPM: 1200, targetRPM: 1200, mode: .manual, supportsZeroRPM: false)]
        let miniConfig = TopologyProfiles.defaultConfig(for: miniHW, fans: miniFans)

        // Single profile share code round-trip + chat wrapper extraction
        let fullBundle = StrategyShareCodec.makeFullStrategyBundle(config: miniConfig, hardware: miniHW, fans: miniFans)
        let code = try StrategyShareCodec.encodeShareCode(fullBundle)
        #expect(code.hasPrefix("vane1:"))
        #expect(code.count < 2500)

        let wrappedText = "试试我的 Mac mini 安静温控策略：\n`\(code)`\n直接复制整段导入就行！"
        let decoded = try StrategyShareCodec.decode(wrappedText)
        #expect(decoded.kind == .fullStrategy)
        #expect(decoded.profiles.count == miniConfig.profiles.count)
        #expect(decoded.schedules?.count == miniConfig.schedules.count)

        // Adapt Mac mini (1000..4900 RPM) -> MacBook Pro Zero-RPM (0 / 1800..6200 RPM)
        let mbpHW = makeHardware(topology: .singleFanLaptop, fanCount: 1, isLaptop: true)
        let mbpFans = [FanReading(index: 0, label: "Fan", minRPM: 0, maxRPM: 6200, actualRPM: 0, targetRPM: 0, mode: .manual, supportsZeroRPM: true, minRunningRPM: 1800)]
        var mbpLocal = TopologyProfiles.defaultConfig(for: mbpHW, fans: mbpFans)
        mbpLocal.languageCode = "en"
        mbpLocal.launchAtLogin = true
        mbpLocal.menuBarStyle = .iconOnly

        let appliedFull = try StrategyShareCodec.apply(decoded, to: mbpLocal, targetHardware: mbpHW, targetFans: mbpFans, adaptToHardware: true)
        #expect(appliedFull.adaptedBounds)
        #expect(appliedFull.config.languageCode == "en")
        #expect(appliedFull.config.launchAtLogin == true)
        #expect(appliedFull.config.menuBarStyle == .iconOnly)
        let adaptedDay = appliedFull.config.profiles.first(where: { $0.id == "day_balanced" })!
        #expect(abs(adaptedDay.maxRPM - 6200) <= 5)
        #expect(abs((adaptedDay.cpuCurve.points.last?.rpm ?? 0) - 6200) <= 5)
        #expect((adaptedDay.cpuCurve.points.first?.rpm ?? 0) >= 1800)

        // Single profile collision handling (add as new vs overwrite) + JSON roundtrip
        let singleBundle = StrategyShareCodec.makeSingleProfileBundle(profile: miniConfig.profiles[0], hardware: miniHW, fans: miniFans, topology: .compactSingleFanDesktop)
        let singleJSON = try StrategyShareCodec.encodeJSON(singleBundle)
        let decodedJSON = try StrategyShareCodec.decode(data: singleJSON)
        let addedCopy = try StrategyShareCodec.apply(decodedJSON, to: miniConfig, targetHardware: miniHW, targetFans: miniFans, overwriteExistingProfile: false)
        #expect(addedCopy.config.profiles.count == miniConfig.profiles.count + 1)
        #expect(addedCopy.importedProfileIDs[0] == "day_balanced_shared")

        // Corrupt codes must fail cleanly
        #expect(throws: VaneShareError.self) {
            _ = try StrategyShareCodec.decode("vane1:!!!not-valid-zlib!!!")
        }
    }
}
