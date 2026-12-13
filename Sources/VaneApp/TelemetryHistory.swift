import Foundation
import VaneCore

struct TelemetrySamplePoint: Sendable {
    let timestamp: Date
    let cpuHot: Double
    let gpuHot: Double
    let effectiveTemp: Double
    let actualRPM: Double
    let targetRPM: Double
}

/// Fixed-capacity ring buffer keeping at most 60 recent telemetry points (~3.5 KB total).
final class TelemetryHistory {
    private let capacity: Int
    private var buffer: [TelemetrySamplePoint] = []

    init(capacity: Int = 60) {
        self.capacity = max(1, capacity)
        self.buffer.reserveCapacity(self.capacity)
    }

    func append(snapshot: ThermalSnapshot, decision: ControlDecision) {
        let actual = snapshot.fans.first?.actualRPM ?? 0
        let target = decision.perFanTargetRPM.first ?? snapshot.fans.first?.targetRPM ?? 0
        let eff = max(decision.effectiveCPUC, decision.effectiveGPUC)
        let point = TelemetrySamplePoint(
            timestamp: snapshot.timestamp,
            cpuHot: snapshot.cpuHot,
            gpuHot: snapshot.gpuHot,
            effectiveTemp: eff,
            actualRPM: actual,
            targetRPM: target
        )
        if buffer.count >= capacity {
            buffer.removeFirst(buffer.count - capacity + 1)
        }
        buffer.append(point)
    }

    func appendPoint(_ point: TelemetrySamplePoint) {
        if buffer.count >= capacity {
            buffer.removeFirst(buffer.count - capacity + 1)
        }
        buffer.append(point)
    }

    var points: [TelemetrySamplePoint] {
        buffer
    }

    func clear() {
        buffer.removeAll(keepingCapacity: false)
    }
}

