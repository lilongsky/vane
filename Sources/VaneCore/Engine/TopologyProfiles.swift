import Foundation

// MARK: - Curve Evaluation & Helpers

public extension ThermalCurve {
    /// Evaluates the fan curve at the given temperature (Celsius) using linear interpolation,
    /// clamped cleanly to the curve's endpoint RPM values.
    func evaluate(at tempC: Double) -> Double {
        guard let first = points.first else { return 0 }
        if points.count == 1 || tempC <= first.tempC {
            return first.rpm
        }
        guard let last = points.last, tempC < last.tempC else {
            return points.last?.rpm ?? first.rpm
        }

        for index in 0..<(points.count - 1) {
            let p0 = points[index]
            let p1 = points[index + 1]
            if tempC >= p0.tempC && tempC <= p1.tempC {
                let span = p1.tempC - p0.tempC
                if span <= 0.0001 {
                    return max(p0.rpm, p1.rpm)
                }
                let t = (tempC - p0.tempC) / span
                return p0.rpm + t * (p1.rpm - p0.rpm)
            }
        }
        return last.rpm
    }

    /// Returns a copy of this curve whose RPM values are clamped to `[minRPM, maxRPM]`.
    func clamped(minRPM: Double, maxRPM: Double) -> ThermalCurve {
        let lower = min(minRPM, maxRPM)
        let upper = max(minRPM, maxRPM)
        return ThermalCurve(points: points.map {
            CurvePoint(tempC: $0.tempC, rpm: min(upper, max(lower, $0.rpm)))
        })
    }
}

// MARK: - Schedule Rule Matching & Validation

public extension ScheduleRule {
    /// Returns true if `date` falls within this rule's day filter and minute-of-day window.
    /// Supports overnight wraparound (`startMinute > endMinute`, e.g., `23:30 -> 08:00`).
    func matches(date: Date, calendar: Calendar = .current) -> Bool {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sun, 7 = Sat
        switch days {
        case .all:
            break
        case .weekday:
            guard (2...6).contains(weekday) else { return false }
        case .weekend:
            guard weekday == 1 || weekday == 7 else { return false }
        }

        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let minuteOfDay = hour * 60 + minute
        return matchesMinuteOfDay(minuteOfDay)
    }

    /// Evaluates minute-of-day membership (`0..<1440`), handling overnight wraparound.
    func matchesMinuteOfDay(_ minuteOfDay: Int) -> Bool {
        let start = ((startMinute % 1440) + 1440) % 1440
        let end = ((endMinute % 1440) + 1440) % 1440
        let m = ((minuteOfDay % 1440) + 1440) % 1440

        if start == end {
            return true
        } else if start < end {
            return m >= start && m < end
        } else {
            return m >= start || m < end
        }
    }
}

public struct ScheduleValidationResult: Equatable, Sendable {
    public var hasGaps: Bool
    public var hasOverlaps: Bool
    public var uncoveredMinutesWeekday: Int
    public var uncoveredMinutesWeekend: Int
    public var overlappingMinutesWeekday: Int
    public var overlappingMinutesWeekend: Int

    public var isValid: Bool {
        !hasGaps && !hasOverlaps
    }

    public var summaryZH: String {
        if isValid {
            return "24 小时日程完整无冲突"
        }
        var parts: [String] = []
        if hasGaps {
            parts.append("存在未覆盖时段 (工作日 \(uncoveredMinutesWeekday)m / 周末 \(uncoveredMinutesWeekend)m)")
        }
        if hasOverlaps {
            parts.append("存在重叠时段 (工作日 \(overlappingMinutesWeekday)m / 周末 \(overlappingMinutesWeekend)m)")
        }
        return parts.joined(separator: " · ")
    }

