import Foundation
import VaneCore

enum AppLocale: String, Sendable {
    case zhHans = "zh-Hans"
    case en = "en"

    static func resolve(languageCode: String) -> AppLocale {
        switch languageCode {
        case "zh-Hans", "zh", "zh_CN":
            return .zhHans
        case "en":
            return .en
        default:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.hasPrefix("zh") ? .zhHans : .en
        }
    }
}

enum L10n {
    static func text(_ languageCode: String, zh: String, en: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? zh : en
    }

    static func topologyName(_ topology: MacTopology, languageCode: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? topology.displayNameZH : topology.displayNameEN
    }

    static func topologyShortName(_ topology: MacTopology, languageCode: String) -> String {
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        switch topology {
        case .fanlessPassive:
            return isZH ? "无风扇被动" : "Passive"
        case .compactSingleFanDesktop:
            return isZH ? "紧凑单风扇" : "Single-Fan Desktop"
        case .singleFanLaptop:
            return isZH ? "单风扇笔记本" : "Single-Fan Laptop"
        case .dualFanAsymmetricLaptop:
            return isZH ? "双风扇笔记本" : "Dual-Fan Laptop"
        case .multiFanWorkstation:
            return isZH ? "多风扇工作站" : "Workstation"
        }
    }

    static func domainName(_ domain: ThermalDomain, languageCode: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? domain.displayNameZH : domain.displayNameEN
    }

    static func profileName(_ profile: FanProfile, languageCode: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? profile.displayNameZH : profile.displayNameEN
    }

    static func profileDescription(_ profile: FanProfile, languageCode: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? profile.descriptionZH : profile.descriptionEN
    }

    static func decisionProfileName(_ decision: ControlDecision, languageCode: String) -> String {
        AppLocale.resolve(languageCode: languageCode) == .zhHans ? decision.activeProfileNameZH : decision.activeProfileNameEN
    }

    static func reasonLabel(_ reason: String, languageCode: String) -> String {
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        switch reason {
        case "schedule": return isZH ? "智能分时段" : "Smart Schedule"
        case "override": return isZH ? "临时档位" : "Timed Override"
        case "override_fixed": return isZH ? "固定转速" : "Fixed RPM"
        case "apple_auto": return isZH ? "苹果自动" : "Apple Auto"
        case "auto_fallback_invalid_telemetry": return isZH ? "传感器异常回退" : "Fallback Auto"
        case "wake_settling": return isZH ? "唤醒稳定中" : "Wake Settling"
        case "passive": return isZH ? "被动散热" : "Passive"
        case "fixed_profile": return isZH ? "固定档位" : "Fixed Profile"
        default: return isZH ? "默认策略" : "Default"
        }
    }

    static func driverLabel(_ driver: String, languageCode: String) -> String {
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        switch driver {
        case "cpu": return "CPU"
        case "gpu": return "GPU"
        case "pmu": return "PMU"
        case "ssd": return "SSD"
        case "safety": return isZH ? "安全阈值" : "Safety Limit"
        case "fixed": return isZH ? "手动定速" : "Fixed RPM"
        case "auto": return isZH ? "系统接管" : "Apple Auto"
        case "passive": return isZH ? "被动监控" : "Passive"
        default: return driver.uppercased()
        }
    }

    static func dayFilterName(_ filter: DayFilter, languageCode: String) -> String {
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        switch filter {
        case .all: return isZH ? "每天" : "Every Day"
        case .weekday: return isZH ? "工作日" : "Weekdays"
        case .weekend: return isZH ? "周末" : "Weekends"
        }
    }

    static func fanDisplayName(_ rawLabel: String, index: Int, languageCode: String) -> String {
        guard AppLocale.resolve(languageCode: languageCode) == .zhHans else {
            return rawLabel
        }
        switch rawLabel.lowercased() {
        case "system fan", "main blower":
            return "主散热风扇"
        case "left fan":
            return "左侧风扇"
        case "right fan":
            return "右侧风扇"
        case "exhaust", "exhaust fan":
            return "排风风扇"
        default:
            if rawLabel.lowercased().hasPrefix("fan ") {
                return "风扇 \(index + 1)"
            }
            return rawLabel
        }
    }

    static func powerLabel(_ power: PowerSourceKind, lowPower: Bool, languageCode: String) -> String {
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        let base: String
        switch power {
        case .ac: base = isZH ? "交流供电" : "AC Power"
        case .battery: base = isZH ? "电池供电" : "Battery"
        case .unknown: base = isZH ? "未知供电" : "Power"
        }
        if lowPower {
            return isZH ? "\(base) · 低电量模式" : "\(base) · Low Power"
        }
        return base
    }

    static func formatTemp(_ celsius: Double) -> String {
        guard celsius.isFinite, celsius > -50, celsius < 200 else { return "--°C" }
        return String(format: "%.1f°C", celsius)
    }

    static func formatShortTemp(_ celsius: Double) -> String {
        guard celsius.isFinite, celsius > -50, celsius < 200 else { return "--°" }
        return String(format: "%.0f°", celsius.rounded())
    }

    static func formatRPM(_ rpm: Double) -> String {
        guard rpm.isFinite, rpm >= 0 else { return "-- RPM" }
        return String(format: "%.0f RPM", rpm.rounded())
    }

    static func formatCompactRPM(_ rpm: Double) -> String {
        guard rpm.isFinite, rpm >= 0 else { return "--" }
        if rpm < 50 {
            return "0"
        }
        return String(format: "%.1fk", rpm / 1000.0)
    }

    static func formatMinute(_ minute: Int) -> String {
        let clamped = ((minute % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    static func parseMinute(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]),
              let m = Int(parts[1]),
              (0...23).contains(h),
              (0...59).contains(m) else {
            return nil
        }
        return h * 60 + m
    }

    static func formatRemaining(_ expiresAt: Date?, now: Date = Date(), languageCode: String) -> String? {
        guard let expiresAt else { return nil }
        let sec = Int(max(0, expiresAt.timeIntervalSince(now)))
        guard sec > 0 else { return nil }
        let mins = (sec + 59) / 60
        let isZH = AppLocale.resolve(languageCode: languageCode) == .zhHans
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            if m == 0 {
                return isZH ? "剩余 \(h)h" : "\(h)h left"
            }
            return isZH ? "剩余 \(h)h\(m)m" : "\(h)h \(m)m left"
        }
        return isZH ? "剩余 \(mins)m" : "\(mins)m left"
    }
}
