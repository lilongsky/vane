import Foundation

// MARK: - Hardware & Telemetry Contracts

public enum MacArchitecture: String, Codable, Sendable {
    case appleSilicon = "apple_silicon"
    case intel = "intel"
    case unknown = "unknown"
}

public enum MacTopology: String, Codable, CaseIterable, Sendable {
    case fanlessPassive = "fanless_passive"
    case compactSingleFanDesktop = "compact_single_desktop"
    case singleFanLaptop = "single_fan_laptop"
    case dualFanAsymmetricLaptop = "dual_fan_laptop"
    case multiFanWorkstation = "multi_fan_workstation"

    public var displayNameZH: String {
        switch self {
        case .fanlessPassive: return "无风扇被动散热 (Air)"
        case .compactSingleFanDesktop: return "紧凑单风扇桌面 (Mac mini / 24\" iMac)"
        case .singleFanLaptop: return "单风扇笔记本 (支持 0-RPM 停转)"
        case .dualFanAsymmetricLaptop: return "双风扇笔记本 (独立冷热风道)"
        case .multiFanWorkstation: return "多风扇桌面工作站 (Studio / Pro)"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .fanlessPassive: return "Fanless Passive (MacBook Air)"
        case .compactSingleFanDesktop: return "Compact Single-Fan Desktop"
        case .singleFanLaptop: return "Single-Fan Laptop (Zero-RPM)"
        case .dualFanAsymmetricLaptop: return "Dual-Fan Laptop (Asymmetric)"
        case .multiFanWorkstation: return "Multi-Fan Desktop Workstation"
        }
    }
}

public enum PowerSourceKind: String, Codable, Sendable {
    case ac = "ac"
    case battery = "battery"
    case unknown = "unknown"
}

public enum ThermalDomain: String, Codable, CaseIterable, Sendable {
    case cpu = "cpu"
    case gpu = "gpu"
    case pmu = "pmu"
    case ssd = "ssd"
    case battery = "battery"
    case palmRest = "palm_rest"
    case ambient = "ambient"

    public var displayNameZH: String {
        switch self {
        case .cpu: return "CPU 热点"
        case .gpu: return "GPU 热点"
        case .pmu: return "PMU 供电"
        case .ssd: return "SSD 闪存"
        case .battery: return "电池"
        case .palmRest: return "掌托/机身"
        case .ambient: return "进风环境"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .cpu: return "CPU Hotspot"
        case .gpu: return "GPU Hotspot"
        case .pmu: return "PMU VRM"
        case .ssd: return "SSD NAND"
        case .battery: return "Battery"
        case .palmRest: return "Chassis / Skin"
        case .ambient: return "Ambient Intake"
        }
    }
}

public enum FanControlModeKind: Int, Codable, Sendable {
    case automatic = 0
    case manual = 1
}

public struct FanReading: Codable, Equatable, Sendable {
    public var index: Int
    public var label: String
    public var minRPM: Double
    public var maxRPM: Double
    public var actualRPM: Double
    public var targetRPM: Double
    public var mode: FanControlModeKind
    public var supportsZeroRPM: Bool
    public var minRunningRPM: Double
    public var isValid: Bool

    public init(
        index: Int,
        label: String,
        minRPM: Double,
        maxRPM: Double,
        actualRPM: Double,
        targetRPM: Double,
        mode: FanControlModeKind,
        supportsZeroRPM: Bool,
        minRunningRPM: Double? = nil,
        isValid: Bool = true
    ) {
        self.index = index
        self.label = label
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.actualRPM = actualRPM
        self.targetRPM = targetRPM
        self.mode = mode
        self.supportsZeroRPM = supportsZeroRPM
        if let minRunningRPM {
            self.minRunningRPM = minRunningRPM
        } else if supportsZeroRPM {
            self.minRunningRPM = minRPM > 10.0 ? minRPM : min(maxRPM, 1200.0)
        } else {
            self.minRunningRPM = minRPM
        }
        self.isValid = isValid
    }
}

