import AppKit
import CoreGraphics

final class SparklineView: NSView {
    private var samples: [TelemetrySamplePoint] = []
    private var maxRPMScale: Double = 5000
    private var languageCode: String = "zh-Hans"

    override var isOpaque: Bool { false }

    func update(samples: [TelemetrySamplePoint], maxRPMScale: Double, languageCode: String) {
        self.samples = samples
        self.maxRPMScale = max(2000, maxRPMScale)
        self.languageCode = languageCode
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.text(languageCode, zh: "60 秒温度与风扇转速轨迹图", en: "60-second thermal and fan RPM chart"))
        if let latest = samples.last {
            setAccessibilityValue(String(
                format: "CPU %.1f°C, GPU %.1f°C, RPM %.0f",
                latest.cpuHot, latest.gpuHot, latest.actualRPM
            ))
        }
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawChart()
        }
    }

    private func drawChart() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let padLeft: CGFloat = 38
        let padRight: CGFloat = 46
        let padTop: CGFloat = 24
        let padBottom: CGFloat = 22
        let plotRect = CGRect(
            x: padLeft,
            y: padBottom,
            width: max(40, bounds.width - padLeft - padRight),
            height: max(40, bounds.height - padTop - padBottom)
        )

        let minTemp: Double = 25
        let maxTemp: Double = 100
        let rpmMax = ceil(maxRPMScale / 500.0) * 500.0

        // Subtle plot frame background
        ctx.saveGState()
        let bgPath = CGPath(roundedRect: plotRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.45).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: VaneUI.monoFont(size: 10, weight: .regular),
            .foregroundColor: VaneUI.accessibleSecondaryText
        ]

        // Horizontal gridlines & dual Y-axis ticks (4 steps)
        let steps = 3
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let y = plotRect.minY + frac * plotRect.height
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1)
            if i > 0 && i < steps {
                ctx.setLineDash(phase: 0, lengths: [3, 3])
            }
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let tempVal = minTemp + Double(frac) * (maxTemp - minTemp)
            let tempStr = NSAttributedString(string: String(format: "%.0f°", tempVal), attributes: labelAttrs)
            let tempSize = tempStr.size()
            tempStr.draw(at: CGPoint(x: plotRect.minX - tempSize.width - 6, y: y - tempSize.height * 0.5))

            let rpmVal = Double(frac) * rpmMax
            let rpmText = rpmVal < 10 ? "0" : String(format: "%.1fk", rpmVal / 1000.0)
            let rpmStr = NSAttributedString(string: rpmText, attributes: labelAttrs)
            let rpmSize = rpmStr.size()
            rpmStr.draw(at: CGPoint(x: plotRect.maxX + 6, y: y - rpmSize.height * 0.5))
        }

        // X-axis time markers
        let xLabels = ["-60s", "-30s", L10n.text(languageCode, zh: "实时", en: "Now")]
        for (idx, text) in xLabels.enumerated() {
            let frac = CGFloat(idx) / 2.0
            let x = plotRect.minX + frac * plotRect.width
            let str = NSAttributedString(string: text, attributes: labelAttrs)
            let sz = str.size()
            let drawX = idx == 0 ? x : (idx == 2 ? x - sz.width : x - sz.width * 0.5)
            str.draw(at: CGPoint(x: drawX, y: 4))
        }

        // Top Legend
        drawLegend(in: plotRect)

        guard samples.count >= 2 else {
            let waiting = NSAttributedString(
                string: L10n.text(languageCode, zh: "正在采集 60 秒遥测数据…", en: "Collecting 60s telemetry…"),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.tertiaryLabelColor
                ]
            )
            let sz = waiting.size()
            waiting.draw(at: CGPoint(x: plotRect.midX - sz.width * 0.5, y: plotRect.midY - sz.height * 0.5))
            return
        }

        ctx.saveGState()
        ctx.clip(to: plotRect)

        let latestTS = samples.last!.timestamp
        let windowSec: TimeInterval = 60.0

        func xAt(_ ts: Date) -> CGFloat {
            let age = latestTS.timeIntervalSince(ts)
            let frac = 1.0 - min(1.0, max(0.0, age / windowSec))
            return plotRect.minX + CGFloat(frac) * plotRect.width
        }

        func yTemp(_ c: Double) -> CGFloat {
            let clamped = min(maxTemp, max(minTemp, c))
            let frac = (clamped - minTemp) / (maxTemp - minTemp)
            return plotRect.minY + CGFloat(frac) * plotRect.height
        }

        func yRPM(_ rpm: Double) -> CGFloat {
            let clamped = min(rpmMax, max(0, rpm))
            let frac = clamped / rpmMax
            return plotRect.minY + CGFloat(frac) * plotRect.height
        }

        // CPU Hotspot Area Fill + Line
        let cpuPoints = samples.map { CGPoint(x: xAt($0.timestamp), y: yTemp($0.cpuHot)) }
        let cpuArea = CGMutablePath()
        cpuArea.move(to: CGPoint(x: cpuPoints.first!.x, y: plotRect.minY))
        for p in cpuPoints { cpuArea.addLine(to: p) }
        cpuArea.addLine(to: CGPoint(x: cpuPoints.last!.x, y: plotRect.minY))
        cpuArea.closeSubpath()

        ctx.saveGState()
        ctx.addPath(cpuArea)
        ctx.clip()
        let cs = CGColorSpaceCreateDeviceRGB()
        let cpuStrokeColor = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.99, green: 0.56, blue: 0.24, alpha: 1.0)
                : NSColor(srgbRed: 0.79, green: 0.16, blue: 0.16, alpha: 1.0)
        }
        let gradColors = [
            cpuStrokeColor.withAlphaComponent(0.22).cgColor,
            cpuStrokeColor.withAlphaComponent(0.02).cgColor
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: plotRect.midX, y: plotRect.maxY),
                end: CGPoint(x: plotRect.midX, y: plotRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Effective Temp dashed line
        ctx.saveGState()
        ctx.setStrokeColor(VaneUI.accessibleRed.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        for (i, s) in samples.enumerated() {
            let p = CGPoint(x: xAt(s.timestamp), y: yTemp(s.effectiveTemp))
            if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.strokePath()
        ctx.restoreGState()

        // GPU Hotspot line
        ctx.saveGState()
        ctx.setStrokeColor(VaneUI.accessibleBlue.cgColor)
        ctx.setLineWidth(1.7)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        for (i, s) in samples.enumerated() {
            let p = CGPoint(x: xAt(s.timestamp), y: yTemp(s.gpuHot))
            if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.strokePath()
        ctx.restoreGState()

        // CPU Hotspot line
        ctx.saveGState()
        ctx.setStrokeColor(cpuStrokeColor.cgColor)
        ctx.setLineWidth(2.1)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        for (i, p) in cpuPoints.enumerated() {
            if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Actual measured Fan RPM line
        ctx.saveGState()
        ctx.setStrokeColor(VaneUI.accessibleGreen.cgColor)
        ctx.setLineWidth(2.1)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        for (i, s) in samples.enumerated() {
            let p = CGPoint(x: xAt(s.timestamp), y: yRPM(s.actualRPM))
            if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.strokePath()
        ctx.restoreGState()

        ctx.restoreGState()

        // Outer border
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(bgPath)
        ctx.strokePath()
    }

    private func drawLegend(in plotRect: CGRect) {
        let cpuStrokeColor = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.99, green: 0.56, blue: 0.24, alpha: 1.0)
                : NSColor(srgbRed: 0.79, green: 0.16, blue: 0.16, alpha: 1.0)
        }
        let items: [(String, NSColor, Bool)] = [
            (L10n.text(languageCode, zh: "CPU 热点", en: "CPU Hot"), cpuStrokeColor, false),
            (L10n.text(languageCode, zh: "有效温度", en: "Effective"), VaneUI.accessibleRed, true),
            (L10n.text(languageCode, zh: "GPU 热点", en: "GPU Hot"), VaneUI.accessibleBlue, false),
            (L10n.text(languageCode, zh: "实测 RPM", en: "Actual RPM"), VaneUI.accessibleGreen, false)
        ]

        var x = plotRect.minX + 2
        let y = bounds.height - 16
        let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        for (title, color, dashed) in items {
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2.0)
            if dashed { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.move(to: CGPoint(x: x, y: y + 5))
            ctx.addLine(to: CGPoint(x: x + 12, y: y + 5))
            ctx.strokePath()
            ctx.restoreGState()

            let str = NSAttributedString(string: title, attributes: [
                .font: font,
                .foregroundColor: VaneUI.accessibleSecondaryText
            ])
            str.draw(at: CGPoint(x: x + 16, y: y - 1))
            x += 16 + str.size().width + 14
        }
    }
}
