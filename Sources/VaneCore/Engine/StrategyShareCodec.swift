import Compression
import Foundation

public enum VaneShareError: Error, LocalizedError, Equatable, Sendable {
    case emptyPayload
    case payloadTooLarge
    case invalidShareCode
    case decompressionFailed
    case invalidJSONFormat
    case noProfilesInBundle

    public var errorDescription: String? {
        switch self {
        case .emptyPayload:
            return "Share payload is empty."
        case .payloadTooLarge:
            return "Share payload exceeds maximum supported size."
        case .invalidShareCode:
            return "Invalid Vane share code (expected 'vane1:...')."
        case .decompressionFailed:
            return "Failed to decompress Vane share code."
        case .invalidJSONFormat:
            return "Invalid Vane profile/strategy JSON format."
        case .noProfilesInBundle:
            return "Imported share bundle contains no fan profiles."
        }
    }
}

public enum VaneShareKind: String, Codable, Sendable {
    case singleProfile = "single_profile"
    case fullStrategy = "full_strategy"
}

public struct VaneShareBundle: Codable, Equatable, Sendable {
    public static let formatVersion = "vane.share.v1"

    public var format: String
    public var kind: VaneShareKind
    public var exportedAt: Date
    public var sourceModelIdentifier: String?
    public var sourceTopology: MacTopology
    public var sourceFanMinRPM: Double
    public var sourceFanMaxRPM: Double
    public var sourceSupportsZeroRPM: Bool

    public var profiles: [FanProfile]
    public var schedules: [ScheduleRule]?
    public var safety: SafetyConfig?
    public var alphaUp: Double?
    public var alphaDown: Double?
    public var deadbandRPM: Double?
    public var batteryQuietOffsetRPM: Double?
    public var defaultProfileID: String?
    public var fixedProfileID: String?
    public var controlMode: ControlModeSetting?

    public init(
        format: String = VaneShareBundle.formatVersion,
        kind: VaneShareKind,
        exportedAt: Date = Date(),
        sourceModelIdentifier: String? = nil,
        sourceTopology: MacTopology,
        sourceFanMinRPM: Double,
        sourceFanMaxRPM: Double,
        sourceSupportsZeroRPM: Bool,
        profiles: [FanProfile],
        schedules: [ScheduleRule]? = nil,
        safety: SafetyConfig? = nil,
        alphaUp: Double? = nil,
        alphaDown: Double? = nil,
        deadbandRPM: Double? = nil,
        batteryQuietOffsetRPM: Double? = nil,
        defaultProfileID: String? = nil,
        fixedProfileID: String? = nil,
        controlMode: ControlModeSetting? = nil
    ) {
        self.format = format
        self.kind = kind
        self.exportedAt = exportedAt
        self.sourceModelIdentifier = sourceModelIdentifier
        self.sourceTopology = sourceTopology
        self.sourceFanMinRPM = sourceFanMinRPM
        self.sourceFanMaxRPM = sourceFanMaxRPM
        self.sourceSupportsZeroRPM = sourceSupportsZeroRPM
        self.profiles = profiles
        self.schedules = schedules
        self.safety = safety
        self.alphaUp = alphaUp
        self.alphaDown = alphaDown
        self.deadbandRPM = deadbandRPM
        self.batteryQuietOffsetRPM = batteryQuietOffsetRPM
        self.defaultProfileID = defaultProfileID
        self.fixedProfileID = fixedProfileID
        self.controlMode = controlMode
    }
}

public enum StrategyShareCodec {
    public static let shareCodePrefix = "vane1:"
    private static let maxShareCodeChars = 65_536
    private static let maxDecompressedBytes = 262_144
    private static let maxJSONBytes = 1_048_576

    // MARK: - Bundle Creation