public struct SensorReading: Codable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var domain: ThermalDomain
    public var celsius: Double
    public var source: String // "smc" or "hid"

    public init(key: String, label: String, domain: ThermalDomain, celsius: Double, source: String = "smc") {
        self.key = key
        self.label = label
        self.domain = domain
        self.celsius = celsius
        self.source = source
    }
}

public struct HardwareIdentity: Codable, Equatable, Sendable {
    public var modelIdentifier: String
    public var machineName: String
    public var chipName: String
    public var architecture: MacArchitecture
    public var isLaptop: Bool
    public var coreCount: Int
    public var fanCount: Int
    public var detectedTopology: MacTopology

    public init(
        modelIdentifier: String,
        machineName: String,
        chipName: String,
        architecture: MacArchitecture,
        isLaptop: Bool,
        coreCount: Int,
        fanCount: Int,
        detectedTopology: MacTopology
    ) {
        self.modelIdentifier = modelIdentifier
        self.machineName = machineName
        self.chipName = chipName
        self.architecture = architecture
        self.isLaptop = isLaptop
        self.coreCount = coreCount
        self.fanCount = fanCount
        self.detectedTopology = detectedTopology
    }
}

public struct ThermalSnapshot: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var monotonicUptimeSec: TimeInterval?
    public var hardware: HardwareIdentity
    public var powerSource: PowerSourceKind
    public var lowPowerMode: Bool
    public var smcConnected: Bool
    public var fans: [FanReading]
    public var sensors: [SensorReading]

    // Explicit telemetry coverage flags (true only when domain had valid fresh samples)
    public var hasCPUTelemetry: Bool
    public var hasGPUTelemetry: Bool
    public var hasPMUTelemetry: Bool
    public var hasSSDTelemetry: Bool
    public var hasBatteryTelemetry: Bool
    public var hasSkinTelemetry: Bool
    public var hasAmbientTelemetry: Bool

    // Fused per-domain metrics (Celsius)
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

    public init(
        timestamp: Date = Date(),
        monotonicUptimeSec: TimeInterval? = nil,
        hardware: HardwareIdentity,
        powerSource: PowerSourceKind,
        lowPowerMode: Bool,
        smcConnected: Bool,
        fans: [FanReading],
        sensors: [SensorReading],
        hasCPUTelemetry: Bool? = nil,
        hasGPUTelemetry: Bool? = nil,
        hasPMUTelemetry: Bool? = nil,
        hasSSDTelemetry: Bool? = nil,
        hasBatteryTelemetry: Bool? = nil,
        hasSkinTelemetry: Bool? = nil,
        hasAmbientTelemetry: Bool? = nil,
        cpuHot: Double,
        cpuAverage: Double,
        cpuEfficiencyMax: Double,
        cpuVirtualHot: Double,
        gpuHot: Double,
        gpuAverage: Double,
        gpuVirtualHot: Double,
        pmuMax: Double,
        ssdMax: Double,
        batteryTemp: Double,
        skinTemp: Double,
        ambientTemp: Double,
        pmuDieMax: Double? = nil
    ) {
        self.timestamp = timestamp
        self.monotonicUptimeSec = monotonicUptimeSec
        self.hardware = hardware
        self.powerSource = powerSource
        self.lowPowerMode = lowPowerMode
        self.smcConnected = smcConnected
        self.fans = fans
        self.sensors = sensors
        self.hasCPUTelemetry = hasCPUTelemetry ?? (cpuHot > 5.0 && cpuHot.isFinite)
        self.hasGPUTelemetry = hasGPUTelemetry ?? (gpuHot > 5.0 && gpuHot.isFinite)
        self.hasPMUTelemetry = hasPMUTelemetry ?? (pmuMax > 5.0 && pmuMax.isFinite)
        self.hasSSDTelemetry = hasSSDTelemetry ?? (ssdMax > 5.0 && ssdMax.isFinite)
        self.hasBatteryTelemetry = hasBatteryTelemetry ?? (batteryTemp > 5.0 && batteryTemp.isFinite)
        self.hasSkinTelemetry = hasSkinTelemetry ?? (skinTemp > 5.0 && skinTemp.isFinite)
        self.hasAmbientTelemetry = hasAmbientTelemetry ?? (ambientTemp > 5.0 && ambientTemp.isFinite && abs(ambientTemp - 22.0) > 0.001)
        self.cpuHot = cpuHot
        self.cpuAverage = cpuAverage
        self.cpuEfficiencyMax = cpuEfficiencyMax
        self.cpuVirtualHot = cpuVirtualHot
        self.gpuHot = gpuHot
        self.gpuAverage = gpuAverage
        self.gpuVirtualHot = gpuVirtualHot
        self.pmuMax = pmuMax
        self.pmuDieMax = pmuDieMax
        self.ssdMax = ssdMax
        self.batteryTemp = batteryTemp
        self.skinTemp = skinTemp
        self.ambientTemp = ambientTemp
    }
}

