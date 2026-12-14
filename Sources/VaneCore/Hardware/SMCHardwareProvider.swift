import CSMCKit
import Foundation

public struct ProcessFootprint: Codable, Equatable, Sendable {
    public var rssKB: UInt64
    public var physFootprintKB: UInt64

    public var rssMB: Double { Double(rssKB) / 1024.0 }
    public var physFootprintMB: Double { Double(physFootprintKB) / 1024.0 }

    public init(rssKB: UInt64, physFootprintKB: UInt64) {
        self.rssKB = rssKB
        self.physFootprintKB = physFootprintKB
    }
}

public struct FusedThermalDomains: Equatable, Sendable {
    public var hasCPUTelemetry: Bool
    public var hasGPUTelemetry: Bool
    public var hasPMUTelemetry: Bool
    public var hasSSDTelemetry: Bool
    public var hasBatteryTelemetry: Bool
    public var hasSkinTelemetry: Bool
    public var hasAmbientTelemetry: Bool

    public var cpuHot: Double
    public var cpuAverage: Double
    public var cpuEfficiencyMax: Double
    public var cpuVirtualHot: Double
    public var gpuHot: Double
    public var gpuAverage: Double
    public var gpuVirtualHot: Double
    public var pmuMax: Double
    public var pmuDieMax: Double?
    public var ssdMax: Double
    public var batteryTemp: Double
    public var skinTemp: Double
    public var ambientTemp: Double
}

