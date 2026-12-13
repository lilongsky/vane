import AppKit
import CoreGraphics
import VaneCore

struct ScheduleValidationSummary {
    let isValid: Bool
    let weekdayUncoveredMinutes: Int
    let weekendUncoveredMinutes: Int
    let overlapMinutes: Int
}

final class TimelineRibbonView: NSView {
    private var rules: [ScheduleRule] = []
    private var profiles: [FanProfile] = []
    private var currentMinute: Int = 12 * 60
    private var currentIsWeekend: Bool = false
    private var languageCode: String = "zh-Hans"

    override var isOpaque: Bool { false }

    func update(
        rules: [ScheduleRule],
        profiles: [FanProfile],
        now: Date = Date(),
        languageCode: String
    ) {
        self.rules = rules
        self.profiles = profiles
        self.languageCode = languageCode

        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .weekday], from: now)
        self.currentMinute = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)
        let wd = comps.weekday ?? 2
        self.currentIsWeekend = (wd == 1 || wd == 7)
        let summary = Self.validate(rules: rules)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.text(languageCode, zh: "24 小时日程覆盖时间轴", en: "24-hour schedule coverage timeline"))
        setAccessibilityValue(L10n.text(
            languageCode,
            zh: "\(rules.count) 条规则，\(summary.isValid ? "24 小时完整覆盖" : "存在未覆盖或重叠时段")",
            en: "\(rules.count) rules, \(summary.isValid ? "24h complete coverage" : "gaps or overlaps detected")"
        ))
        needsDisplay = true
    }

    static func validate(rules: [ScheduleRule]) -> ScheduleValidationSummary {
        var wkCounts = [Int](repeating: 0, count: 1440)
        var weCounts = [Int](repeating: 0, count: 1440)

        for rule in rules {
            let s = ((rule.startMinute % 1440) + 1440) % 1440
            let e = ((rule.endMinute % 1440) + 1440) % 1440
            let spans: [(Int, Int)]
            if s == e {
                spans = [(0, 1440)]
            } else if s < e {
                spans = [(s, e)]
            } else {
                spans = [(s, 1440), (0, e)]
            }

            for (a, b) in spans {
                for m in a..<b {
                    if rule.days == .all || rule.days == .weekday {
                        wkCounts[m] += 1
                    }
                    if rule.days == .all || rule.days == .weekend {
                        weCounts[m] += 1
                    }
                }
            }
        }

        let wkUncovered = wkCounts.filter { $0 == 0 }.count
        let weUncovered = weCounts.filter { $0 == 0 }.count
        let overlap = wkCounts.filter { $0 > 1 }.count + weCounts.filter { $0 > 1 }.count
        return ScheduleValidationSummary(
            isValid: wkUncovered == 0 && weUncovered == 0 && overlap == 0,
            weekdayUncoveredMinutes: wkUncovered,
            weekendUncoveredMinutes: weUncovered,
            overlapMinutes: overlap
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawTimeline()
        }
    }

    private func drawTimeline() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let labelWidth: CGFloat = 68
        let rightPad: CGFloat = 14
        let trackW = max(120, bounds.width - labelWidth - rightPad)
        let barH: CGFloat = 24
        let weekdayY = bounds.height - 46
        let weekendY = weekdayY - 34

        let rowAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]

        let wkTitle = NSAttributedString(string: L10n.text(languageCode, zh: "工作日", en: "Weekday"), attributes: rowAttrs)
        wkTitle.draw(at: CGPoint(x: 6, y: weekdayY + (barH - wkTitle.size().height) * 0.5))

        let weTitle = NSAttributedString(string: L10n.text(languageCode, zh: "周末", en: "Weekend"), attributes: rowAttrs)
        weTitle.draw(at: CGPoint(x: 6, y: weekendY + (barH - weTitle.size().height) * 0.5))

        // Hour ticks drawn behind bars & protruding cleanly above/below so text inside bars is never sliced
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: VaneUI.monoFont(size: 10, weight: .medium),
            .foregroundColor: VaneUI.accessibleSecondaryText
        ]
        for hour in stride(from: 0, through: 24, by: 4) {
            let x = labelWidth + CGFloat(hour) / 24.0 * trackW
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: weekendY - 4))
            ctx.addLine(to: CGPoint(x: x, y: weekdayY + barH + 3))
            ctx.strokePath()
            ctx.restoreGState()

            let label = NSAttributedString(string: String(format: "%02d:00", hour), attributes: tickAttrs)
            let sz = label.size()
            let lx = hour == 24 ? x - sz.width : (hour == 0 ? x : x - sz.width * 0.5)
            label.draw(at: CGPoint(x: lx, y: weekendY - sz.height - 6))
        }

        drawBar(in: CGRect(x: labelWidth, y: weekdayY, width: trackW, height: barH), isWeekend: false, ctx: ctx)
        drawBar(in: CGRect(x: labelWidth, y: weekendY, width: trackW, height: barH), isWeekend: true, ctx: ctx)

        // Live red current-time indicator with 1.5pt contrasting halo so it stays >= 4.5:1 over all colored bars
        let nowX = labelWidth + CGFloat(currentMinute) / 1440.0 * trackW
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let haloColor = isDark ? NSColor(white: 0.10, alpha: 0.96) : NSColor(white: 1.0, alpha: 0.96)
        let needleColor = isDark
            ? NSColor(srgbRed: 1.0, green: 0.45, blue: 0.45, alpha: 1.0)
            : NSColor(srgbRed: 0.80, green: 0.08, blue: 0.10, alpha: 1.0)

        ctx.saveGState()
        ctx.setStrokeColor(haloColor.cgColor)
        ctx.setLineWidth(4.4)
        ctx.move(to: CGPoint(x: nowX, y: weekendY - 4))
        ctx.addLine(to: CGPoint(x: nowX, y: weekdayY + barH + 5))
        ctx.strokePath()

        ctx.setStrokeColor(needleColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: nowX, y: weekendY - 4))
        ctx.addLine(to: CGPoint(x: nowX, y: weekdayY + barH + 5))
        ctx.strokePath()

        ctx.setFillColor(needleColor.cgColor)
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: nowX, y: weekdayY + barH + 1))
        tri.addLine(to: CGPoint(x: nowX - 5.0, y: weekdayY + barH + 7))
        tri.addLine(to: CGPoint(x: nowX + 5.0, y: weekdayY + barH + 7))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.fillPath()
        ctx.restoreGState()

        let nowStr = NSAttributedString(
            string: L10n.formatMinute(currentMinute),
            attributes: [
                .font: VaneUI.monoFont(size: 10, weight: .bold),
                .foregroundColor: needleColor
            ]
        )
        let nsz = nowStr.size()
        let nx = min(labelWidth + trackW - nsz.width, max(labelWidth, nowX - nsz.width * 0.5))
        nowStr.draw(at: CGPoint(x: nx, y: weekdayY + barH + 9))
    }

    private func drawBar(in rect: CGRect, isWeekend: Bool, ctx: CGContext) {
        let trackPath = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.22).cgColor)
        ctx.fillPath()
        ctx.clip()

        let matching = rules.filter { rule in
            rule.days == .all || (isWeekend ? rule.days == .weekend : rule.days == .weekday)
        }

        for rule in matching {
            let s = ((rule.startMinute % 1440) + 1440) % 1440
            let e = ((rule.endMinute % 1440) + 1440) % 1440
            let spans: [(Int, Int)]
            if s == e {
                spans = [(0, 1440)]
            } else if s < e {
                spans = [(s, e)]
            } else {
                spans = [(s, 1440), (0, e)]
            }

            let color = VaneUI.timelineBarColor(for: rule.profileID)
            let pName = profiles.first(where: { $0.id == rule.profileID }).map {
                L10n.profileName($0, languageCode: languageCode)
            } ?? rule.profileID

            for (a, b) in spans {
                let x = rect.minX + CGFloat(a) / 1440.0 * rect.width
                let w = max(2, CGFloat(b - a) / 1440.0 * rect.width)
                let segRect = CGRect(x: x, y: rect.minY, width: w, height: rect.height)
                ctx.setFillColor(color.withAlphaComponent(0.95).cgColor)
                ctx.fill(segRect)

                ctx.setStrokeColor(NSColor.windowBackgroundColor.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: segRect.maxX, y: segRect.minY))
                ctx.addLine(to: CGPoint(x: segRect.maxX, y: segRect.maxY))
                ctx.strokePath()

                if w > 54 {
                    let str = NSAttributedString(string: pName, attributes: [
                        .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                        .foregroundColor: NSColor.white
                    ])
                    let sz = str.size()
                    if sz.width + 8 <= w {
                        str.draw(at: CGPoint(x: segRect.midX - sz.width * 0.5, y: segRect.midY - sz.height * 0.5))
                    }
                }
            }
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