// MARK: - Curves, Profiles, Schedule & Config Contracts

public struct CurvePoint: Codable, Equatable, Sendable {
    public var tempC: Double
    public var rpm: Double

    public init(tempC: Double, rpm: Double) {
        self.tempC = tempC
        self.rpm = rpm
    }
}

public struct ThermalCurve: Codable, Equatable, Sendable {
    public var points: [CurvePoint]

    public init(points: [CurvePoint]) {
        self.points = points.sorted { $0.tempC < $1.tempC }
    }
}

public struct FanProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayNameZH: String
    public var displayNameEN: String
    public var descriptionZH: String
    public var descriptionEN: String

    public var minRPM: Double
    public var maxRPM: Double
    public var rampUpPerSec: Double
    public var rampDownPerSec: Double

    public var comboThresholdC: Double
    public var comboWeight: Double
    public var comboMaxBoostC: Double

    public var derivativeGain: Double
    public var derivativeMaxBoostC: Double

    public var cpuCurve: ThermalCurve
    public var gpuCurve: ThermalCurve
    public var pmuCurve: ThermalCurve
    public var ssdCurve: ThermalCurve

    public init(
        id: String,
        displayNameZH: String,
        displayNameEN: String,
        descriptionZH: String,
        descriptionEN: String,
        minRPM: Double,
        maxRPM: Double,
        rampUpPerSec: Double,
        rampDownPerSec: Double,
        comboThresholdC: Double,
        comboWeight: Double,
        comboMaxBoostC: Double,
        derivativeGain: Double,
        derivativeMaxBoostC: Double,
        cpuCurve: ThermalCurve,
        gpuCurve: ThermalCurve,
        pmuCurve: ThermalCurve,
        ssdCurve: ThermalCurve
    ) {
        self.id = id
        self.displayNameZH = displayNameZH
        self.displayNameEN = displayNameEN
        self.descriptionZH = descriptionZH
        self.descriptionEN = descriptionEN
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.rampUpPerSec = rampUpPerSec
        self.rampDownPerSec = rampDownPerSec
        self.comboThresholdC = comboThresholdC
        self.comboWeight = comboWeight
        self.comboMaxBoostC = comboMaxBoostC
        self.derivativeGain = derivativeGain
        self.derivativeMaxBoostC = derivativeMaxBoostC
        self.cpuCurve = cpuCurve
        self.gpuCurve = gpuCurve
        self.pmuCurve = pmuCurve
        self.ssdCurve = ssdCurve
    }
}

public enum DayFilter: String, Codable, CaseIterable, Sendable {
    case all = "all"
    case weekday = "weekday"
    case weekend = "weekend"
}

public struct ScheduleRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var startMinute: Int // 0..1439
    public var endMinute: Int   // 0..1439 (supports overnight wraparound startMinute > endMinute)
    public var days: DayFilter
    public var profileID: String

    public init(id: String = UUID().uuidString, startMinute: Int, endMinute: Int, days: DayFilter, profileID: String) {
        self.id = id
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.days = days
        self.profileID = profileID
    }
}