    public static func makeSingleProfileBundle(
        profile: FanProfile,
        hardware: HardwareIdentity?,
        fans: [FanReading],
        topology: MacTopology
    ) -> VaneShareBundle {
        let bounds = effectiveHardwareBounds(fans: fans, topology: topology, fallbackProfiles: [profile])
        return VaneShareBundle(
            kind: .singleProfile,
            exportedAt: Date(),
            sourceModelIdentifier: hardware?.modelIdentifier,
            sourceTopology: topology,
            sourceFanMinRPM: bounds.minRPM,
            sourceFanMaxRPM: bounds.maxRPM,
            sourceSupportsZeroRPM: bounds.supportsZeroRPM,
            profiles: [profile]
        )
    }

    public static func makeFullStrategyBundle(
        config: VaneConfig,
        hardware: HardwareIdentity?,
        fans: [FanReading]
    ) -> VaneShareBundle {
        let topology = config.topologyOverride ?? hardware?.detectedTopology ?? .compactSingleFanDesktop
        let bounds = effectiveHardwareBounds(fans: fans, topology: topology, fallbackProfiles: config.profiles)
        return VaneShareBundle(
            kind: .fullStrategy,
            exportedAt: Date(),
            sourceModelIdentifier: hardware?.modelIdentifier,
            sourceTopology: topology,
            sourceFanMinRPM: bounds.minRPM,
            sourceFanMaxRPM: bounds.maxRPM,
            sourceSupportsZeroRPM: bounds.supportsZeroRPM,
            profiles: config.profiles,
            schedules: config.schedules,
            safety: config.safety,
            alphaUp: config.alphaUp,
            alphaDown: config.alphaDown,
            deadbandRPM: config.deadbandRPM,
            batteryQuietOffsetRPM: config.batteryQuietOffsetRPM,
            defaultProfileID: config.defaultProfileID,
            fixedProfileID: config.fixedProfileID,
            controlMode: config.controlMode
        )
    }

    // MARK: - Encoding