public final class SMCHardwareProvider: HardwareProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var sampleBuffer = csmc_sample_t()
    private let cachedIdentity: HardwareIdentity

    public init() {
        let ctx = csmc_open()
        self.context = ctx

        var rawInfo = csmc_hardware_info_t()
        if let ctx, csmc_get_hardware_info(ctx, &rawInfo) {
            let model = Self.cString(from: &rawInfo.model_identifier, maxLen: 64)
            let machine = Self.cString(from: &rawInfo.machine_name, maxLen: 32)
            let chip = Self.cString(from: &rawInfo.chip_name, maxLen: 128)

            let arch: MacArchitecture
            switch rawInfo.architecture {
            case CSMC_ARCH_APPLE_SILICON: arch = .appleSilicon
            case CSMC_ARCH_INTEL: arch = .intel
            default: arch = .unknown
            }

            let fanCount = max(0, Int(rawInfo.fan_count))
            let isLaptop = rawInfo.is_laptop
            let topology = Self.classifyTopology(
                modelIdentifier: model,
                isLaptop: isLaptop,
                fanCount: fanCount
            )

            self.cachedIdentity = HardwareIdentity(
                modelIdentifier: model.isEmpty ? "UnknownMac" : model,
                machineName: machine.isEmpty ? "arm64" : machine,
                chipName: chip.isEmpty ? Self.fallbackChipName(arch: arch) : chip,
                architecture: arch,
                isLaptop: isLaptop,
                coreCount: max(1, Int(rawInfo.core_count)),
                fanCount: fanCount,
                detectedTopology: topology
            )
        } else {
            self.cachedIdentity = HardwareIdentity(
                modelIdentifier: "UnknownMac",
                machineName: "arm64",
                chipName: "Apple Silicon",
                architecture: .unknown,
                isLaptop: false,
                coreCount: max(1, ProcessInfo.processInfo.processorCount),
                fanCount: 0,
                detectedTopology: .fanlessPassive
            )
        }
    }

    deinit {
        lock.lock()
        if let ctx = context {
            csmc_close(ctx)
            context = nil
        }
        lock.unlock()
    }

    public func hardwareIdentity() -> HardwareIdentity {
        cachedIdentity
    }

    public static func classifyTopology(
        modelIdentifier: String,
        isLaptop: Bool,
        fanCount: Int
    ) -> MacTopology {
        if fanCount <= 0 {
            return .fanlessPassive
        }
        if isLaptop {
            return fanCount >= 2 ? .dualFanAsymmetricLaptop : .singleFanLaptop
        }
        if fanCount >= 2 {
            return .multiFanWorkstation
        }
        if modelIdentifier.hasPrefix("MacPro") || modelIdentifier.hasPrefix("MacStudio") {
            return .multiFanWorkstation
        }
        return .compactSingleFanDesktop
    }

    public static func currentProcessFootprint() -> ProcessFootprint {
        var rss: UInt64 = 0
        var phys: UInt64 = 0
        _ = csmc_read_process_footprint(&rss, &phys)
        return ProcessFootprint(rssKB: rss, physFootprintKB: phys)
    }

    public func sampleSnapshot() -> ThermalSnapshot {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let osLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        lock.lock()
        let ok = csmc_sample(context, &sampleBuffer)
        let rawSample = sampleBuffer
        lock.unlock()

        if !ok && rawSample.sensor_count == 0 && rawSample.fan_count == 0 {
            return ThermalSnapshot(
                timestamp: now,
                monotonicUptimeSec: uptime,
                hardware: cachedIdentity,
                powerSource: cachedIdentity.isLaptop ? .unknown : .ac,
                lowPowerMode: osLowPower,
                smcConnected: false,
                fans: [],
                sensors: [],
                hasCPUTelemetry: false,
                hasGPUTelemetry: false,
                hasPMUTelemetry: false,
                hasSSDTelemetry: false,
                hasBatteryTelemetry: false,
                hasSkinTelemetry: false,
                hasAmbientTelemetry: false,
                cpuHot: 0,
                cpuAverage: 0,
                cpuEfficiencyMax: 0,
                cpuVirtualHot: 0,
                gpuHot: 0,
                gpuAverage: 0,
                gpuVirtualHot: 0,
                pmuMax: 0,
                ssdMax: 0,
                batteryTemp: 0,
                skinTemp: 0,
                ambientTemp: 22.0
            )
        }

        let powerSource: PowerSourceKind
        switch rawSample.power.source {
        case CSMC_POWER_AC: powerSource = .ac
        case CSMC_POWER_BATTERY: powerSource = .battery
        default: powerSource = cachedIdentity.isLaptop ? .unknown : .ac
        }
        let lowPowerMode = rawSample.power.low_power_mode || osLowPower

        var copySample = rawSample
        let fanCount = max(0, min(Int(rawSample.fan_count), Int(CSMC_MAX_FANS)))
        var fans: [FanReading] = []
        fans.reserveCapacity(fanCount)

        for i in 0..<fanCount {
            let fanOpt: csmc_fan_sample_t? = withUnsafePointer(to: &copySample) { samplePtr in
                csmc_sample_get_fan(samplePtr, Int32(i))?.pointee
            }
            guard let f = fanOpt else { continue }
            let label = Self.fanLabel(index: Int(f.index), total: fanCount)
            let metadataValid = f.has_min_max && f.valid
            let supportsZero = f.has_min_max && (f.min_rpm <= 10.0)
            let minRunning = supportsZero ? min(f.max_rpm, 1200.0) : f.min_rpm
            fans.append(
                FanReading(
                    index: Int(f.index),
                    label: label,
                    minRPM: f.min_rpm,
                    maxRPM: f.max_rpm,
                    actualRPM: f.actual_rpm,
                    targetRPM: f.target_rpm,
                    mode: f.mode == 1 ? .manual : .automatic,
                    supportsZeroRPM: supportsZero,
                    minRunningRPM: minRunning,
                    isValid: metadataValid
                )
            )
        }

        let sensorCount = max(0, min(Int(rawSample.sensor_count), Int(CSMC_MAX_SENSORS)))
        var sensors: [SensorReading] = []
        sensors.reserveCapacity(sensorCount)

        for i in 0..<sensorCount {
            let sensorOpt: csmc_sensor_sample_t? = withUnsafePointer(to: &copySample) { samplePtr in
                csmc_sample_get_sensor(samplePtr, Int32(i))?.pointee
            }
            guard var s = sensorOpt, s.valid, s.celsius.isFinite else { continue }

            let key = Self.cString(from: &s.key, maxLen: Int(CSMC_MAX_KEY_LEN))
            let rawLabel = Self.cString(from: &s.label, maxLen: Int(CSMC_MAX_LABEL_LEN))
            let isHID = (s.source == CSMC_SOURCE_HID)
            if isHID && rawLabel.lowercased().contains("tcal") {
                continue
            }
            let domain = isHID ? Self.classifyHIDDomain(label: rawLabel) : Self.classifySMCDomain(key: key)
            let friendlyLabel = isHID ? rawLabel : Self.friendlySMCLabel(key: key)

            sensors.append(
                SensorReading(
                    key: key,
                    label: friendlyLabel,
                    domain: domain,
                    celsius: s.celsius,
                    source: isHID ? "hid" : "smc"
                )
            )
        }

        let fused = Self.fuseDomainMetrics(sensors: sensors)

        return ThermalSnapshot(
            timestamp: now,
            monotonicUptimeSec: uptime,
            hardware: cachedIdentity,
            powerSource: powerSource,
            lowPowerMode: lowPowerMode,
            smcConnected: rawSample.smc_connected,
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
            ambientTemp: fused.ambientTemp,
            pmuDieMax: fused.pmuDieMax
        )
    }

    public static func fuseDomainMetrics(sensors: [SensorReading]) -> FusedThermalDomains {
        var pCoreVals: [Double] = []
        var eCoreVals: [Double] = []
        var legacyCPUVals: [Double] = []
        var tcmbVal: Double?
        var tvdcVal: Double?
        var tvdpVal: Double?

        var gpuVals: [Double] = []
        var tvdgVal: Double?

        var pmuBoardVals: [Double] = []
        var pmuDieVals: [Double] = []
        var tpdxVal: Double?

        var ssdVals: [Double] = []
        var th0xVal: Double?

        var batteryVals: [Double] = []
        var skinVals: [Double] = []
        var tvs0Val: Double?
        var ta0pVal: Double?

        var hidCPUVals: [Double] = []

        for sensor in sensors where sensor.celsius.isFinite {
            let key = sensor.key
            let celsius = sensor.celsius
            if sensor.source == "hid" {
                let lowerLabel = sensor.label.lowercased()
                if lowerLabel.contains("tcal") {
                    continue
                }
                switch sensor.domain {
                case .cpu: hidCPUVals.append(celsius)
                case .gpu: gpuVals.append(celsius)
                case .pmu:
                    if lowerLabel.contains("tdie") {
                        pmuDieVals.append(celsius)
                    } else {
                        pmuBoardVals.append(celsius)
                    }
                case .ssd: ssdVals.append(celsius)
                case .battery: batteryVals.append(celsius)
                case .palmRest: skinVals.append(celsius)
                case .ambient:
                    if ta0pVal == nil { ta0pVal = celsius }
                }
                continue
            }

            if key.hasPrefix("Tp") {
                pCoreVals.append(celsius)
            } else if key.hasPrefix("Te") {
                eCoreVals.append(celsius)
            } else if key == "TVDC" {
                tvdcVal = celsius
            } else if key == "TVDP" {
                tvdpVal = celsius
            } else if key == "TCMb" {
                tcmbVal = celsius
            } else if key.hasPrefix("TC") || key.hasPrefix("Tc") {
                legacyCPUVals.append(celsius)
            } else if key == "TVDG" {
                tvdgVal = celsius
            } else if key.hasPrefix("Tg") || key.hasPrefix("TG") {
                gpuVals.append(celsius)
            } else if key == "TPDX" {
                tpdxVal = celsius
            } else if key.hasPrefix("TPD") {
                pmuDieVals.append(celsius)
            } else if key.hasPrefix("TP") || key == "TMVR" || key == "TM0P" {
                pmuBoardVals.append(celsius)
            } else if key == "TH0x" {
                th0xVal = celsius
                ssdVals.append(celsius)
            } else if key.hasPrefix("TH0") || key.hasPrefix("TN0") {
                ssdVals.append(celsius)
            } else if key.hasPrefix("TB") && key.hasSuffix("T") {
                batteryVals.append(celsius)
            } else if key == "TVS0" {
                tvs0Val = celsius
                skinVals.append(celsius)
            } else if key.hasPrefix("Ts") && key.hasSuffix("P") {
                skinVals.append(celsius)
            } else if key == "TA0P" {
                ta0pVal = celsius
            }
        }

        let directCPUVals: [Double]
        let avgCPUVals: [Double]
        if !pCoreVals.isEmpty || !eCoreVals.isEmpty {
            directCPUVals = pCoreVals + eCoreVals
            avgCPUVals = pCoreVals.isEmpty ? eCoreVals : pCoreVals
        } else if !legacyCPUVals.isEmpty {
            directCPUVals = legacyCPUVals
            avgCPUVals = legacyCPUVals
        } else if !hidCPUVals.isEmpty {
            directCPUVals = hidCPUVals
            avgCPUVals = hidCPUVals
        } else if let tcmb = tcmbVal {
            directCPUVals = [tcmb]
            avgCPUVals = [tcmb]
        } else {
            directCPUVals = []
            avgCPUVals = []
        }

        let cpuDirectMax = directCPUVals.max() ?? 0.0
        let cpuAverage = Self.average(avgCPUVals)
        let cpuEfficiencyMax = eCoreVals.max() ?? cpuAverage

        let tvdcHot = tvdcVal.map { max(0.0, $0 - 8.5) }
        let tvdpHot = tvdpVal.map { max(0.0, $0 - 8.5) }
        let virtualMax = [tvdcHot, tvdpHot].compactMap { $0 }.max()
        let cpuVirtualHot = virtualMax ?? cpuDirectMax
        let cpuHot = max(cpuDirectMax, cpuVirtualHot)
        let hasCPUTelemetry = !directCPUVals.isEmpty || virtualMax != nil

        let gpuCalMax = gpuVals.max() ?? 0.0
        let gpuAverage = gpuVals.isEmpty ? gpuCalMax : Self.average(gpuVals)
        let gpuVirtualHot = tvdgVal.map { max(0.0, $0 - 7.0) } ?? gpuCalMax
        let gpuHot = max(gpuCalMax, gpuVirtualHot)
        let hasGPUTelemetry = !gpuVals.isEmpty || tvdgVal != nil

        let rawDiePeak: Double? = (tpdxVal != nil || !pmuDieVals.isEmpty)
            ? max(tpdxVal ?? 0.0, pmuDieVals.max() ?? 0.0)
            : nil
        let dieEquiv: Double?
        if let peak = rawDiePeak {
            let mean = pmuDieVals.isEmpty ? peak : Self.average(pmuDieVals)
            // High-current PMIC bare-die MOSFET junctions (TPD0..TPDN) sit 10-16°C above PCB/VRM thermal stress
            let eqMean = max(min(mean, 42.0), mean - 10.0)
            let eqPeak = max(min(peak, 42.0), peak - 15.0)
            dieEquiv = max(eqMean, eqPeak)
        } else {
            dieEquiv = nil
        }
        let pmuMax = max(pmuBoardVals.max() ?? 0.0, dieEquiv ?? 0.0)
        let hasPMUTelemetry = !pmuBoardVals.isEmpty || rawDiePeak != nil

        let ssdMax = max(th0xVal ?? 0.0, ssdVals.max() ?? 0.0)
        let hasSSDTelemetry = th0xVal != nil || !ssdVals.isEmpty

        let batteryTemp = batteryVals.max() ?? 0.0
        let hasBatteryTelemetry = !batteryVals.isEmpty

        let skinTemp = tvs0Val ?? (skinVals.max() ?? 0.0)
        let hasSkinTelemetry = tvs0Val != nil || !skinVals.isEmpty

        let ambientTemp = ta0pVal ?? 22.0
        let hasAmbientTelemetry = ta0pVal != nil

        return FusedThermalDomains(
            hasCPUTelemetry: hasCPUTelemetry,
            hasGPUTelemetry: hasGPUTelemetry,
            hasPMUTelemetry: hasPMUTelemetry,
            hasSSDTelemetry: hasSSDTelemetry,
            hasBatteryTelemetry: hasBatteryTelemetry,
            hasSkinTelemetry: hasSkinTelemetry,
            hasAmbientTelemetry: hasAmbientTelemetry,
            cpuHot: cpuHot,
            cpuAverage: cpuAverage,
            cpuEfficiencyMax: cpuEfficiencyMax,
            cpuVirtualHot: cpuVirtualHot,
            gpuHot: gpuHot,
            gpuAverage: gpuAverage,
            gpuVirtualHot: gpuVirtualHot,
            pmuMax: pmuMax,
            pmuDieMax: rawDiePeak,
            ssdMax: ssdMax,
            batteryTemp: batteryTemp,
            skinTemp: skinTemp,
            ambientTemp: ambientTemp
        )
    }

    // MARK: - Helpers

    private static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        return values.reduce(0.0, +) / Double(values.count)
    }

    private static func fanLabel(index: Int, total: Int) -> String {
        if total <= 1 {
            return "System Fan"
        }
        if total == 2 {
            return index == 0 ? "Left Fan" : "Right Fan"
        }
        return "Fan \(index + 1)"
    }

    private static func fallbackChipName(arch: MacArchitecture) -> String {
        switch arch {
        case .appleSilicon: return "Apple Silicon"
        case .intel: return "Intel Core"
        case .unknown: return "Unknown CPU"
        }
    }

    private static func classifySMCDomain(key: String) -> ThermalDomain {
        if key.hasPrefix("Tp") || key.hasPrefix("Te") || key.hasPrefix("TC") || key.hasPrefix("Tc") ||
            key == "TVDC" || key == "TVDP" {
            return .cpu
        }
        if key.hasPrefix("Tg") || key.hasPrefix("TG") || key == "TVDG" {
            return .gpu
        }
        if key.hasPrefix("TP") || key == "TMVR" || key == "TM0P" {
            return .pmu
        }
        if key.hasPrefix("TH0") || key.hasPrefix("TN0") {
            return .ssd
        }
        if key.hasPrefix("TB") && key.hasSuffix("T") {
            return .battery
        }
        if key == "TVS0" || (key.hasPrefix("Ts") && key.hasSuffix("P")) {
            return .palmRest
        }
        if key == "TA0P" || key == "TW0P" {
            return .ambient
        }
        return .cpu
    }

    private static func classifyHIDDomain(label: String) -> ThermalDomain {
        let lower = label.lowercased()
        if lower.contains("gpu") || lower.contains("gfx") { return .gpu }
        if lower.contains("pmu") { return .pmu }
        if lower.contains("nand") || lower.contains("ssd") { return .ssd }
        if lower.contains("battery") || lower.contains("gas gauge") { return .battery }
        if lower.contains("skin") || lower.contains("palm") { return .palmRest }
        if lower.contains("ambient") { return .ambient }
        return .cpu
    }

    private static func friendlySMCLabel(key: String) -> String {
        switch key {
        case "TVDC": return "Virtual CPU Die (TVDC)"
        case "TVDP": return "Virtual CPU Pkg (TVDP)"
        case "TVDG": return "Virtual GPU Die (TVDG)"
        case "TPDX": return "PMIC Max Die Tj (TPDX)"
        case "TMVR": return "SoC/Mem VRM Board (TMVR)"
        case "TPMP": return "PMU Package Module (TPMP)"
        case "TPSD": return "Power Supply Diode (TPSD)"
        case "TPSP": return "Power Supply Proximity (TPSP)"
        case "TH0x": return "SSD Hotspot (TH0x)"
        case "TH0a": return "SSD Controller A (TH0a)"
        case "TH0b": return "SSD Controller B (TH0b)"
        case "TVS0": return "Chassis Skin (TVS0)"
        case "TA0P": return "Ambient Intake (TA0P)"
        case "TW0P": return "Wireless / Enclosure (TW0P)"
        case "TCMb": return "CPU Cluster Die (TCMb)"
        default:
            if key.hasPrefix("Tp") { return "P-Core (\(key))" }
            if key.hasPrefix("Te") { return "E-Core (\(key))" }
            if key.hasPrefix("Tg") || key.hasPrefix("TG") { return "GPU Core (\(key))" }
            if key.hasPrefix("TPD") { return "PMIC Die Tj (\(key))" }
            if key.hasPrefix("TB") { return "Battery (\(key))" }
            if key.hasPrefix("Ts") { return "Palm Rest (\(key))" }
            if key.hasPrefix("TC") || key.hasPrefix("Tc") { return "CPU (\(key))" }
            return key
        }
    }

    private static func cString<T>(from tuple: inout T, maxLen: Int) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = min(maxLen, bytes.count)
            var len = 0
            while len < count && bytes[len] != 0 {
                len += 1
            }
            return String(decoding: bytes.prefix(len), as: UTF8.self)
        }
    }
}