public struct SafetyConfig: Codable, Equatable, Sendable {
    public var cpuStartC: Double
    public var cpuFullC: Double
    public var gpuStartC: Double
    public var gpuFullC: Double
    public var pmuStartC: Double
    public var batteryMaxC: Double
    public var skinMaxC: Double
    public var hysteresisC: Double

    public init(
        cpuStartC: Double = 88,
        cpuFullC: Double = 96,
        gpuStartC: Double = 84,
        gpuFullC: Double = 92,
        pmuStartC: Double = 90,
        batteryMaxC: Double = 39,
        skinMaxC: Double = 46,
        hysteresisC: Double = 5.0
    ) {
        self.cpuStartC = cpuStartC
        self.cpuFullC = cpuFullC
        self.gpuStartC = gpuStartC
        self.gpuFullC = gpuFullC
        self.pmuStartC = pmuStartC
        self.batteryMaxC = batteryMaxC
        self.skinMaxC = skinMaxC
        self.hysteresisC = hysteresisC
    }
}

public enum ControlModeSetting: String, Codable, Sendable {
    case smartSchedule = "smart_schedule"
    case fixedProfile = "fixed_profile"
    case appleAutomatic = "apple_automatic"
}

public enum MenuBarDisplayStyle: String, Codable, CaseIterable, Sendable {
    case tempAndRPM = "temp_and_rpm"
    case tempOnly = "temp_only"
    case iconOnly = "icon_only"
}

public struct VaneConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 2

    public var schemaVersion: Int
    public var enabled: Bool
    public var controlMode: ControlModeSetting
    public var fixedProfileID: String
    public var topologyOverride: MacTopology?
    public var languageCode: String // "auto", "zh-Hans", "en"
    public var menuBarStyle: MenuBarDisplayStyle
    public var launchAtLogin: Bool

    public var alphaUp: Double
    public var alphaDown: Double
    public var deadbandRPM: Double
    public var keepaliveSec: Double
    public var batteryQuietOffsetRPM: Double

    public var safety: SafetyConfig
    public var defaultProfileID: String
    public var profiles: [FanProfile]
    public var schedules: [ScheduleRule]

    public init(
        schemaVersion: Int = VaneConfig.currentSchemaVersion,
        enabled: Bool = true,
        controlMode: ControlModeSetting = .smartSchedule,
        fixedProfileID: String = "day_balanced",
        topologyOverride: MacTopology? = nil,
        languageCode: String = "auto",
        menuBarStyle: MenuBarDisplayStyle = .tempAndRPM,
        launchAtLogin: Bool = false,
        alphaUp: Double = 0.45,
        alphaDown: Double = 0.12,
        deadbandRPM: Double = 25,
        keepaliveSec: Double = 15,
        batteryQuietOffsetRPM: Double = 250,
        safety: SafetyConfig = SafetyConfig(),
        defaultProfileID: String = "day_balanced",
        profiles: [FanProfile] = [],
        schedules: [ScheduleRule] = []
    ) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.controlMode = controlMode
        self.fixedProfileID = fixedProfileID
        self.topologyOverride = topologyOverride
        self.languageCode = languageCode
        self.menuBarStyle = menuBarStyle
        self.launchAtLogin = launchAtLogin
        self.alphaUp = alphaUp
        self.alphaDown = alphaDown
        self.deadbandRPM = deadbandRPM
        self.keepaliveSec = keepaliveSec
        self.batteryQuietOffsetRPM = batteryQuietOffsetRPM
        self.safety = safety
        self.defaultProfileID = defaultProfileID
        self.profiles = profiles
        self.schedules = schedules
    }
}

public struct OverrideState: Codable, Equatable, Sendable {
    public var mode: String // profile id, "fixed:<rpm>", or "auto"
    public var expiresAt: Date?