    public var summaryEN: String {
        if isValid {
            return "24h coverage complete with no overlaps"
        }
        var parts: [String] = []
        if hasGaps {
            parts.append("Gaps detected (Weekday \(uncoveredMinutesWeekday)m / Weekend \(uncoveredMinutesWeekend)m)")
        }
        if hasOverlaps {
            parts.append("Overlaps detected (Weekday \(overlappingMinutesWeekday)m / Weekend \(overlappingMinutesWeekend)m)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Topology Profiles & Factory Defaults

public enum TopologyProfiles {
    /// Returns a complete default `VaneConfig` tuned for the detected hardware and fan bounds.
    public static func defaultConfig(for hardware: HardwareIdentity, fans: [FanReading] = []) -> VaneConfig {
        defaultConfig(for: hardware.detectedTopology, fans: fans)
    }

    /// Sanitizes and clamps a decoded or user-edited `VaneConfig`, repointing any dangling schedule `profileID`s.
    public static func sanitizedConfig(
        _ config: VaneConfig,
        fallbackTopology: MacTopology,
        fans: [FanReading] = []
    ) -> VaneConfig {
        let effTopology = config.topologyOverride ?? fallbackTopology
        let defaults = defaultConfig(for: effTopology, fans: fans)
        let fallbackProfile = defaults.profiles.first!

        var out = config
        out.alphaUp = clampFinite(config.alphaUp, min: 0.05, max: 1.0, fallback: defaults.alphaUp)
        out.alphaDown = clampFinite(config.alphaDown, min: 0.02, max: 1.0, fallback: defaults.alphaDown)
        out.deadbandRPM = clampFinite(config.deadbandRPM, min: 0, max: 500, fallback: defaults.deadbandRPM)
        out.keepaliveSec = clampFinite(config.keepaliveSec, min: 5, max: 25, fallback: defaults.keepaliveSec)
        out.batteryQuietOffsetRPM = clampFinite(config.batteryQuietOffsetRPM, min: 0, max: 1500, fallback: defaults.batteryQuietOffsetRPM)

        var s = config.safety
        s.hysteresisC = clampFinite(s.hysteresisC, min: 1.0, max: 15.0, fallback: defaults.safety.hysteresisC)
        s.cpuStartC = clampFinite(s.cpuStartC, min: 65, max: 105, fallback: defaults.safety.cpuStartC)
        s.cpuFullC = clampFinite(s.cpuFullC, min: s.cpuStartC + 1, max: 110, fallback: max(s.cpuStartC + 1, defaults.safety.cpuFullC))
        s.gpuStartC = clampFinite(s.gpuStartC, min: 60, max: 105, fallback: defaults.safety.gpuStartC)
        s.gpuFullC = clampFinite(s.gpuFullC, min: s.gpuStartC + 1, max: 110, fallback: max(s.gpuStartC + 1, defaults.safety.gpuFullC))
        s.pmuStartC = clampFinite(s.pmuStartC, min: 60, max: 115, fallback: defaults.safety.pmuStartC)
        s.batteryMaxC = clampFinite(s.batteryMaxC, min: 32, max: 50, fallback: defaults.safety.batteryMaxC)
        s.skinMaxC = clampFinite(s.skinMaxC, min: 35, max: 60, fallback: defaults.safety.skinMaxC)
        out.safety = s

        let needsSchemaV2Migration = config.schemaVersion < 2
        if needsSchemaV2Migration {
            out.schemaVersion = VaneConfig.currentSchemaVersion
            if s.pmuStartC <= 80.5 {
                out.safety.pmuStartC = defaults.safety.pmuStartC
            }
        }
        let defaultsByID = Dictionary(uniqueKeysWithValues: defaults.profiles.map { ($0.id, $0) })

        let rawProfiles = config.profiles.isEmpty ? defaults.profiles : config.profiles
        out.profiles = rawProfiles.map { p in
            var copy = p
            copy.minRPM = clampFinite(p.minRPM, min: 0, max: 15000, fallback: fallbackProfile.minRPM)
            copy.maxRPM = clampFinite(p.maxRPM, min: copy.minRPM, max: 15000, fallback: max(copy.minRPM, fallbackProfile.maxRPM))
            if effTopology != .fanlessPassive {
                copy.rampUpPerSec = clampFinite(p.rampUpPerSec, min: 10, max: 5000, fallback: fallbackProfile.rampUpPerSec)
                copy.rampDownPerSec = clampFinite(p.rampDownPerSec, min: 10, max: 5000, fallback: fallbackProfile.rampDownPerSec)
            }
            copy.comboThresholdC = clampFinite(p.comboThresholdC, min: 30, max: 100, fallback: fallbackProfile.comboThresholdC)
            copy.comboWeight = clampFinite(p.comboWeight, min: 0, max: 2.0, fallback: fallbackProfile.comboWeight)
            copy.comboMaxBoostC = clampFinite(p.comboMaxBoostC, min: 0, max: 25, fallback: fallbackProfile.comboMaxBoostC)
            copy.derivativeGain = clampFinite(p.derivativeGain, min: 0, max: 10, fallback: fallbackProfile.derivativeGain)
            copy.derivativeMaxBoostC = clampFinite(p.derivativeMaxBoostC, min: 0, max: 25, fallback: fallbackProfile.derivativeMaxBoostC)
            copy.cpuCurve = sanitizeCurve(p.cpuCurve, fallback: fallbackProfile.cpuCurve)
            copy.gpuCurve = sanitizeCurve(p.gpuCurve, fallback: fallbackProfile.gpuCurve)
            if needsSchemaV2Migration,
               let defaultMatch = defaultsByID[p.id],
               (p.pmuCurve.points.last?.tempC ?? 0) <= 82.5 {
                copy.pmuCurve = effTopology == .fanlessPassive || copy.maxRPM <= 0
                    ? defaultMatch.pmuCurve
                    : defaultMatch.pmuCurve.clamped(minRPM: copy.minRPM, maxRPM: copy.maxRPM)
            } else {
                copy.pmuCurve = sanitizeCurve(p.pmuCurve, fallback: fallbackProfile.pmuCurve)
            }
            copy.ssdCurve = sanitizeCurve(p.ssdCurve, fallback: fallbackProfile.ssdCurve)
            return copy
        }

        let validIDs = Set(out.profiles.map(\.id))
        let firstID = out.profiles.first?.id ?? defaults.defaultProfileID
        if !validIDs.contains(out.defaultProfileID) {
            out.defaultProfileID = firstID
        }
        if !validIDs.contains(out.fixedProfileID) {
            out.fixedProfileID = out.defaultProfileID
        }

        out.schedules = config.schedules.map { rule in
            var r = rule
            r.startMinute = ((rule.startMinute % 1440) + 1440) % 1440
            r.endMinute = ((rule.endMinute % 1440) + 1440) % 1440
            if !validIDs.contains(rule.profileID) {
                r.profileID = out.defaultProfileID
            }
            return r
        }

        return out
    }

    private static func clampFinite(_ value: Double, min lower: Double, max upper: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(upper, Swift.max(lower, value))
    }

    private static func sanitizeCurve(_ curve: ThermalCurve, fallback: ThermalCurve) -> ThermalCurve {
        let validPoints = curve.points.filter { $0.tempC.isFinite && $0.rpm.isFinite }.map {
            CurvePoint(tempC: Swift.min(125, Swift.max(0, $0.tempC)), rpm: Swift.min(15000, Swift.max(0, $0.rpm)))
        }
        return validPoints.isEmpty ? fallback : ThermalCurve(points: validPoints)
    }

    /// Returns a complete default `VaneConfig` tuned for a specific `MacTopology` and optional fan bounds.
    public static func defaultConfig(for topology: MacTopology, fans: [FanReading] = []) -> VaneConfig {
        let profiles = defaultProfiles(for: topology, fans: fans)
        let schedules = defaultSchedules(for: topology)
        let safety = defaultSafetyConfig(for: topology)
        let (alphaUp, alphaDown) = defaultAlpha(for: topology)
        let defaultID = profiles.first?.id ?? "day_balanced"

        return VaneConfig(
            schemaVersion: VaneConfig.currentSchemaVersion,
            enabled: true,
            controlMode: topology == .fanlessPassive ? .appleAutomatic : .smartSchedule,
            fixedProfileID: defaultID,
            topologyOverride: nil,
            languageCode: "auto",
            menuBarStyle: topology == .fanlessPassive ? .tempOnly : .tempAndRPM,
            launchAtLogin: false,
            alphaUp: alphaUp,
            alphaDown: alphaDown,
            deadbandRPM: topology == .multiFanWorkstation ? 20 : 25,
            keepaliveSec: 15,
            batteryQuietOffsetRPM: topology.isLaptopTopology ? 250 : 0,
            safety: safety,
            defaultProfileID: defaultID,
            profiles: profiles,
            schedules: schedules
        )
    }

    /// Returns tuned `SafetyConfig` defaults for the given topology.
    public static func defaultSafetyConfig(for topology: MacTopology) -> SafetyConfig {
        switch topology {
        case .fanlessPassive:
            return SafetyConfig(
                cpuStartC: 90, cpuFullC: 100,
                gpuStartC: 86, gpuFullC: 96,
                pmuStartC: 92,
                batteryMaxC: 39, skinMaxC: 45, hysteresisC: 5.0
            )
        case .compactSingleFanDesktop:
            return SafetyConfig(
                cpuStartC: 88, cpuFullC: 96,
                gpuStartC: 84, gpuFullC: 92,
                pmuStartC: 90,
                batteryMaxC: 45, skinMaxC: 50, hysteresisC: 5.0
            )
        case .singleFanLaptop, .dualFanAsymmetricLaptop:
            return SafetyConfig(
                cpuStartC: 88, cpuFullC: 96,
                gpuStartC: 84, gpuFullC: 92,
                pmuStartC: 88,
                batteryMaxC: 38, skinMaxC: 44, hysteresisC: 5.0
            )
        case .multiFanWorkstation:
            return SafetyConfig(
                cpuStartC: 86, cpuFullC: 95,
                gpuStartC: 82, gpuFullC: 90,
                pmuStartC: 88,
                batteryMaxC: 45, skinMaxC: 48, hysteresisC: 5.0
            )
        }
    }

    /// Returns default `(alphaUp, alphaDown)` EWMA coefficients for the given topology.
    public static func defaultAlpha(for topology: MacTopology) -> (up: Double, down: Double) {
        switch topology {
        case .fanlessPassive:
            return (0.30, 0.15)
        case .compactSingleFanDesktop:
            return (0.45, 0.12)
        case .singleFanLaptop:
            return (0.42, 0.12)
        case .dualFanAsymmetricLaptop:
            return (0.45, 0.12)
        case .multiFanWorkstation:
            return (0.28, 0.08)
        }
    }

    /// Returns the default 24h schedule rules (`08:00-21:30`, `21:30-23:30`, `23:30-08:00` weekday + weekend).
    public static func defaultSchedules(for topology: MacTopology) -> [ScheduleRule] {
        [
            ScheduleRule(
                id: "weekday_day",
                startMinute: 8 * 60,       // 08:00
                endMinute: 21 * 60 + 30,   // 21:30
                days: .weekday,
                profileID: "day_balanced"
            ),
            ScheduleRule(
                id: "weekday_evening",
                startMinute: 21 * 60 + 30, // 21:30
                endMinute: 23 * 60 + 30,   // 23:30
                days: .weekday,
                profileID: "evening_quiet"
            ),
            ScheduleRule(
                id: "weekday_night",
                startMinute: 23 * 60 + 30, // 23:30 (overnight wraparound)
                endMinute: 8 * 60,         // 08:00
                days: .weekday,
                profileID: "night_silent"
            ),
            ScheduleRule(
                id: "weekend_day",
                startMinute: 10 * 60,      // 10:00
                endMinute: 21 * 60 + 30,   // 21:30
                days: .weekend,
                profileID: "day_balanced"
            ),
            ScheduleRule(
                id: "weekend_evening",
                startMinute: 21 * 60 + 30, // 21:30
                endMinute: 23 * 60 + 30,   // 23:30
                days: .weekend,
                profileID: "evening_quiet"
            ),
            ScheduleRule(
                id: "weekend_night",
                startMinute: 23 * 60 + 30, // 23:30 (overnight wraparound)
                endMinute: 10 * 60,        // 10:00
                days: .weekend,
                profileID: "night_silent"
            )
        ]
    }

    /// Validates a set of `ScheduleRule`s across 1440 minutes for both Weekday and Weekend.
    public static func validateSchedules(_ rules: [ScheduleRule]) -> ScheduleValidationResult {
        var weekdayCounts = [Int](repeating: 0, count: 1440)
        var weekendCounts = [Int](repeating: 0, count: 1440)

        for rule in rules {
            for minute in 0..<1440 where rule.matchesMinuteOfDay(minute) {
                switch rule.days {
                case .all:
                    weekdayCounts[minute] += 1
                    weekendCounts[minute] += 1
                case .weekday:
                    weekdayCounts[minute] += 1
                case .weekend:
                    weekendCounts[minute] += 1
                }
            }
        }

        let uncoveredWeekday = weekdayCounts.filter { $0 == 0 }.count
        let uncoveredWeekend = weekendCounts.filter { $0 == 0 }.count
        let overlapWeekday = weekdayCounts.filter { $0 > 1 }.count
        let overlapWeekend = weekendCounts.filter { $0 > 1 }.count

        return ScheduleValidationResult(
            hasGaps: uncoveredWeekday > 0 || uncoveredWeekend > 0,
            hasOverlaps: overlapWeekday > 0 || overlapWeekend > 0,
            uncoveredMinutesWeekday: uncoveredWeekday,
            uncoveredMinutesWeekend: uncoveredWeekend,
            overlappingMinutesWeekday: overlapWeekday,
            overlappingMinutesWeekend: overlapWeekend
        )
    }

    /// Resolves the matching `ScheduleRule` for `date`, preferring specific `.weekday`/`.weekend` rules over `.all`.
    public static func matchingScheduleRule(
        in schedules: [ScheduleRule],
        at date: Date,
        calendar: Calendar = .current
    ) -> ScheduleRule? {
        if let specific = schedules.first(where: { $0.days != .all && $0.matches(date: date, calendar: calendar) }) {
            return specific
        }
        return schedules.first(where: { $0.days == .all && $0.matches(date: date, calendar: calendar) })
    }

    /// Returns tuned default profiles (`day_balanced`, `evening_quiet`, `night_silent`, `performance`)
    /// scaled to the actual hardware fan `[minRPM, maxRPM]` bounds when provided.
    public static func defaultProfiles(for topology: MacTopology, fans: [FanReading] = []) -> [FanProfile] {
        switch topology {
        case .compactSingleFanDesktop:
            return compactSingleFanDesktopProfiles(fans: fans)
        case .singleFanLaptop:
            return singleFanLaptopProfiles(fans: fans)
        case .dualFanAsymmetricLaptop:
            return dualFanAsymmetricLaptopProfiles(fans: fans)
        case .multiFanWorkstation:
            return multiFanWorkstationProfiles(fans: fans)
        case .fanlessPassive:
            return fanlessPassiveProfiles()
        }
    }

    // MARK: - Hardware Fan Bounds Scaling

    private static func resolveBounds(fans: [FanReading], fallbackMin: Double, fallbackMax: Double) -> (minRPM: Double, maxRPM: Double) {
        let validFans = fans.filter { $0.isValid && $0.maxRPM > 0 }
        guard !validFans.isEmpty else {
            return (fallbackMin, fallbackMax)
        }
        let nonZeroMins = validFans.map { $0.supportsZeroRPM ? max($0.minRunningRPM, $0.minRPM) : $0.minRPM }.filter { $0 > 0 }
        let hwMin = nonZeroMins.max() ?? fallbackMin
        let hwMax = validFans.map(\.maxRPM).max() ?? fallbackMax
        return (min(hwMin, hwMax), max(hwMin + 100, hwMax))
    }

    /// Maps normalized `[0, 1]` curve stops onto `[minRPM, maxRPM]`.
    private static func makeCurve(_ stops: [(tempC: Double, frac: Double)], minRPM: Double, maxRPM: Double) -> ThermalCurve {
        let span = max(0, maxRPM - minRPM)
        return ThermalCurve(points: stops.map {
            let rpm = (minRPM + $0.frac * span).rounded()
            return CurvePoint(tempC: $0.tempC, rpm: rpm)
        })
    }

    /// Maps explicit zero-RPM-capable curve stops where `frac <= 0` stays `0` RPM and `frac > 0` maps `[minRPM, maxRPM]`.
    private static func makeZeroRPMCurve(_ stops: [(tempC: Double, frac: Double?)], minRPM: Double, maxRPM: Double) -> ThermalCurve {
        let span = max(0, maxRPM - minRPM)
        return ThermalCurve(points: stops.map {
            if let frac = $0.frac {
                let rpm = (minRPM + min(1.0, max(0.0, frac)) * span).rounded()
                return CurvePoint(tempC: $0.tempC, rpm: rpm)
            } else {
                return CurvePoint(tempC: $0.tempC, rpm: 0)
            }
        })
    }

    // MARK: - 1. Compact Single-Fan Desktop (Mac mini M1-M6, 24" iMac)

    private static func compactSingleFanDesktopProfiles(fans: [FanReading]) -> [FanProfile] {
        let (hwMin, hwMax) = resolveBounds(fans: fans, fallbackMin: 1000, fallbackMax: 4900)
        let eveningMax = min(hwMax, max(hwMin + 600, 2800))
        let nightMax = min(hwMax, max(hwMin + 400, 2100))
        let perfMin = min(hwMax, max(hwMin, 1500))

        let day = FanProfile(
            id: "day_balanced",
            displayNameZH: "白天均衡",
            displayNameEN: "Day Balanced",
            descriptionZH: "热点优先与 3 秒温升前馈，兼顾低噪巡航与瞬间爆发散热",
            descriptionEN: "Hotspot-first curve with 3s derivative feedforward for quiet cruise and burst cooling",
            minRPM: hwMin,
            maxRPM: hwMax,
            rampUpPerSec: 180,
            rampDownPerSec: 45,
            comboThresholdC: 58,
            comboWeight: 0.35,
            comboMaxBoostC: 8,
            derivativeGain: 1.8,
            derivativeMaxBoostC: 10,
            cpuCurve: makeCurve([(40, 0.00), (54, 0.05), (65, 0.22), (75, 0.50), (85, 0.82), (92, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(38, 0.00), (52, 0.05), (64, 0.24), (74, 0.54), (84, 0.88), (90, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(48, 0.00), (64, 0.08), (75, 0.32), (84, 0.70), (92, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(38, 0.00), (50, 0.08), (60, 0.32), (70, 0.70), (78, 1.00)], minRPM: hwMin, maxRPM: hwMax)
        )

        let evening = FanProfile(
            id: "evening_quiet",
            displayNameZH: "傍晚低噪",
            displayNameEN: "Evening Quiet",
            descriptionZH: "限制中低转速上限，保持夜间桌面工作平静温顺",
            descriptionEN: "Capped acoustic ceiling for calm evening desk work",
            minRPM: hwMin,
            maxRPM: eveningMax,
            rampUpPerSec: 110,
            rampDownPerSec: 30,
            comboThresholdC: 62,
            comboWeight: 0.30,
            comboMaxBoostC: 6,
            derivativeGain: 1.4,
            derivativeMaxBoostC: 8,
            cpuCurve: makeCurve([(42, 0.00), (58, 0.06), (68, 0.28), (78, 0.62), (86, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            gpuCurve: makeCurve([(40, 0.00), (56, 0.06), (66, 0.30), (76, 0.65), (84, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            pmuCurve: makeCurve([(50, 0.00), (68, 0.10), (78, 0.45), (88, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            ssdCurve: makeCurve([(40, 0.00), (54, 0.12), (64, 0.45), (74, 1.00)], minRPM: hwMin, maxRPM: eveningMax)
        )

        let night = FanProfile(
            id: "night_silent",
            displayNameZH: "深夜静音",
            displayNameEN: "Night Silent",
            descriptionZH: "超低转速静默待机，仅在触及安全温度阈值时解除限制",
            descriptionEN: "Whisper-quiet acoustic ceiling unless hardware safety threshold triggers",
            minRPM: hwMin,
            maxRPM: nightMax,
            rampUpPerSec: 75,
            rampDownPerSec: 25,
            comboThresholdC: 65,
            comboWeight: 0.25,
            comboMaxBoostC: 5,
            derivativeGain: 1.0,
            derivativeMaxBoostC: 6,
            cpuCurve: makeCurve([(45, 0.00), (62, 0.08), (72, 0.35), (82, 0.78), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            gpuCurve: makeCurve([(42, 0.00), (60, 0.08), (70, 0.38), (80, 0.80), (86, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            pmuCurve: makeCurve([(52, 0.00), (70, 0.12), (80, 0.52), (90, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            ssdCurve: makeCurve([(42, 0.00), (56, 0.15), (66, 0.55), (74, 1.00)], minRPM: hwMin, maxRPM: nightMax)
        )

        let performance = FanProfile(
            id: "performance",
            displayNameZH: "满血性能",
            displayNameEN: "Performance",
            descriptionZH: "提高基础风量并激进前馈响应，最大化持续编译/渲染/AI 吞吐",
            descriptionEN: "Elevated airflow floor with aggressive thermal ramp for sustained workloads",
            minRPM: perfMin,
            maxRPM: hwMax,
            rampUpPerSec: 350,
            rampDownPerSec: 60,
            comboThresholdC: 52,
            comboWeight: 0.45,
            comboMaxBoostC: 10,
            derivativeGain: 2.2,
            derivativeMaxBoostC: 12,
            cpuCurve: makeCurve([(36, 0.00), (48, 0.14), (60, 0.38), (72, 0.68), (82, 0.94), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(35, 0.00), (46, 0.16), (58, 0.40), (70, 0.72), (80, 0.95), (86, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(44, 0.00), (58, 0.16), (70, 0.46), (82, 0.84), (90, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(36, 0.00), (48, 0.18), (58, 0.48), (68, 0.85), (76, 1.00)], minRPM: perfMin, maxRPM: hwMax)
        )

        return [day, evening, night, performance]
    }

    // MARK: - 2. Single-Fan Laptop (MacBook Pro 0-RPM Capable)

    private static func singleFanLaptopProfiles(fans: [FanReading]) -> [FanProfile] {
        let (hwMin, hwMax) = resolveBounds(fans: fans, fallbackMin: 1800, fallbackMax: 6200)
        let eveningMax = min(hwMax, max(hwMin + 600, 3600))
        let nightMax = min(hwMax, max(hwMin + 400, 2600))
        let perfMin = min(hwMax, max(hwMin, 2100))

        let day = FanProfile(
            id: "day_balanced",
            displayNameZH: "白天均衡",
            displayNameEN: "Day Balanced",
            descriptionZH: "轻载保持 0-RPM 绝对静音，负载升高平稳跨过机械启转区",
            descriptionEN: "0-RPM acoustic hold at light load with smooth spin-up hysteresis",
            minRPM: 0,
            maxRPM: hwMax,
            rampUpPerSec: 220,
            rampDownPerSec: 60,
            comboThresholdC: 58,
            comboWeight: 0.35,
            comboMaxBoostC: 8,
            derivativeGain: 1.7,
            derivativeMaxBoostC: 10,
            cpuCurve: makeZeroRPMCurve([(40, nil), (53, nil), (56, 0.05), (68, 0.32), (78, 0.65), (88, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            gpuCurve: makeZeroRPMCurve([(38, nil), (52, nil), (55, 0.05), (67, 0.35), (77, 0.70), (86, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            pmuCurve: makeZeroRPMCurve([(48, nil), (62, nil), (66, 0.08), (76, 0.42), (88, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            ssdCurve: makeZeroRPMCurve([(38, nil), (52, nil), (56, 0.10), (65, 0.45), (75, 1.00)], minRPM: hwMin, maxRPM: hwMax)
        )

        let evening = FanProfile(
            id: "evening_quiet",
            displayNameZH: "傍晚低噪",
            displayNameEN: "Evening Quiet",
            descriptionZH: "延长 0-RPM 静音区间并限制高转噪声，兼顾膝上表面温度",
            descriptionEN: "Extended 0-RPM window with quiet spin cap and skin protection",
            minRPM: 0,
            maxRPM: eveningMax,
            rampUpPerSec: 150,
            rampDownPerSec: 45,
            comboThresholdC: 62,
            comboWeight: 0.30,
            comboMaxBoostC: 6,
            derivativeGain: 1.4,
            derivativeMaxBoostC: 8,
            cpuCurve: makeZeroRPMCurve([(42, nil), (58, nil), (61, 0.05), (72, 0.38), (82, 0.80), (88, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            gpuCurve: makeZeroRPMCurve([(40, nil), (56, nil), (59, 0.05), (70, 0.40), (80, 0.82), (86, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            pmuCurve: makeZeroRPMCurve([(50, nil), (66, nil), (70, 0.10), (80, 0.52), (88, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            ssdCurve: makeZeroRPMCurve([(40, nil), (54, nil), (58, 0.12), (68, 0.55), (76, 1.00)], minRPM: hwMin, maxRPM: eveningMax)
        )

        let night = FanProfile(
            id: "night_silent",
            displayNameZH: "深夜静音",
            displayNameEN: "Night Silent",
            descriptionZH: "优先 0-RPM 停转与超低微风速，保护电池与掌托凉爽",
            descriptionEN: "Maximized 0-RPM hold and ultra-low spin ceiling for night use",
            minRPM: 0,
            maxRPM: nightMax,
            rampUpPerSec: 100,
            rampDownPerSec: 35,
            comboThresholdC: 65,
            comboWeight: 0.25,
            comboMaxBoostC: 5,
            derivativeGain: 1.0,
            derivativeMaxBoostC: 6,
            cpuCurve: makeZeroRPMCurve([(45, nil), (63, nil), (66, 0.05), (75, 0.45), (84, 0.85), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            gpuCurve: makeZeroRPMCurve([(42, nil), (60, nil), (64, 0.05), (74, 0.48), (82, 0.85), (86, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            pmuCurve: makeZeroRPMCurve([(52, nil), (68, nil), (72, 0.12), (81, 0.56), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            ssdCurve: makeZeroRPMCurve([(42, nil), (56, nil), (60, 0.15), (68, 0.60), (75, 1.00)], minRPM: hwMin, maxRPM: nightMax)
        )

        let performance = FanProfile(
            id: "performance",
            displayNameZH: "满血性能",
            displayNameEN: "Performance",
            descriptionZH: "取消停转等待，持续主动吹风压制笔记本高功耗热积聚",
            descriptionEN: "Active baseline cooling with fast ramp for sustained mobile compute",
            minRPM: perfMin,
            maxRPM: hwMax,
            rampUpPerSec: 400,
            rampDownPerSec: 75,
            comboThresholdC: 52,
            comboWeight: 0.45,
            comboMaxBoostC: 10,
            derivativeGain: 2.2,
            derivativeMaxBoostC: 12,
            cpuCurve: makeCurve([(36, 0.00), (50, 0.16), (62, 0.42), (74, 0.72), (84, 0.96), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(35, 0.00), (48, 0.18), (60, 0.44), (72, 0.75), (82, 0.96), (86, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(44, 0.00), (58, 0.18), (70, 0.48), (80, 0.86), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(36, 0.00), (48, 0.20), (58, 0.50), (68, 0.88), (76, 1.00)], minRPM: perfMin, maxRPM: hwMax)
        )

        return [day, evening, night, performance]
    }

    // MARK: - 3. Dual-Fan Asymmetric Laptop (14"/16" MBP Pro/Max & Intel Dual-Fan)

    private static func dualFanAsymmetricLaptopProfiles(fans: [FanReading]) -> [FanProfile] {
        let (hwMin, hwMax) = resolveBounds(fans: fans, fallbackMin: 1800, fallbackMax: 6000)
        let eveningMax = min(hwMax, max(hwMin + 600, 3500))
        let nightMax = min(hwMax, max(hwMin + 400, 2500))
        let perfMin = min(hwMax, max(hwMin, 2000))

        let day = FanProfile(
            id: "day_balanced",
            displayNameZH: "白天均衡",
            displayNameEN: "Day Balanced",
            descriptionZH: "左右风道独立按 CPU/GPU 域驱动并 80% 均热耦合，限幅 12% 消除拍频嗡鸣",
            descriptionEN: "Per-domain left/right curves with 80% vapor-chamber coupling and 12% beat-frequency clamp",
            minRPM: 0,
            maxRPM: hwMax,
            rampUpPerSec: 220,
            rampDownPerSec: 55,
            comboThresholdC: 57,
            comboWeight: 0.35,
            comboMaxBoostC: 8,
            derivativeGain: 1.8,
            derivativeMaxBoostC: 10,
            cpuCurve: makeZeroRPMCurve([(40, nil), (53, nil), (56, 0.05), (67, 0.30), (77, 0.62), (88, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            gpuCurve: makeZeroRPMCurve([(38, nil), (51, nil), (55, 0.06), (66, 0.34), (76, 0.68), (85, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            pmuCurve: makeZeroRPMCurve([(48, nil), (62, nil), (66, 0.08), (76, 0.42), (88, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            ssdCurve: makeZeroRPMCurve([(38, nil), (52, nil), (56, 0.12), (66, 0.48), (75, 1.00)], minRPM: hwMin, maxRPM: hwMax)
        )

        let evening = FanProfile(
            id: "evening_quiet",
            displayNameZH: "傍晚低噪",
            displayNameEN: "Evening Quiet",
            descriptionZH: "双风扇同步抑噪模式，平滑均热且维持电池与腕托清凉",
            descriptionEN: "Synchronized quiet dual-fan envelope with battery/palm-rest headroom",
            minRPM: 0,
            maxRPM: eveningMax,
            rampUpPerSec: 140,
            rampDownPerSec: 40,
            comboThresholdC: 61,
            comboWeight: 0.30,
            comboMaxBoostC: 6,
            derivativeGain: 1.4,
            derivativeMaxBoostC: 8,
            cpuCurve: makeZeroRPMCurve([(42, nil), (58, nil), (61, 0.05), (72, 0.38), (82, 0.80), (88, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            gpuCurve: makeZeroRPMCurve([(40, nil), (56, nil), (59, 0.06), (70, 0.42), (80, 0.82), (86, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            pmuCurve: makeZeroRPMCurve([(50, nil), (66, nil), (70, 0.10), (80, 0.52), (88, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            ssdCurve: makeZeroRPMCurve([(40, nil), (54, nil), (58, 0.14), (68, 0.55), (76, 1.00)], minRPM: hwMin, maxRPM: eveningMax)
        )

        let night = FanProfile(
            id: "night_silent",
            displayNameZH: "深夜静音",
            displayNameEN: "Night Silent",
            descriptionZH: "轻载 0-RPM 停转，启转后严格锁低转速差避免夜间高频共振",
            descriptionEN: "0-RPM idle with tight dual-fan span matching for silent night operation",
            minRPM: 0,
            maxRPM: nightMax,
            rampUpPerSec: 95,
            rampDownPerSec: 30,
            comboThresholdC: 64,
            comboWeight: 0.25,
            comboMaxBoostC: 5,
            derivativeGain: 1.0,
            derivativeMaxBoostC: 6,
            cpuCurve: makeZeroRPMCurve([(44, nil), (62, nil), (65, 0.05), (75, 0.45), (84, 0.85), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            gpuCurve: makeZeroRPMCurve([(42, nil), (60, nil), (63, 0.05), (73, 0.48), (82, 0.85), (86, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            pmuCurve: makeZeroRPMCurve([(52, nil), (68, nil), (72, 0.12), (81, 0.56), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            ssdCurve: makeZeroRPMCurve([(42, nil), (56, nil), (60, 0.15), (68, 0.58), (75, 1.00)], minRPM: hwMin, maxRPM: nightMax)
        )

        let performance = FanProfile(
            id: "performance",
            displayNameZH: "满血性能",
            displayNameEN: "Performance",
            descriptionZH: "双鼓风机全速协同散热，适合 Max/Ultra GPU 渲染与长时间重编译",
            descriptionEN: "Full dual-blower cooling coordination for sustained Pro/Max GPU & CPU loads",
            minRPM: perfMin,
            maxRPM: hwMax,
            rampUpPerSec: 400,
            rampDownPerSec: 70,
            comboThresholdC: 52,
            comboWeight: 0.45,
            comboMaxBoostC: 10,
            derivativeGain: 2.2,
            derivativeMaxBoostC: 12,
            cpuCurve: makeCurve([(36, 0.00), (49, 0.16), (61, 0.42), (73, 0.72), (83, 0.96), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(35, 0.00), (47, 0.18), (59, 0.46), (71, 0.76), (81, 0.96), (85, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(44, 0.00), (58, 0.18), (70, 0.48), (80, 0.86), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(36, 0.00), (48, 0.20), (58, 0.50), (68, 0.88), (76, 1.00)], minRPM: perfMin, maxRPM: hwMax)
        )

        return [day, evening, night, performance]
    }

    // MARK: - 4. Multi-Fan Workstation (Mac Studio / iMac Pro / Mac Pro)

    private static func multiFanWorkstationProfiles(fans: [FanReading]) -> [FanProfile] {
        let (hwMin, hwMax) = resolveBounds(fans: fans, fallbackMin: 1100, fallbackMax: 3500)
        let eveningMax = min(hwMax, max(hwMin + 400, 2000))
        let nightMax = min(hwMax, max(hwMin + 250, 1600))
        let perfMin = min(hwMax, max(hwMin, 1450))

        let day = FanProfile(
            id: "day_balanced",
            displayNameZH: "白天均衡",
            displayNameEN: "Day Balanced",
            descriptionZH: "高热容平滑滤波与连续安静桌面基线，消除多风扇音调起伏",
            descriptionEN: "High thermal-mass smoothing and steady quiet tabletop baseline across blowers",
            minRPM: hwMin,
            maxRPM: hwMax,
            rampUpPerSec: 120,
            rampDownPerSec: 30,
            comboThresholdC: 56,
            comboWeight: 0.35,
            comboMaxBoostC: 7,
            derivativeGain: 1.3,
            derivativeMaxBoostC: 8,
            cpuCurve: makeCurve([(38, 0.00), (54, 0.06), (66, 0.25), (76, 0.55), (84, 0.85), (90, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(36, 0.00), (52, 0.06), (64, 0.28), (74, 0.58), (82, 0.88), (88, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(46, 0.00), (62, 0.08), (74, 0.36), (83, 0.74), (90, 1.00)], minRPM: hwMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(38, 0.00), (50, 0.10), (60, 0.38), (70, 0.78), (78, 1.00)], minRPM: hwMin, maxRPM: hwMax)
        )

        let evening = FanProfile(
            id: "evening_quiet",
            displayNameZH: "傍晚低噪",
            displayNameEN: "Evening Quiet",
            descriptionZH: "稳态桌面工作室低噪档位，平缓应对间歇负载",
            descriptionEN: "Low-acoustic studio workstation profile for steady evening use",
            minRPM: hwMin,
            maxRPM: eveningMax,
            rampUpPerSec: 80,
            rampDownPerSec: 22,
            comboThresholdC: 60,
            comboWeight: 0.28,
            comboMaxBoostC: 6,
            derivativeGain: 1.0,
            derivativeMaxBoostC: 6,
            cpuCurve: makeCurve([(40, 0.00), (58, 0.08), (68, 0.30), (78, 0.68), (86, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            gpuCurve: makeCurve([(38, 0.00), (56, 0.08), (66, 0.32), (76, 0.70), (84, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            pmuCurve: makeCurve([(48, 0.00), (66, 0.12), (76, 0.46), (86, 1.00)], minRPM: hwMin, maxRPM: eveningMax),
            ssdCurve: makeCurve([(40, 0.00), (52, 0.14), (62, 0.48), (72, 1.00)], minRPM: hwMin, maxRPM: eveningMax)
        )

        let night = FanProfile(
            id: "night_silent",
            displayNameZH: "深夜静音",
            displayNameEN: "Night Silent",
            descriptionZH: "锁定超低风道巡航，大热容机箱静默吸热",
            descriptionEN: "Minimal audible airflow utilizing chassis thermal capacitance overnight",
            minRPM: hwMin,
            maxRPM: nightMax,
            rampUpPerSec: 55,
            rampDownPerSec: 18,
            comboThresholdC: 64,
            comboWeight: 0.22,
            comboMaxBoostC: 5,
            derivativeGain: 0.8,
            derivativeMaxBoostC: 5,
            cpuCurve: makeCurve([(42, 0.00), (62, 0.10), (72, 0.38), (82, 0.80), (86, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            gpuCurve: makeCurve([(40, 0.00), (60, 0.10), (70, 0.40), (80, 0.82), (84, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            pmuCurve: makeCurve([(50, 0.00), (68, 0.14), (78, 0.52), (88, 1.00)], minRPM: hwMin, maxRPM: nightMax),
            ssdCurve: makeCurve([(42, 0.00), (54, 0.15), (64, 0.55), (72, 1.00)], minRPM: hwMin, maxRPM: nightMax)
        )

        let performance = FanProfile(
            id: "performance",
            displayNameZH: "满血性能",
            displayNameEN: "Performance",
            descriptionZH: "高风压多风扇协同全速排热，面向持续 AI 推理与渲染农场",
            descriptionEN: "High-airflow multi-blower tracking for continuous AI & workstation compute",
            minRPM: perfMin,
            maxRPM: hwMax,
            rampUpPerSec: 220,
            rampDownPerSec: 45,
            comboThresholdC: 50,
            comboWeight: 0.42,
            comboMaxBoostC: 9,
            derivativeGain: 1.8,
            derivativeMaxBoostC: 10,
            cpuCurve: makeCurve([(35, 0.00), (48, 0.18), (60, 0.44), (72, 0.74), (80, 0.95), (86, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            gpuCurve: makeCurve([(34, 0.00), (46, 0.20), (58, 0.48), (70, 0.78), (78, 0.96), (84, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            pmuCurve: makeCurve([(42, 0.00), (56, 0.20), (68, 0.50), (79, 0.86), (88, 1.00)], minRPM: perfMin, maxRPM: hwMax),
            ssdCurve: makeCurve([(36, 0.00), (48, 0.22), (58, 0.54), (68, 0.88), (75, 1.00)], minRPM: perfMin, maxRPM: hwMax)
        )

        return [day, evening, night, performance]
    }

    // MARK: - 5. Fanless Passive (MacBook Air)

    private static func fanlessPassiveProfiles() -> [FanProfile] {
        let zeroCurve = ThermalCurve(points: [CurvePoint(tempC: 35, rpm: 0), CurvePoint(tempC: 95, rpm: 0)])
        return [
            FanProfile(
                id: "day_balanced",
                displayNameZH: "被动监测",
                displayNameEN: "Passive Monitor",
                descriptionZH: "无风扇机身热裕量与热饱和实时评估，不写入任何风扇控制命令",
                descriptionEN: "Passive thermal headroom & soak estimation with zero fan write commands",
                minRPM: 0,
                maxRPM: 0,
                rampUpPerSec: 0,
                rampDownPerSec: 0,
                comboThresholdC: 60,
                comboWeight: 0.30,
                comboMaxBoostC: 6,
                derivativeGain: 1.2,
                derivativeMaxBoostC: 8,
                cpuCurve: zeroCurve,
                gpuCurve: zeroCurve,
                pmuCurve: zeroCurve,
                ssdCurve: zeroCurve
            )
        ]
    }
}

public extension MacTopology {
    var isLaptopTopology: Bool {
        switch self {
        case .fanlessPassive, .singleFanLaptop, .dualFanAsymmetricLaptop:
            return true
        case .compactSingleFanDesktop, .multiFanWorkstation:
            return false
        }
    }
}
