import AppKit
import VaneCore

@MainActor
final class PreviewActionStub: VaneUIActionHandling {
    private var state: VaneUIState

    init(languageCode: String = "zh-Hans") {
        let cfg = PreviewFixtureFactory.makeConfig(languageCode: languageCode)
        let snap = PreviewFixtureFactory.makeSnapshot()
        let dec = PreviewFixtureFactory.makeDecision()
        let hist = PreviewFixtureFactory.makeHistory()
        self.state = VaneUIState(
            config: cfg,
            snapshot: snap,
            decision: dec,
            helperStatus: HelperStatus(
                reachable: true,
                version: 2,
                fanCount: 1,
                manualMask: 1,
                watchdogSeconds: 30,
                message: "OK VANE_HELPER 2 build=r4 fans=1 manual_mask=1 watchdog=30"
            ),
            history: hist.points
        )
    }

    func currentUIState() -> VaneUIState { state }
    func applyConfig(_ newConfig: VaneConfig) { state.config = newConfig }
    func applyTimedOverride(mode: String, minutes: Int?) {}
    func clearTimedOverride() {}
    func restoreAppleAutomatic() {}
    func installPrivilegedHelper() {}
    func uninstallPrivilegedHelper() {}
    func openConsole() {}
    func quitApplication() {}
    func resetProfilesToTopologyDefaults() {}
    func resetSchedulesToTopologyDefaults() {}
}

@MainActor
enum PreviewRenderer {
    static func renderAll(to outDirURL: URL, secondaryCopyDirURL: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: outDirURL, withIntermediateDirectories: true)
        if let secondaryCopyDirURL {
            try fm.createDirectory(at: secondaryCopyDirURL, withIntermediateDirectories: true)
        }

        let stub = PreviewActionStub(languageCode: "zh-Hans")
        let themes: [(String, NSAppearance.Name)] = [
            ("light", .aqua),
            ("dark", .darkAqua)
        ]

        for (suffix, appearanceName) in themes {
            guard let appearance = NSAppearance(named: appearanceName) else { continue }

            // 1. Popover
            let popVC = PopoverViewController(actionHandler: stub)
            _ = popVC.view
            popVC.render(state: stub.currentUIState())
            popVC.view.layoutSubtreeIfNeeded()
            let popFit = popVC.view.fittingSize
            try renderViewController(
                popVC,
                size: NSSize(width: 340, height: max(260, ceil(popFit.height))),
                appearance: appearance,
                cornerRadius: 12,
                to: outDirURL.appendingPathComponent("popover-\(suffix).png"),
                secondaryDir: secondaryCopyDirURL
            )

            // 2-5. Console Pages inside full ConsoleSplitViewController
            let pages: [(String, ConsolePage)] = [
                ("dashboard", .dashboard),
                ("curves", .curves),
                ("schedule", .schedule),
                ("settings", .settings)
            ]
            for (name, page) in pages {
                let splitVC = ConsoleSplitViewController(actionHandler: stub)
                _ = splitVC.view
                splitVC.selectPage(page)
                splitVC.refresh(state: stub.currentUIState())
                try renderViewController(
                    splitVC,
                    size: NSSize(width: 960, height: 650),
                    appearance: appearance,
                    cornerRadius: 12,
                    to: outDirURL.appendingPathComponent("\(name)-\(suffix).png"),
                    secondaryDir: secondaryCopyDirURL
                )
            }
        }

        // Also render an English Settings verification preview to secondaryCopyDirURL only (not docs/images)
        if let secondaryCopyDirURL, let lightApp = NSAppearance(named: .aqua) {
            let enStub = PreviewActionStub(languageCode: "en")
            let splitVC = ConsoleSplitViewController(actionHandler: enStub)
            _ = splitVC.view
            splitVC.selectPage(.settings)
            splitVC.refresh(state: enStub.currentUIState())
            try renderViewController(
                splitVC,
                size: NSSize(width: 960, height: 650),
                appearance: lightApp,
                cornerRadius: 12,
                to: secondaryCopyDirURL.appendingPathComponent("settings-en-light.png"),
                secondaryDir: nil
            )
        }
    }

    private static func renderViewController(
        _ vc: NSViewController,
        size: NSSize,
        appearance: NSAppearance,
        cornerRadius: CGFloat,
        to url: URL,
        secondaryDir: URL?
    ) throws {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.appearance = appearance
        win.isOpaque = false
        win.backgroundColor = .clear

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.cornerRadius = cornerRadius
        container.layer?.masksToBounds = true
        appearance.performAsCurrentDrawingAppearance {
            container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
            container.layer?.borderWidth = 1.0
        }

        vc.view.frame = NSRect(origin: .zero, size: size)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            vc.view.topAnchor.constraint(equalTo: container.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        win.contentView = container
        container.layoutSubtreeIfNeeded()
        win.displayIfNeeded()

        let scale = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "VanePreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size

        appearance.performAsCurrentDrawingAppearance {
            container.cacheDisplay(in: container.bounds, to: rep)
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "VanePreview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: url, options: .atomic)
        if let secondaryDir {
            let copyURL = secondaryDir.appendingPathComponent(url.lastPathComponent)
            try pngData.write(to: copyURL, options: .atomic)
        }
        win.orderOut(nil)
    }
}
