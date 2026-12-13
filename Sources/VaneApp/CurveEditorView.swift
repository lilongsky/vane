import AppKit
import CoreGraphics
import VaneCore

final class CurveEditorView: NSView {
    private var curve = ThermalCurve(points: [])
    private var minRPM: Double = 1000
    private var maxRPM: Double = 4900
    private var supportsZeroRPM: Bool = false
    private var accentColor: NSColor = .systemBlue
    private var currentTemp: Double?
    private var currentRPM: Double?
    private var languageCode: String = "zh-Hans"

    private(set) var selectedIndex: Int?
    private var hoveredIndex: Int?
    private var draggingIndex: Int?
    private var hoverPoint: CGPoint?
    private var trackingAreaRef: NSTrackingArea?

    var isDragging: Bool { draggingIndex != nil }

    var onSelectionChanged: ((Int?) -> Void)?
    var onCurveChanged: ((ThermalCurve, Bool) -> Void)?

    private let minTempAxis: Double = 30
    private let maxTempAxis: Double = 105
    private let padLeft: CGFloat = 52
    private let padRight: CGFloat = 20
    private let padTop: CGFloat = 22
    private let padBottom: CGFloat = 30

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    func configure(
        curve: ThermalCurve,
        minRPM: Double,
        maxRPM: Double,
        supportsZeroRPM: Bool,
        accentColor: NSColor,
        currentTemp: Double?,
        currentRPM: Double?,
        languageCode: String,
        keepSelection: Bool = true
    ) {
        self.curve = curve
        self.minRPM = minRPM
        self.maxRPM = max(minRPM + 300, maxRPM)
        self.supportsZeroRPM = supportsZeroRPM
        self.accentColor = accentColor
        self.currentTemp = currentTemp
        self.currentRPM = currentRPM
        self.languageCode = languageCode

        if !keepSelection || selectedIndex == nil || (selectedIndex ?? 0) >= curve.points.count {
            selectedIndex = curve.points.isEmpty ? nil : 0
        }
        updateAccessibility()
        needsDisplay = true
    }