    public init(mode: String, expiresAt: Date?) {
        self.mode = mode
        self.expiresAt = expiresAt
    }
}

public struct ControlDecision: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var topology: MacTopology
    public var activeProfileID: String
    public var activeProfileNameZH: String
    public var activeProfileNameEN: String
    public var reason: String // "schedule", "override", "override_fixed", "apple_auto", "passive", "default"
    public var primaryDriver: String // "cpu", "gpu", "pmu", "ssd", "safety", "fixed", "auto", "passive"
    public var safetyActive: Bool
    public var zeroRPMHolding: Bool
    public var overrideExpiresAt: Date?

    public var rawCPUHotC: Double
    public var rawGPUHotC: Double
    public var comboBoostC: Double
    public var derivativeBoostC: Double
    public var soakBoostC: Double
    public var ambientDeltaC: Double
    public var effectiveCPUC: Double
    public var effectiveGPUC: Double

    public var perFanTargetRPM: [Double]
    public var perFanShouldWrite: [Bool]
    public var coolingHeadroomC: Double

    public init(
        timestamp: Date = Date(),
        topology: MacTopology,
        activeProfileID: String,
        activeProfileNameZH: String,
        activeProfileNameEN: String,
        reason: String,
        primaryDriver: String,
        safetyActive: Bool,
        zeroRPMHolding: Bool,
        overrideExpiresAt: Date?,
        rawCPUHotC: Double,
        rawGPUHotC: Double,
        comboBoostC: Double,
        derivativeBoostC: Double,
        soakBoostC: Double,
        ambientDeltaC: Double,
        effectiveCPUC: Double,
        effectiveGPUC: Double,
        perFanTargetRPM: [Double],
        perFanShouldWrite: [Bool],
        coolingHeadroomC: Double
    ) {
        self.timestamp = timestamp
        self.topology = topology
        self.activeProfileID = activeProfileID
        self.activeProfileNameZH = activeProfileNameZH
        self.activeProfileNameEN = activeProfileNameEN
        self.reason = reason
        self.primaryDriver = primaryDriver
        self.safetyActive = safetyActive
        self.zeroRPMHolding = zeroRPMHolding
        self.overrideExpiresAt = overrideExpiresAt
        self.rawCPUHotC = rawCPUHotC
        self.rawGPUHotC = rawGPUHotC
        self.comboBoostC = comboBoostC
        self.derivativeBoostC = derivativeBoostC
        self.soakBoostC = soakBoostC
        self.ambientDeltaC = ambientDeltaC
        self.effectiveCPUC = effectiveCPUC
        self.effectiveGPUC = effectiveGPUC
        self.perFanTargetRPM = perFanTargetRPM
        self.perFanShouldWrite = perFanShouldWrite
        self.coolingHeadroomC = coolingHeadroomC
    }
}

public struct HelperStatus: Codable, Equatable, Sendable {
    public var reachable: Bool
    public var version: Int
    public var fanCount: Int
    public var manualMask: UInt32
    public var watchdogSeconds: Int
    public var message: String

    public init(
        reachable: Bool,
        version: Int = 0,
        fanCount: Int = 0,
        manualMask: UInt32 = 0,
        watchdogSeconds: Int = 30,
        message: String = ""
    ) {
        self.reachable = reachable
        self.version = version
        self.fanCount = fanCount
        self.manualMask = manualMask
        self.watchdogSeconds = watchdogSeconds
        self.message = message
    }
}

// MARK: - Module Boundaries (Dependency Injection Protocols)

public protocol HardwareProviding: Sendable {
    func hardwareIdentity() -> HardwareIdentity
    func sampleSnapshot() -> ThermalSnapshot
}

public protocol HelperControlling: Sendable {
    func ping() -> HelperStatus
    func setFanRPM(fanIndex: Int, rpm: Double) -> Bool
    func restoreAutomatic(fanIndex: Int?) -> Bool
    func heartbeat() -> Bool
}
