import AppKit
import CoreGraphics

enum VaneUI {
    static func monoFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func symbolImage(
        _ name: String,
        pointSize: CGFloat = 14,
        weight: NSFont.Weight = .medium,
        color: NSColor? = nil
    ) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        if let color {
            let colored = base.copy() as? NSImage ?? base
            colored.isTemplate = false
            return colored.tinted(with: color)
        }
        base.isTemplate = true
        return base
    }

    static func profileAccentColor(for profileID: String) -> NSColor {
        switch profileID {
        case "day_balanced":
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.25, green: 0.56, blue: 0.96, alpha: 1.0)
                    : NSColor(srgbRed: 0.04, green: 0.36, blue: 0.78, alpha: 1.0)
            }
        case "evening_quiet":
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.14, green: 0.66, blue: 0.70, alpha: 1.0)
                    : NSColor(srgbRed: 0.03, green: 0.43, blue: 0.47, alpha: 1.0)
            }
        case "night_silent":
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.58, green: 0.36, blue: 0.88, alpha: 1.0)
                    : NSColor(srgbRed: 0.39, green: 0.17, blue: 0.68, alpha: 1.0)
            }
        case "performance":
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.92, green: 0.45, blue: 0.14, alpha: 1.0)
                    : NSColor(srgbRed: 0.72, green: 0.26, blue: 0.02, alpha: 1.0)
            }
        default:
            let palette: [NSColor] = [
                NSColor(srgbRed: 0.24, green: 0.28, blue: 0.72, alpha: 1.0),
                NSColor(srgbRed: 0.05, green: 0.44, blue: 0.54, alpha: 1.0),
                NSColor(srgbRed: 0.08, green: 0.46, blue: 0.34, alpha: 1.0),
                NSColor(srgbRed: 0.68, green: 0.14, blue: 0.36, alpha: 1.0)
            ]
            let hash = profileID.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
            return palette[abs(hash) % palette.count]
        }
    }

    static var accessibleGreen: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.28, green: 0.86, blue: 0.46, alpha: 1.0)
                : NSColor(srgbRed: 0.05, green: 0.46, blue: 0.17, alpha: 1.0)
        }
    }

    static var accessibleAmber: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.98, green: 0.75, blue: 0.18, alpha: 1.0)
                : NSColor(srgbRed: 0.64, green: 0.36, blue: 0.00, alpha: 1.0)
        }
    }

    static var accessibleOrange: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.99, green: 0.56, blue: 0.24, alpha: 1.0)
                : NSColor(srgbRed: 0.76, green: 0.27, blue: 0.00, alpha: 1.0)
        }
    }

    static var accessibleRed: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.98, green: 0.42, blue: 0.42, alpha: 1.0)
                : NSColor(srgbRed: 0.78, green: 0.10, blue: 0.12, alpha: 1.0)
        }
    }

    static var accessibleBlue: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.38, green: 0.68, blue: 1.00, alpha: 1.0)
                : NSColor(srgbRed: 0.00, green: 0.37, blue: 0.78, alpha: 1.0)
        }
    }

    static var accessibleSecondaryText: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.74, green: 0.76, blue: 0.80, alpha: 1.0)
                : NSColor(srgbRed: 0.31, green: 0.33, blue: 0.36, alpha: 1.0)
        }
    }

    static var accessibleMutedText: NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.68, green: 0.70, blue: 0.75, alpha: 1.0)
                : NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 1.0)
        }
    }

    static func timelineBarColor(for profileID: String) -> NSColor {
        switch profileID {
        case "day_balanced":
            return NSColor(srgbRed: 0.05, green: 0.31, blue: 0.66, alpha: 1.0) // >8:1 white contrast
        case "evening_quiet":
            return NSColor(srgbRed: 0.035, green: 0.37, blue: 0.39, alpha: 1.0) // >7.3:1 white contrast
        case "night_silent":
            return NSColor(srgbRed: 0.36, green: 0.17, blue: 0.62, alpha: 1.0) // >7.9:1 white contrast
        case "performance":
            return NSColor(srgbRed: 0.69, green: 0.23, blue: 0.02, alpha: 1.0) // >6.1:1 white contrast
        default:
            let palette: [NSColor] = [
                NSColor(srgbRed: 0.20, green: 0.24, blue: 0.64, alpha: 1.0),
                NSColor(srgbRed: 0.04, green: 0.36, blue: 0.46, alpha: 1.0),
                NSColor(srgbRed: 0.06, green: 0.39, blue: 0.28, alpha: 1.0),
                NSColor(srgbRed: 0.58, green: 0.12, blue: 0.32, alpha: 1.0)
            ]
            let hash = profileID.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
            return palette[abs(hash) % palette.count]
        }
    }

    static var solidPillBlue: NSColor {
        NSColor(srgbRed: 0.04, green: 0.34, blue: 0.78, alpha: 1.0) // >6.8:1 white contrast in Aqua & DarkAqua
    }

    static func thermalColor(for celsius: Double) -> NSColor {
        if celsius >= 88 { return accessibleRed }
        if celsius >= 74 { return accessibleOrange }
        if celsius >= 60 { return accessibleAmber }
        return accessibleGreen
    }
}

extension NSImage {
    func tinted(with color: NSColor) -> NSImage {
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        color.set()
        rect.fill(using: .sourceAtop)
        img.unlockFocus()
        img.isTemplate = false
        return img
    }
}

/// Appearance-aware native HIG rounded surface card.
final class HIGCardView: NSView {
    private let cornerRadius: CGFloat
    private let fillsBackground: Bool
    private var customTint: NSColor?