    private func updateAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text(languageCode, zh: "交互式风扇温控曲线编辑器", en: "Interactive thermal fan curve editor"))
        if let idx = selectedIndex, idx < curve.points.count {
            let pt = curve.points[idx]
            setAccessibilityValue(String(
                format: L10n.text(languageCode, zh: "共 %d 个节点，当前选中第 %d 个：%.0f°C 对应 %.0f RPM", en: "%d points, selected #%d: %.0f°C at %.0f RPM"),
                curve.points.count, idx + 1, pt.tempC, pt.rpm
            ))
        } else {
            setAccessibilityValue(L10n.text(languageCode, zh: "无节点", en: "No curve points"))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !curve.points.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let idx = min(curve.points.count - 1, max(0, selectedIndex ?? 0))
        var pts = curve.points
        var pt = pts[idx]

        switch event.keyCode {
        case 123: // Left arrow: -1°C
            let leftBound = idx > 0 ? pts[idx - 1].tempC + 2.0 : minTempAxis
            pt.tempC = max(leftBound, pt.tempC - 1.0)
        case 124: // Right arrow: +1°C
            let rightBound = idx + 1 < pts.count ? pts[idx + 1].tempC - 2.0 : maxTempAxis
            pt.tempC = min(rightBound, pt.tempC + 1.0)
        case 126: // Up arrow: +50 RPM
            let nextRPM = (supportsZeroRPM && idx == 0 && pt.rpm < minRPM * 0.5) ? minRPM : pt.rpm + 50.0
            pt.rpm = min(maxRPM, nextRPM)
        case 125: // Down arrow: -50 RPM
            let nextRPM = pt.rpm - 50.0
            pt.rpm = (supportsZeroRPM && idx == 0 && nextRPM < minRPM * 0.5) ? 0 : max(minRPM, nextRPM)
        case 51, 117: // Delete / Forward delete
            guard pts.count > 2 else { return }
            pts.remove(at: idx)
            curve = ThermalCurve(points: pts)
            let nextIdx = min(idx, pts.count - 1)
            selectedIndex = nextIdx
            onSelectionChanged?(nextIdx)
            onCurveChanged?(curve, true)
            updateAccessibility()
            needsDisplay = true
            return
        case 33, 30: // '[' / ']' cycle selected node
            let delta = (event.keyCode == 30) ? 1 : -1
            let nextIdx = (idx + delta + pts.count) % pts.count
            selectedIndex = nextIdx
            onSelectionChanged?(nextIdx)
            updateAccessibility()
            needsDisplay = true
            return
        default:
            super.keyDown(with: event)
            return
        }

        pts[idx] = pt
        curve = ThermalCurve(points: pts)
        selectedIndex = idx
        onSelectionChanged?(idx)
        onCurveChanged?(curve, true)
        updateAccessibility()
        needsDisplay = true
    }

    func selectNode(at index: Int?) {
        if let idx = index, idx >= 0, idx < curve.points.count {
            selectedIndex = idx
        } else {
            selectedIndex = nil
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var plotRect: CGRect {
        CGRect(
            x: padLeft,
            y: padBottom,
            width: max(80, bounds.width - padLeft - padRight),
            height: max(80, bounds.height - padTop - padBottom)
        )
    }

    private var yAxisMinRPM: Double {
        supportsZeroRPM ? 0 : max(0, minRPM - 200)
    }

    private var yAxisMaxRPM: Double {
        ceil((maxRPM + 200) / 500.0) * 500.0
    }

    private func pointToView(_ cp: CurvePoint) -> CGPoint {
        let r = plotRect
        let tx = (min(maxTempAxis, max(minTempAxis, cp.tempC)) - minTempAxis) / (maxTempAxis - minTempAxis)
        let ty = (min(yAxisMaxRPM, max(yAxisMinRPM, cp.rpm)) - yAxisMinRPM) / max(1, yAxisMaxRPM - yAxisMinRPM)
        return CGPoint(x: r.minX + CGFloat(tx) * r.width, y: r.minY + CGFloat(ty) * r.height)
    }

    private func viewToPoint(_ p: CGPoint) -> CurvePoint {
        let r = plotRect
        let tx = Double((p.x - r.minX) / max(1, r.width))
        let ty = Double((p.y - r.minY) / max(1, r.height))
        let temp = (minTempAxis + min(1, max(0, tx)) * (maxTempAxis - minTempAxis)).rounded()
        let rawRPM = yAxisMinRPM + min(1, max(0, ty)) * (yAxisMaxRPM - yAxisMinRPM)
        let snappedRPM = (rawRPM / 50.0).rounded() * 50.0
        let lowerRPM = supportsZeroRPM && snappedRPM < minRPM * 0.5 ? 0 : max(minRPM, snappedRPM)
        let clampedRPM = min(maxRPM, lowerRPM)
        return CurvePoint(tempC: temp, rpm: clampedRPM)
    }

    private func hitTestNode(at loc: CGPoint) -> Int? {
        var bestIdx: Int?
        var bestDist: CGFloat = 15.0
        for (idx, pt) in curve.points.enumerated() {
            let vp = pointToView(pt)
            let d = hypot(loc.x - vp.x, loc.y - vp.y)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    override func mouseMoved(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        hoveredIndex = hitTestNode(at: loc)
        hoverPoint = plotRect.contains(loc) ? loc : nil
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        hoverPoint = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let loc = convert(event.locationInWindow, from: nil)
        if let hit = hitTestNode(at: loc) {
            draggingIndex = hit
            selectedIndex = hit
            onSelectionChanged?(hit)
            needsDisplay = true
            return
        }

        if event.clickCount == 2 && plotRect.contains(loc) {
            let candidate = viewToPoint(loc)
            var pts = curve.points
            // Avoid overlapping within 2°C of existing point
            if !pts.contains(where: { abs($0.tempC - candidate.tempC) < 2.0 }) {
                pts.append(candidate)
                curve = ThermalCurve(points: pts)
                if let newIdx = curve.points.firstIndex(where: { abs($0.tempC - candidate.tempC) < 0.1 }) {
                    selectedIndex = newIdx
                    draggingIndex = newIdx
                    onSelectionChanged?(newIdx)
                }
                onCurveChanged?(curve, true)
                needsDisplay = true
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let idx = draggingIndex, idx >= 0, idx < curve.points.count else { return }
        let loc = convert(event.locationInWindow, from: nil)
        var pts = curve.points
        var updated = viewToPoint(loc)

        let leftBound = idx > 0 ? pts[idx - 1].tempC + 2.0 : minTempAxis
        let rightBound = idx + 1 < pts.count ? pts[idx + 1].tempC - 2.0 : maxTempAxis
        updated.tempC = min(rightBound, max(leftBound, updated.tempC))

        // Enforce first node allowed to be 0 if supportsZeroRPM, otherwise clamp to [minRPM, maxRPM]
        if supportsZeroRPM && idx == 0 && updated.rpm < minRPM * 0.5 {
            updated.rpm = 0
        } else {
            updated.rpm = min(maxRPM, max(minRPM, updated.rpm))
        }

        pts[idx] = updated
        curve = ThermalCurve(points: pts)
        hoverPoint = loc
        hoveredIndex = idx
        onCurveChanged?(curve, false)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if draggingIndex != nil {
            draggingIndex = nil
            onCurveChanged?(curve, true)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawEditor()
        }
    }

    private func drawEditor() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = plotRect

        let bgPath = CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.55).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: VaneUI.monoFont(size: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        // Vertical temperature gridlines every 15°C
        for temp in stride(from: 30.0, through: 105.0, by: 15.0) {
            let x = pointToView(CurvePoint(tempC: temp, rpm: yAxisMinRPM)).x
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: x, y: r.minY))
            ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            let label = NSAttributedString(string: String(format: "%.0f°C", temp), attributes: tickAttrs)
            let sz = label.size()
            label.draw(at: CGPoint(x: x - sz.width * 0.5, y: r.minY - sz.height - 5))
        }

        // Horizontal RPM gridlines
        let stepRPM: Double = (yAxisMaxRPM - yAxisMinRPM) > 4000 ? 1000 : 500
        var rpmTick = (ceil(yAxisMinRPM / stepRPM) * stepRPM)
        while rpmTick <= yAxisMaxRPM + 1 {
            let y = pointToView(CurvePoint(tempC: minTempAxis, rpm: rpmTick)).y
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: r.minX, y: y))
            ctx.addLine(to: CGPoint(x: r.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let text = rpmTick < 10 ? "0" : String(format: "%.0f", rpmTick)
            let label = NSAttributedString(string: text, attributes: tickAttrs)
            let sz = label.size()
            label.draw(at: CGPoint(x: r.minX - sz.width - 7, y: y - sz.height * 0.5))
            rpmTick += stepRPM
        }

        // Hardware minRPM & maxRPM guide bands
        let yMin = pointToView(CurvePoint(tempC: minTempAxis, rpm: minRPM)).y
        let yMax = pointToView(CurvePoint(tempC: minTempAxis, rpm: maxRPM)).y
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemTeal.withAlphaComponent(0.5).cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.move(to: CGPoint(x: r.minX, y: yMin))
        ctx.addLine(to: CGPoint(x: r.maxX, y: yMin))
        ctx.move(to: CGPoint(x: r.minX, y: yMax))
        ctx.addLine(to: CGPoint(x: r.maxX, y: yMax))
        ctx.strokePath()
        ctx.restoreGState()

        // Curve polyline + gradient fill
        if !curve.points.isEmpty {
            let pts = curve.points.map { pointToView($0) }
            let leftFlat = CGPoint(x: r.minX, y: pts.first!.y)
            let rightFlat = CGPoint(x: r.maxX, y: pts.last!.y)

            let area = CGMutablePath()
            area.move(to: CGPoint(x: r.minX, y: r.minY))
            area.addLine(to: leftFlat)
            for p in pts { area.addLine(to: p) }
            area.addLine(to: rightFlat)
            area.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            area.closeSubpath()

            ctx.saveGState()
            ctx.addPath(bgPath)
            ctx.clip()
            ctx.addPath(area)
            ctx.clip()
            let cs = CGColorSpaceCreateDeviceRGB()
            let gradColors = [
                accentColor.withAlphaComponent(0.28).cgColor,
                accentColor.withAlphaComponent(0.03).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: r.midX, y: r.maxY),
                    end: CGPoint(x: r.midX, y: r.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(bgPath)
            ctx.clip()
            ctx.setStrokeColor(accentColor.cgColor)
            ctx.setLineWidth(2.4)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.move(to: leftFlat)
            for p in pts { ctx.addLine(to: p) }
            ctx.addLine(to: rightFlat)
            ctx.strokePath()
            ctx.restoreGState()

            // Live operating point marker
            if let ct = currentTemp, let cr = currentRPM, ct.isFinite, cr.isFinite {
                let op = pointToView(CurvePoint(tempC: ct, rpm: cr))
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.35).cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [2, 2])
                ctx.move(to: CGPoint(x: op.x, y: r.minY))
                ctx.addLine(to: CGPoint(x: op.x, y: op.y))
                ctx.move(to: CGPoint(x: r.minX, y: op.y))
                ctx.addLine(to: CGPoint(x: op.x, y: op.y))
                ctx.strokePath()
                ctx.restoreGState()

                ctx.saveGState()
                ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.22).cgColor)
                ctx.addEllipse(in: CGRect(x: op.x - 9, y: op.y - 9, width: 18, height: 18))
                ctx.fillPath()
                ctx.setFillColor(NSColor.systemRed.cgColor)
                ctx.addEllipse(in: CGRect(x: op.x - 4.5, y: op.y - 4.5, width: 9, height: 9))
                ctx.fillPath()
                ctx.restoreGState()
            }

            // Draggable curve nodes
            for (idx, vp) in pts.enumerated() {
                let isSelected = idx == selectedIndex
                let isHovered = idx == hoveredIndex || idx == draggingIndex
                let radius: CGFloat = (isSelected || isHovered) ? 6.5 : 5.0
                let nodeRect = CGRect(x: vp.x - radius, y: vp.y - radius, width: radius * 2, height: radius * 2)

                if isSelected {
                    ctx.saveGState()
                    ctx.setFillColor(accentColor.withAlphaComponent(0.24).cgColor)
                    ctx.addEllipse(in: CGRect(x: vp.x - 10, y: vp.y - 10, width: 20, height: 20))
                    ctx.fillPath()
                    ctx.restoreGState()
                }

                ctx.saveGState()
                ctx.setFillColor(isSelected ? accentColor.cgColor : NSColor.controlBackgroundColor.cgColor)
                ctx.setStrokeColor(accentColor.cgColor)
                ctx.setLineWidth(2.2)
                ctx.addEllipse(in: nodeRect)
                ctx.drawPath(using: .fillStroke)
                ctx.restoreGState()
            }
        }

        // Border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(bgPath)
        ctx.strokePath()
        ctx.restoreGState()

        // Hint in top-left of plot
        let hint = NSAttributedString(
            string: L10n.text(languageCode, zh: "拖拽节点调整曲线 · 双击空白处添加节点", en: "Drag nodes to adjust · Double-click to add point"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        hint.draw(at: CGPoint(x: r.minX + 10, y: r.maxY - 18))

        // Hover tooltip pill
        if let hi = hoveredIndex, hi < curve.points.count {
            let pt = curve.points[hi]
            let vp = pointToView(pt)
            let text = String(format: "%.0f°C · %.0f RPM", pt.tempC, pt.rpm)
            drawTooltip(text: text, anchor: vp, in: r)
        } else if let hp = hoverPoint, r.contains(hp), draggingIndex == nil {
            let pt = viewToPoint(hp)
            let text = String(format: "%.0f°C · %.0f RPM", pt.tempC, pt.rpm)
            drawTooltip(text: text, anchor: hp, in: r)
        }
    }

    private func drawTooltip(text: String, anchor: CGPoint, in plot: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: VaneUI.monoFont(size: 11, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let sz = str.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let boxW = sz.width + padX * 2
        let boxH = sz.height + padY * 2

        var bx = anchor.x - boxW * 0.5
        bx = min(plot.maxX - boxW - 4, max(plot.minX + 4, bx))
        var by = anchor.y + 14
        if by + boxH > plot.maxY - 4 {
            by = anchor.y - boxH - 12
        }

        let rect = CGRect(x: bx, y: by, width: boxW, height: boxH)
        let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.controlBackgroundColor.withAlphaComponent(0.95).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()

        str.draw(at: CGPoint(x: bx + padX, y: by + padY))
    }
}