/// Representative M6 Mac mini sample state used exclusively for offscreen screenshot generation.
enum PreviewFixtureFactory {
    static func defaultProfiles() -> [FanProfile] {
        [
            FanProfile(
                id: "day_balanced",
                displayNameZH: "日间均衡",
                displayNameEN: "Day Balanced",
                descriptionZH: "热点响应优先，兼顾低噪与持续输出",
                descriptionEN: "Hotspot-responsive acoustic balance for daytime workloads",
                minRPM: 1000,
                maxRPM: 4900,
                rampUpPerSec: 320,
                rampDownPerSec: 120,
                comboThresholdC: 58,
                comboWeight: 0.25,
                comboMaxBoostC: 8,
                derivativeGain: 1.6,
                derivativeMaxBoostC: 10,
                cpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 42, rpm: 1000),
                    CurvePoint(tempC: 58, rpm: 1450),
                    CurvePoint(tempC: 72, rpm: 2350),
                    CurvePoint(tempC: 84, rpm: 3700),
                    CurvePoint(tempC: 94, rpm: 4900)
                ]),
                gpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 42, rpm: 1000),
                    CurvePoint(tempC: 60, rpm: 1550),
                    CurvePoint(tempC: 75, rpm: 2700),
                    CurvePoint(tempC: 88, rpm: 4900)
                ]),
                pmuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 45, rpm: 1000),
                    CurvePoint(tempC: 65, rpm: 1800),
                    CurvePoint(tempC: 80, rpm: 3800)
                ]),
                ssdCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 40, rpm: 1000),
                    CurvePoint(tempC: 56, rpm: 1700),
                    CurvePoint(tempC: 68, rpm: 3400)
                ])
            ),
            FanProfile(
                id: "evening_quiet",
                displayNameZH: "晚间低噪",
                displayNameEN: "Evening Quiet",
                descriptionZH: "温和升速曲线，控制风扇上限在 2,800 RPM",
                descriptionEN: "Gentle acoustic ceiling capped near 2,800 RPM",
                minRPM: 1000,
                maxRPM: 2800,
                rampUpPerSec: 220,
                rampDownPerSec: 90,
                comboThresholdC: 62,
                comboWeight: 0.20,
                comboMaxBoostC: 6,
                derivativeGain: 1.2,
                derivativeMaxBoostC: 7,
                cpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 46, rpm: 1000),
                    CurvePoint(tempC: 64, rpm: 1350),
                    CurvePoint(tempC: 78, rpm: 2100),
                    CurvePoint(tempC: 90, rpm: 2800)
                ]),
                gpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 46, rpm: 1000),
                    CurvePoint(tempC: 66, rpm: 1500),
                    CurvePoint(tempC: 82, rpm: 2800)
                ]),
                pmuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 48, rpm: 1000),
                    CurvePoint(tempC: 72, rpm: 2200)
                ]),
                ssdCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 44, rpm: 1000),
                    CurvePoint(tempC: 62, rpm: 2200)
                ])
            ),
            FanProfile(
                id: "night_silent",
                displayNameZH: "夜间静音",
                displayNameEN: "Night Silent",
                descriptionZH: "极低转速巡航，守护夜间睡眠环境",
                descriptionEN: "Whisper-quiet 1,000–2,100 RPM nocturnal profile",
                minRPM: 1000,
                maxRPM: 2100,
                rampUpPerSec: 140,
                rampDownPerSec: 70,
                comboThresholdC: 66,
                comboWeight: 0.15,
                comboMaxBoostC: 4,
                derivativeGain: 0.9,
                derivativeMaxBoostC: 5,
                cpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 50, rpm: 1000),
                    CurvePoint(tempC: 72, rpm: 1400),
                    CurvePoint(tempC: 86, rpm: 2100)
                ]),
                gpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 50, rpm: 1000),
                    CurvePoint(tempC: 74, rpm: 1500),
                    CurvePoint(tempC: 86, rpm: 2100)
                ]),
                pmuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 52, rpm: 1000),
                    CurvePoint(tempC: 76, rpm: 2100)
                ]),
                ssdCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 46, rpm: 1000),
                    CurvePoint(tempC: 66, rpm: 1900)
                ])
            ),
            FanProfile(
                id: "performance",
                displayNameZH: "满血散热",
                displayNameEN: "Performance",
                descriptionZH: "积极主动压制热点，适合编译与渲染任务",
                descriptionEN: "Aggressive active cooling for sustained compile & GPU loads",
                minRPM: 1500,
                maxRPM: 4900,
                rampUpPerSec: 480,
                rampDownPerSec: 160,
                comboThresholdC: 52,
                comboWeight: 0.35,
                comboMaxBoostC: 10,
                derivativeGain: 2.0,
                derivativeMaxBoostC: 12,
                cpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 38, rpm: 1500),
                    CurvePoint(tempC: 54, rpm: 2250),
                    CurvePoint(tempC: 68, rpm: 3400),
                    CurvePoint(tempC: 80, rpm: 4900)
                ]),
                gpuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 38, rpm: 1500),
                    CurvePoint(tempC: 56, rpm: 2500),
                    CurvePoint(tempC: 74, rpm: 4900)
                ]),
                pmuCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 42, rpm: 1500),
                    CurvePoint(tempC: 66, rpm: 3800)
                ]),
                ssdCurve: ThermalCurve(points: [
                    CurvePoint(tempC: 38, rpm: 1500),
                    CurvePoint(tempC: 58, rpm: 3600)
                ])
            )
        ]
    }

    static func defaultSchedules() -> [ScheduleRule] {
        [
            ScheduleRule(id: "wk-day", startMinute: 8 * 60, endMinute: 21 * 60 + 30, days: .weekday, profileID: "day_balanced"),
            ScheduleRule(id: "wk-eve", startMinute: 21 * 60 + 30, endMinute: 23 * 60 + 30, days: .weekday, profileID: "evening_quiet"),
            ScheduleRule(id: "wk-night", startMinute: 23 * 60 + 30, endMinute: 8 * 60, days: .weekday, profileID: "night_silent"),
            ScheduleRule(id: "we-day", startMinute: 9 * 60, endMinute: 22 * 60, days: .weekend, profileID: "evening_quiet"),
            ScheduleRule(id: "we-night", startMinute: 22 * 60, endMinute: 9 * 60, days: .weekend, profileID: "night_silent")
        ]
    }

    static func makeConfig(languageCode: String = "zh-Hans") -> VaneConfig {
        VaneConfig(
            schemaVersion: 1,
            enabled: true,
            controlMode: .smartSchedule,
            fixedProfileID: "day_balanced",
            topologyOverride: nil,
            languageCode: languageCode,
            menuBarStyle: .tempAndRPM,
            launchAtLogin: true,
            alphaUp: 0.45,
            alphaDown: 0.12,
            deadbandRPM: 25,
            keepaliveSec: 15,
            batteryQuietOffsetRPM: 250,
            safety: SafetyConfig(),
            defaultProfileID: "day_balanced",
            profiles: defaultProfiles(),
            schedules: defaultSchedules()
        )
    }

    static func previewDate() -> Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 16 // Wednesday
        comps.hour = 10
        comps.minute = 30
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date()
    }

    static func makeSnapshot() -> ThermalSnapshot {
        let ts = previewDate()
        let hw = HardwareIdentity(
            modelIdentifier: "Mac18,5",
            machineName: "Mac mini (M6, 2026)",
            chipName: "Apple M6",
            architecture: .appleSilicon,
            isLaptop: false,
            coreCount: 12,
            fanCount: 1,
            detectedTopology: .compactSingleFanDesktop
        )
        let fan = FanReading(
            index: 0,
            label: "System Fan",
            minRPM: 1000,
            maxRPM: 4900,
            actualRPM: 2140,
            targetRPM: 2180,
            mode: .manual,
            supportsZeroRPM: false
        )
        return ThermalSnapshot(
            timestamp: ts,
            hardware: hw,
            powerSource: .ac,
            lowPowerMode: false,
            smcConnected: true,
            fans: [fan],
            sensors: [
                SensorReading(key: "TVDC", label: "CPU Virtual Die", domain: .cpu, celsius: 64.2),
                SensorReading(key: "TVDG", label: "GPU Virtual Die", domain: .gpu, celsius: 57.8),
                SensorReading(key: "TPDX", label: "PMU Die Max", domain: .pmu, celsius: 53.4),
                SensorReading(key: "TH0x", label: "NAND Flash", domain: .ssd, celsius: 43.1),
                SensorReading(key: "TVS0", label: "Chassis Skin", domain: .palmRest, celsius: 34.6),
                SensorReading(key: "TA0P", label: "Intake Air", domain: .ambient, celsius: 24.5)
            ],
            cpuHot: 64.2,
            cpuAverage: 55.6,
            cpuEfficiencyMax: 49.8,
            cpuVirtualHot: 64.2,
            gpuHot: 57.8,
            gpuAverage: 52.1,
            gpuVirtualHot: 57.8,
            pmuMax: 53.4,
            ssdMax: 43.1,
            batteryTemp: 0,
            skinTemp: 34.6,
            ambientTemp: 24.5
        )
    }

    static func makeDecision() -> ControlDecision {
        ControlDecision(
            timestamp: previewDate(),
            topology: .compactSingleFanDesktop,
            activeProfileID: "day_balanced",
            activeProfileNameZH: "日间均衡",
            activeProfileNameEN: "Day Balanced",
            reason: "schedule",
            primaryDriver: "cpu",
            safetyActive: false,
            zeroRPMHolding: false,
            overrideExpiresAt: nil,
            rawCPUHotC: 64.2,
            rawGPUHotC: 57.8,
            comboBoostC: 2.1,
            derivativeBoostC: 1.8,
            soakBoostC: 1.2,
            ambientDeltaC: 0.7,
            effectiveCPUC: 70.0,
            effectiveGPUC: 61.5,
            perFanTargetRPM: [2180],
            perFanShouldWrite: [true],
            coolingHeadroomC: 24.0
        )
    }

    static func makeHistory() -> TelemetryHistory {
        let history = TelemetryHistory(capacity: 60)
        let now = previewDate()
        for i in 0..<60 {
            let t = Double(i) / 59.0
            let cpu: Double
            let gpu: Double
            let eff: Double
            let actual: Double
            let target: Double
            if i == 59 {
                cpu = 64.2
                gpu = 57.8
                eff = 70.0
                actual = 2140.0
                target = 2180.0
            } else {
                let ramp = min(1.0, max(0.0, Double(i - 28) / 31.0))
                let smooth = ramp * ramp * (3.0 - 2.0 * ramp)
                let ripple = sin(t * .pi * 2.5) * (1.0 - t) * 2.2
                cpu = 47.5 + smooth * (64.2 - 47.5) + ripple
                gpu = 44.0 + smooth * (57.8 - 44.0) + ripple * 0.6
                eff = cpu + 1.8 + smooth * 4.0
                target = min(4900, max(1000, 1020 + smooth * (2180 - 1020)))
                actual = min(4900, max(1000, 1010 + smooth * (2140 - 1010)))
            }
            history.appendPoint(TelemetrySamplePoint(
                timestamp: now.addingTimeInterval(Double(i - 59)),
                cpuHot: cpu,
                gpuHot: gpu,
                effectiveTemp: eff,
                actualRPM: actual,
                targetRPM: target
            ))
        }
        return history
    }
}