    init(cornerRadius: CGFloat = 10, fillsBackground: Bool = true, customTint: NSColor? = nil) {
        self.cornerRadius = cornerRadius
        self.fillsBackground = fillsBackground
        self.customTint = customTint
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCustomTint(_ color: NSColor?) {
        customTint = color
        applyAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let customTint {
                layer?.backgroundColor = customTint.withAlphaComponent(0.11).cgColor
                layer?.borderColor = customTint.withAlphaComponent(0.35).cgColor
            } else if fillsBackground {
                layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
            }
        }
    }
}

/// Pure CoreGraphics custom vector turbine/vane emblem for status bar fallback & About sheet.
enum VaneGlyphRenderer {
    static func makeMenuBarTemplateImage(size: CGFloat = 16) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerR = min(rect.width, rect.height) * 0.44
            let innerR = outerR * 0.24

            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setStrokeColor(NSColor.black.cgColor)

            // Outer ring
            ctx.setLineWidth(1.25)
            ctx.addEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
            ctx.strokePath()

            // 5 curved turbine blades
            for i in 0..<5 {
                let a = CGFloat(i) * (.pi * 2.0 / 5.0) - .pi / 2.0
                ctx.saveGState()
                ctx.translateBy(x: center.x, y: center.y)
                ctx.rotate(by: a)
                let blade = CGMutablePath()
                blade.move(to: CGPoint(x: 0, y: innerR * 0.7))
                blade.addQuadCurve(
                    to: CGPoint(x: outerR * 0.48, y: outerR * 0.78),
                    control: CGPoint(x: outerR * 0.46, y: outerR * 0.22)
                )
                blade.addQuadCurve(
                    to: CGPoint(x: 0, y: innerR * 0.7),
                    control: CGPoint(x: outerR * 0.10, y: outerR * 0.64)
                )
                ctx.addPath(blade)
                ctx.fillPath()
                ctx.restoreGState()
            }

            ctx.addEllipse(in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
            ctx.fillPath()
            return true
        }
        img.isTemplate = true
        return img
    }

    static func drawAppIcon(in ctx: CGContext, rect: CGRect) {
        let s = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - s * 0.5, y: rect.midY - s * 0.5)
        let iconRect = CGRect(origin: origin, size: CGSize(width: s, height: s))
        let inset = iconRect.insetBy(dx: s * 0.06, dy: s * 0.06)
        let corner = inset.width * 0.225

        let squircle = CGPath(roundedRect: inset, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        // Deep Apple metallic slate-blue gradient backdrop
        let cs = CGColorSpaceCreateDeviceRGB()
        let bgColors = [
            CGColor(red: 0.11, green: 0.15, blue: 0.24, alpha: 1.0),
            CGColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: inset.midX, y: inset.maxY),
                end: CGPoint(x: inset.midX, y: inset.minY),
                options: []
            )
        }

        // Subtle radial cyan-teal thermal aura
        let auraColors = [
            CGColor(red: 0.22, green: 0.72, blue: 0.96, alpha: 0.28),
            CGColor(red: 0.12, green: 0.45, blue: 0.90, alpha: 0.0)
        ] as CFArray
        let center = CGPoint(x: inset.midX, y: inset.midY)
        if let aura = CGGradient(colorsSpace: cs, colors: auraColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                aura,
                startCenter: center,
                startRadius: s * 0.04,
                endCenter: center,
                endRadius: s * 0.45,
                options: []
            )
        }

        // Outer precision bezel ring
        let ringR = s * 0.315
        ctx.setStrokeColor(CGColor(red: 0.75, green: 0.88, blue: 1.0, alpha: 0.26))
        ctx.setLineWidth(max(1.5, s * 0.018))
        ctx.addEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
        ctx.strokePath()

        // 7 swept precision impeller vanes
        let vaneCount = 7
        for i in 0..<vaneCount {
            let angle = CGFloat(i) * (.pi * 2.0 / CGFloat(vaneCount))
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: angle)

            let blade = CGMutablePath()
            blade.move(to: CGPoint(x: s * 0.02, y: s * 0.04))
            blade.addQuadCurve(
                to: CGPoint(x: s * 0.16, y: s * 0.275),
                control: CGPoint(x: s * 0.185, y: s * 0.115)
            )
            blade.addQuadCurve(
                to: CGPoint(x: -s * 0.035, y: s * 0.055),
                control: CGPoint(x: s * 0.04, y: s * 0.23)
            )
            blade.closeSubpath()

            ctx.addPath(blade)
            ctx.clip()

            let bladeColors = [
                CGColor(red: 0.93, green: 0.97, blue: 1.0, alpha: 0.96),
                CGColor(red: 0.44, green: 0.78, blue: 0.98, alpha: 0.92)
            ] as CFArray
            if let bg = CGGradient(colorsSpace: cs, colors: bladeColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    bg,
                    start: CGPoint(x: 0, y: s * 0.28),
                    end: CGPoint(x: 0, y: s * 0.03),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // Precision hub + warm amber thermal core dot
        let hubR = s * 0.095
        ctx.setFillColor(CGColor(red: 0.14, green: 0.19, blue: 0.28, alpha: 1.0))
        ctx.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.85, green: 0.94, blue: 1.0, alpha: 0.55))
        ctx.setLineWidth(max(1.0, s * 0.012))
        ctx.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
        ctx.strokePath()

        let dotR = s * 0.036
        ctx.setFillColor(CGColor(red: 0.28, green: 0.85, blue: 0.65, alpha: 1.0))
        ctx.addEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.fillPath()

        ctx.restoreGState()

        // Inner highlight border on squircle
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        ctx.setLineWidth(max(1.0, s * 0.012))
        ctx.addPath(squircle)
        ctx.strokePath()
    }
}

final class AppBrandIconView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        VaneGlyphRenderer.drawAppIcon(in: ctx, rect: bounds)
    }
}