    public static func encodeJSON(_ bundle: VaneShareBundle) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(bundle)
    }

    public static func encodeShareCode(_ bundle: VaneShareBundle) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let rawData = try enc.encode(bundle)
        guard rawData.count <= maxDecompressedBytes else {
            throw VaneShareError.payloadTooLarge
        }

        let dstCapacity = max(256, rawData.count + 64)
        var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)
        let compressedSize: Int = rawData.withUnsafeBytes { srcRaw in
            guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                &dstBuffer,
                dstCapacity,
                srcPtr,
                rawData.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard compressedSize > 0 else {
            throw VaneShareError.payloadTooLarge
        }

        let compressedData = Data(dstBuffer.prefix(compressedSize))
        let b64 = compressedData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return shareCodePrefix + b64
    }

    // MARK: - Decoding

    public static func decode(_ rawString: String) throws -> VaneShareBundle {
        let trimmed = rawString.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`\"'")))
        guard !trimmed.isEmpty else {
            throw VaneShareError.emptyPayload
        }

        if let extracted = extractShareToken(from: trimmed) {
            return try decodeShareToken(extracted)
        }

        guard let data = trimmed.data(using: .utf8) else {
            throw VaneShareError.invalidJSONFormat
        }
        return try decode(data: data)
    }

    public static func decode(data: Data) throws -> VaneShareBundle {
        guard !data.isEmpty else {
            throw VaneShareError.emptyPayload
        }
        guard data.count <= maxJSONBytes else {
            throw VaneShareError.payloadTooLarge
        }

        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix(shareCodePrefix) {
                return try decodeShareToken(trimmed)
            }
        }

        let decoder = makeDecoder()
        if let bundle = try? decoder.decode(VaneShareBundle.self, from: data) {
            guard !bundle.profiles.isEmpty else {
                throw VaneShareError.noProfilesInBundle
            }
            return bundle
        }

        if let cfg = try? decoder.decode(VaneConfig.self, from: data) {
            guard !cfg.profiles.isEmpty else {
                throw VaneShareError.noProfilesInBundle
            }
            let topo = cfg.topologyOverride ?? .compactSingleFanDesktop
            return makeFullStrategyBundle(config: cfg, hardware: nil, fans: [])
                .withTopology(topo)
        }

        if let profile = try? decoder.decode(FanProfile.self, from: data) {
            let topo: MacTopology = profile.minRPM == 0 && profile.maxRPM > 0 ? .singleFanLaptop : .compactSingleFanDesktop
            return makeSingleProfileBundle(profile: profile, hardware: nil, fans: [], topology: topo)
        }

        throw VaneShareError.invalidJSONFormat
    }

    // MARK: - Hardware-Adaptive Rescaling & Application

    public static func adaptProfile(
        _ profile: FanProfile,
        sourceMinRPM: Double,
        sourceMaxRPM: Double,
        sourceSupportsZero: Bool,
        targetFans: [FanReading],
        targetTopology: MacTopology
    ) -> (profile: FanProfile, didAdaptBounds: Bool) {
        if targetTopology == .fanlessPassive {
            return (profile, false)
        }

        let targetBounds = effectiveHardwareBounds(
            fans: targetFans,
            topology: targetTopology,
            fallbackProfiles: []
        )
        let dstMin = targetBounds.minRPM
        let dstMax = max(dstMin + 100.0, targetBounds.maxRPM)
        let dstZero = targetBounds.supportsZeroRPM

        let srcMin = sourceMinRPM.isFinite ? max(0, sourceMinRPM) : dstMin
        let srcMax = sourceMaxRPM.isFinite ? max(srcMin + 100.0, sourceMaxRPM) : dstMax

        if abs(srcMin - dstMin) <= 15.0 && abs(srcMax - dstMax) <= 15.0 && sourceSupportsZero == dstZero {
            return (profile, false)
        }

        let srcSpinMin: Double
        if srcMin > 10.0 {
            srcSpinMin = srcMin
        } else {
            let positivePointMin = (
                profile.cpuCurve.points.map(\.rpm) +
                profile.gpuCurve.points.map(\.rpm) +
                profile.pmuCurve.points.map(\.rpm) +
                profile.ssdCurve.points.map(\.rpm)
            ).filter { $0 > 10.0 }.min()
            srcSpinMin = min(srcMax - 100.0, positivePointMin ?? min(srcMax, 1200.0))
        }
        let srcSpan = max(100.0, srcMax - srcSpinMin)
        let dstSpan = max(100.0, dstMax - dstMin)

        func mapRPM(_ rpm: Double) -> Double {
            guard rpm.isFinite else { return dstMin }
            if rpm <= 10.0 {
                return dstZero ? 0.0 : dstMin
            }
            let frac = min(1.0, max(0.0, (rpm - srcSpinMin) / srcSpan))
            return (dstMin + frac * dstSpan).rounded()
        }

        func mapCurve(_ curve: ThermalCurve) -> ThermalCurve {
            ThermalCurve(points: curve.points.map { CurvePoint(tempC: $0.tempC, rpm: mapRPM($0.rpm)) })
        }

        var adapted = profile
        adapted.minRPM = (profile.minRPM <= 10.0 && dstZero) ? 0.0 : mapRPM(max(profile.minRPM, srcSpinMin))
        let mappedMax = mapRPM(profile.maxRPM)
        adapted.maxRPM = min(dstMax, max(adapted.minRPM + 100.0, mappedMax))

        let slewScale = min(2.5, max(0.4, dstSpan / srcSpan))
        adapted.rampUpPerSec = (profile.rampUpPerSec * slewScale).rounded()
        adapted.rampDownPerSec = (profile.rampDownPerSec * slewScale).rounded()

        adapted.cpuCurve = mapCurve(profile.cpuCurve)
        adapted.gpuCurve = mapCurve(profile.gpuCurve)
        adapted.pmuCurve = mapCurve(profile.pmuCurve)
        adapted.ssdCurve = mapCurve(profile.ssdCurve)

        return (adapted, true)
    }

    public static func apply(
        _ bundle: VaneShareBundle,
        to currentConfig: VaneConfig,
        targetHardware: HardwareIdentity,
        targetFans: [FanReading],
        adaptToHardware: Bool = true,
        overwriteExistingProfile: Bool = false
    ) throws -> (config: VaneConfig, importedProfileIDs: [String], adaptedBounds: Bool) {
        guard !bundle.profiles.isEmpty else {
            throw VaneShareError.noProfilesInBundle
        }

        let targetTopo = currentConfig.topologyOverride ?? targetHardware.detectedTopology
        var out = currentConfig
        var importedIDs: [String] = []
        var anyAdapted = false

        func adaptIfNeeded(_ p: FanProfile) -> FanProfile {
            guard adaptToHardware else { return p }
            let result = adaptProfile(
                p,
                sourceMinRPM: bundle.sourceFanMinRPM,
                sourceMaxRPM: bundle.sourceFanMaxRPM,
                sourceSupportsZero: bundle.sourceSupportsZeroRPM,
                targetFans: targetFans,
                targetTopology: targetTopo
            )
            if result.didAdaptBounds {
                anyAdapted = true
            }
            return result.profile
        }

        switch bundle.kind {
        case .singleProfile:
            var incoming = adaptIfNeeded(bundle.profiles[0])
            if let existingIdx = out.profiles.firstIndex(where: { $0.id == incoming.id }) {
                if overwriteExistingProfile {
                    out.profiles[existingIdx] = incoming
                } else {
                    let uniqueID = uniqueProfileID(base: "\(incoming.id)_shared", existing: out.profiles.map(\.id))
                    incoming.id = uniqueID
                    if !incoming.displayNameZH.hasSuffix(" (导入)") {
                        incoming.displayNameZH += " (导入)"
                    }
                    if !incoming.displayNameEN.hasSuffix(" (Imported)") {
                        incoming.displayNameEN += " (Imported)"
                    }
                    out.profiles.append(incoming)
                }
            } else {
                out.profiles.append(incoming)
            }
            importedIDs = [incoming.id]

        case .fullStrategy:
            let adaptedProfiles = bundle.profiles.map(adaptIfNeeded)
            out.profiles = adaptedProfiles
            if let schedules = bundle.schedules, !schedules.isEmpty {
                out.schedules = schedules
            }
            if let safety = bundle.safety {
                out.safety = safety
            }
            if let alphaUp = bundle.alphaUp { out.alphaUp = alphaUp }
            if let alphaDown = bundle.alphaDown { out.alphaDown = alphaDown }
            if let deadband = bundle.deadbandRPM { out.deadbandRPM = deadband }
            if let batOffset = bundle.batteryQuietOffsetRPM { out.batteryQuietOffsetRPM = batOffset }
            if let defID = bundle.defaultProfileID { out.defaultProfileID = defID }
            if let fixID = bundle.fixedProfileID { out.fixedProfileID = fixID }
            if let mode = bundle.controlMode {
                out.controlMode = targetTopo == .fanlessPassive ? .appleAutomatic : mode
            }
            out.schemaVersion = VaneConfig.currentSchemaVersion
            importedIDs = adaptedProfiles.map(\.id)
        }

        let sanitized = TopologyProfiles.sanitizedConfig(
            out,
            fallbackTopology: targetTopo,
            fans: targetFans
        )
        return (sanitized, importedIDs, anyAdapted)
    }

    // MARK: - Helpers

    private static func extractShareToken(from text: String) -> String? {
        guard let range = text.range(of: "vane1:[A-Za-z0-9_=-]+", options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(text[range])
    }

    private static func decodeShareToken(_ token: String) throws -> VaneShareBundle {
        guard token.count <= maxShareCodeChars else {
            throw VaneShareError.payloadTooLarge
        }
        let lowerPrefix = shareCodePrefix.lowercased()
        guard token.lowercased().hasPrefix(lowerPrefix) else {
            throw VaneShareError.invalidShareCode
        }
        let body = String(token.dropFirst(shareCodePrefix.count))
        guard !body.isEmpty else {
            throw VaneShareError.invalidShareCode
        }

        var b64 = body
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        guard let compressed = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !compressed.isEmpty else {
            throw VaneShareError.invalidShareCode
        }

        var decompressed = [UInt8](repeating: 0, count: maxDecompressedBytes)
        let decodedSize: Int = compressed.withUnsafeBytes { srcRaw in
            guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(
                &decompressed,
                maxDecompressedBytes,
                srcPtr,
                compressed.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard decodedSize > 0, decodedSize < maxDecompressedBytes else {
            throw VaneShareError.decompressionFailed
        }

        let jsonData = Data(decompressed.prefix(decodedSize))
        let decoder = makeDecoder()
        guard let bundle = try? decoder.decode(VaneShareBundle.self, from: jsonData) else {
            throw VaneShareError.invalidJSONFormat
        }
        guard !bundle.profiles.isEmpty else {
            throw VaneShareError.noProfilesInBundle
        }
        return bundle
    }

    private static func effectiveHardwareBounds(
        fans: [FanReading],
        topology: MacTopology,
        fallbackProfiles: [FanProfile]
    ) -> (minRPM: Double, maxRPM: Double, supportsZeroRPM: Bool) {
        let validFans = fans.filter { $0.isValid && $0.maxRPM > 0 }
        if !validFans.isEmpty {
            let zero = validFans.contains { $0.supportsZeroRPM }
            let nonZeroMins = validFans.map { $0.supportsZeroRPM ? max($0.minRunningRPM, $0.minRPM) : $0.minRPM }.filter { $0 > 0 }
            let minRPM = nonZeroMins.max() ?? fallbackMinRPM(for: topology)
            let maxRPM = validFans.map(\.maxRPM).max() ?? fallbackMaxRPM(for: topology)
            return (min(minRPM, maxRPM), max(minRPM + 100.0, maxRPM), zero)
        }

        if let maxProfileRPM = fallbackProfiles.map(\.maxRPM).max(), maxProfileRPM > 0 {
            let minProfileRPM = fallbackProfiles.map(\.minRPM).filter { $0 > 0 }.min() ?? fallbackMinRPM(for: topology)
            let zero = topology.isLaptopTopology || fallbackProfiles.contains(where: { $0.minRPM == 0 && $0.maxRPM > 0 })
            return (min(minProfileRPM, maxProfileRPM), max(minProfileRPM + 100.0, maxProfileRPM), zero)
        }

        return (fallbackMinRPM(for: topology), fallbackMaxRPM(for: topology), topology == .singleFanLaptop || topology == .dualFanAsymmetricLaptop)
    }

    private static func fallbackMinRPM(for topology: MacTopology) -> Double {
        switch topology {
        case .fanlessPassive: return 0
        case .compactSingleFanDesktop: return 1000
        case .singleFanLaptop, .dualFanAsymmetricLaptop: return 1800
        case .multiFanWorkstation: return 1100
        }
    }

    private static func fallbackMaxRPM(for topology: MacTopology) -> Double {
        switch topology {
        case .fanlessPassive: return 0
        case .compactSingleFanDesktop: return 4900
        case .singleFanLaptop: return 6200
        case .dualFanAsymmetricLaptop: return 6000
        case .multiFanWorkstation: return 3500
        }
    }

    private static func uniqueProfileID(base: String, existing: [String]) -> String {
        let set = Set(existing)
        if !set.contains(base) {
            return base
        }
        var idx = 2
        while set.contains("\(base)_\(idx)") {
            idx += 1
        }
        return "\(base)_\(idx)"
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}

private extension VaneShareBundle {
    func withTopology(_ topology: MacTopology) -> VaneShareBundle {
        var copy = self
        copy.sourceTopology = topology
        return copy
    }
}
