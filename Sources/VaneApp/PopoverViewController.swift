import AppKit
import VaneCore

private final class HelperStatusDotView: NSView {
    private var dotColor: NSColor = VaneUI.accessibleGreen

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setColor(_ color: NSColor) {
        dotColor = color
        applyColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = dotColor.cgColor
        }
    }
}

private final class FanRPMBarView: NSView {
    private var fraction: Double = 0

    override var isOpaque: Bool { false }

    init(fraction: Double) {
        self.fraction = min(1.0, max(0.0, fraction))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 6).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let r = bounds
            let trackPath = CGPath(roundedRect: r, cornerWidth: r.height * 0.5, cornerHeight: r.height * 0.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(trackPath)
            ctx.setFillColor((isDark ? NSColor(white: 0.25, alpha: 1.0) : NSColor(white: 0.85, alpha: 1.0)).cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(trackPath)
            ctx.clip()
            let fillW = max(r.height, r.width * CGFloat(fraction))
            if fraction > 0.001 {
                let fillRect = CGRect(x: r.minX, y: r.minY, width: fillW, height: r.height)
                let fillColor = isDark
                    ? NSColor(srgbRed: 0.28, green: 0.65, blue: 1.0, alpha: 1.0)
                    : NSColor(srgbRed: 0.04, green: 0.36, blue: 0.80, alpha: 1.0)
                ctx.setFillColor(fillColor.cgColor)
                ctx.fill(fillRect)
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(trackPath)
            ctx.setStrokeColor((isDark ? NSColor(white: 0.42, alpha: 1.0) : NSColor(white: 0.65, alpha: 1.0)).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

private final class PillToggleButton: NSButton {
    var isSelectedPill: Bool = false {
        didSet { updatePillColors() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePillColors()
    }

    func apply(title: String, selected: Bool) {
        let changed = (self.title != title) || (self.isSelectedPill != selected)
        self.title = title
        self.isSelectedPill = selected
        if changed {
            updatePillColors()
        } else {
            updatePillColors()
        }
    }

    private func updatePillColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isSelectedPill {
                let bg = VaneUI.solidPillBlue
                let border = isDark ? NSColor(srgbRed: 0.48, green: 0.72, blue: 1.0, alpha: 1.0) : NSColor(srgbRed: 0.02, green: 0.24, blue: 0.58, alpha: 1.0)
                layer?.backgroundColor = bg.cgColor
                layer?.borderColor = border.cgColor
                attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                        .foregroundColor: NSColor.white
                    ]
                )
            } else {
                layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                layer?.borderColor = (isDark ? NSColor(white: 0.56, alpha: 1.0) : NSColor.separatorColor.withAlphaComponent(0.75)).cgColor
                attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                        .foregroundColor: NSColor.labelColor
                    ]
                )
            }
        }
    }
}

final class PopoverViewController: NSViewController {
    private weak var actionHandler: VaneUIActionHandling?

    private let headerIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Vane")
    private let topologyPill = NSTextField(labelWithString: "")
    private let helperDot = HelperStatusDotView(frame: .zero)

    private let helperBanner = HIGCardView(cornerRadius: 8, fillsBackground: true, customTint: .systemOrange)
    private let helperBannerLabel = NSTextField(wrappingLabelWithString: "")
    private let helperInstallButton = NSButton(title: "", target: nil, action: nil)

    private let heroCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let activeProfileLabel = NSTextField(labelWithString: "")
    private let reasonBadgeLabel = NSTextField(labelWithString: "")
    private let cpuTempValue = NSTextField(labelWithString: "--°C")
    private let cpuTempCaption = NSTextField(labelWithString: "CPU")
    private let gpuTempValue = NSTextField(labelWithString: "--°C")
    private let gpuTempCaption = NSTextField(labelWithString: "GPU")
    private let pmuTempValue = NSTextField(labelWithString: "--°C")
    private let pmuTempCaption = NSTextField(labelWithString: "PMU")
    private let fansStack = NSStackView()

    private let overrideSectionLabel = NSTextField(labelWithString: "")
    private let overrideButtonsStack = NSStackView()
    private var pillButtons: [(key: String, button: PillToggleButton)] = []

    private let openConsoleButton = NSButton(title: "", target: nil, action: nil)
    private let quitButton = NSButton(title: "", target: nil, action: nil)

    private var helperBannerHeightConstraint: NSLayoutConstraint?

    init(actionHandler: VaneUIActionHandling?) {
        self.actionHandler = actionHandler
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 420))
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root
        buildLayout(in: root)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        if let state = actionHandler?.currentUIState() {
            render(state: state)
        }
    }

    func renderIfVisible(state: VaneUIState) {
        guard isViewLoaded, view.window != nil else { return }
        render(state: state)
    }

    func render(state: VaneUIState) {
        let lang = state.config.languageCode
        let snap = state.snapshot
        let dec = state.decision
        let effectiveTopo = state.config.topologyOverride ?? snap.hardware.detectedTopology

        topologyPill.stringValue = "\(snap.hardware.chipName) · \(L10n.topologyShortName(effectiveTopo, languageCode: lang))"
        let msgLower = state.helperStatus.message.lowercased()
        let hasFailure = msgLower.contains("err") || msgLower.contains("fail")
        let dotColor: NSColor
        if !state.helperStatus.reachable {
            dotColor = VaneUI.accessibleOrange
        } else if hasFailure {
            dotColor = VaneUI.accessibleRed
        } else if msgLower.contains("upgrade") {
            dotColor = VaneUI.accessibleAmber
        } else {
            dotColor = VaneUI.accessibleGreen
        }
        helperDot.setColor(dotColor)
        helperDot.toolTip = state.helperStatus.reachable
            ? (hasFailure ? state.helperStatus.message : L10n.text(lang, zh: "SMC Helper 已连接", en: "SMC Helper Connected"))
            : L10n.text(lang, zh: "SMC Helper 未连接", en: "SMC Helper Unreachable")

        let showBanner = !state.helperStatus.reachable && effectiveTopo != .fanlessPassive
        helperBanner.isHidden = !showBanner
        helperBannerHeightConstraint?.isActive = !showBanner
        let installedOnDisk = HelperInstaller.isInstalledOnDisk
        if installedOnDisk {
            helperBannerLabel.stringValue = L10n.text(
                lang,
                zh: "Helper 已安装但暂不可达，当前仅监控只读温度。",
                en: "Privileged helper is installed but unreachable. Read-only monitoring active."
            )
            helperInstallButton.title = L10n.text(lang, zh: "重装/修复", en: "Repair")
        } else {
            helperBannerLabel.stringValue = L10n.text(
                lang,
                zh: "未安装提权写入服务，当前仅监控只读温度。",
                en: "Privileged SMC helper is not installed. Read-only monitoring active."
            )
            helperInstallButton.title = L10n.text(lang, zh: "一键安装", en: "Install")
        }

        let profName = L10n.decisionProfileName(dec, languageCode: lang)
        activeProfileLabel.stringValue = profName

        var reasonText = L10n.reasonLabel(dec.reason, languageCode: lang)
        if let rem = L10n.formatRemaining(dec.overrideExpiresAt, languageCode: lang) {
            reasonText += " · \(rem)"
        }
        if dec.safetyActive {
            reasonText = L10n.text(lang, zh: "安全阈值接管", en: "Safety Override")
        }
        reasonBadgeLabel.stringValue = reasonText
        reasonBadgeLabel.textColor = dec.safetyActive ? VaneUI.accessibleRed : VaneUI.profileAccentColor(for: dec.activeProfileID)

        cpuTempValue.stringValue = L10n.formatTemp(snap.cpuHot)
        cpuTempValue.textColor = VaneUI.thermalColor(for: snap.cpuHot)
        gpuTempValue.stringValue = L10n.formatTemp(snap.gpuHot)
        gpuTempValue.textColor = VaneUI.thermalColor(for: snap.gpuHot)
        pmuTempValue.stringValue = L10n.formatTemp(snap.pmuMax)
        pmuTempValue.textColor = VaneUI.thermalColor(for: snap.pmuMax)

        rebuildFanRows(fans: snap.fans, decision: dec, languageCode: lang, isPassive: effectiveTopo == .fanlessPassive)

        overrideSectionLabel.stringValue = L10n.text(lang, zh: "快捷模式与临时覆盖", en: "Quick Mode & Timed Override")
        updatePillTitlesAndHighlight(state: state)

        openConsoleButton.title = L10n.text(lang, zh: "打开控制台 (⌘,)", en: "Open Console (⌘,)")
        quitButton.title = L10n.text(lang, zh: "退出并恢复自动", en: "Quit & Auto")
        quitButton.toolTip = L10n.text(lang, zh: "退出 Vane 并立即恢复苹果原生风扇自动控制", en: "Quit Vane and restore Apple automatic fan control")
    }

    private func buildLayout(in root: NSView) {
        let widthConstraint = root.widthAnchor.constraint(equalToConstant: 340)
        widthConstraint.priority = .required
        widthConstraint.isActive = true

        // Header
        headerIconView.image = VaneGlyphRenderer.makeMenuBarTemplateImage(size: 18)
        headerIconView.contentTintColor = .controlAccentColor
        headerIconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        topologyPill.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        topologyPill.textColor = .secondaryLabelColor
        topologyPill.lineBreakMode = .byTruncatingTail

        NSLayoutConstraint.activate([
            helperDot.widthAnchor.constraint(equalToConstant: 8),
            helperDot.heightAnchor.constraint(equalToConstant: 8),
            headerIconView.widthAnchor.constraint(equalToConstant: 18),
            headerIconView.heightAnchor.constraint(equalToConstant: 18)
        ])

        let headerRow = NSStackView(views: [headerIconView, titleLabel, topologyPill, NSView(), helperDot])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6

        // Helper banner
        helperBannerLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        helperBannerLabel.textColor = .labelColor
        helperInstallButton.bezelStyle = .rounded
        helperInstallButton.controlSize = .small
        helperInstallButton.target = self
        helperInstallButton.action = #selector(onInstallHelperClicked)

        let bannerRow = NSStackView(views: [helperBannerLabel, helperInstallButton])
        bannerRow.orientation = .horizontal
        bannerRow.alignment = .centerY
        bannerRow.spacing = 8
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        helperBanner.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.leadingAnchor.constraint(equalTo: helperBanner.leadingAnchor, constant: 10),
            bannerRow.trailingAnchor.constraint(equalTo: helperBanner.trailingAnchor, constant: -10),
            bannerRow.topAnchor.constraint(equalTo: helperBanner.topAnchor, constant: 8),
            bannerRow.bottomAnchor.constraint(equalTo: helperBanner.bottomAnchor, constant: -8)
        ])
        helperBannerHeightConstraint = helperBanner.heightAnchor.constraint(equalToConstant: 0)

        // Hero live card
        activeProfileLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        reasonBadgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        reasonBadgeLabel.alignment = .right

        let heroTopRow = NSStackView(views: [activeProfileLabel, NSView(), reasonBadgeLabel])
        heroTopRow.orientation = .horizontal
        heroTopRow.alignment = .centerY

        func makeMetricColumn(value: NSTextField, caption: NSTextField) -> NSStackView {
            value.font = VaneUI.monoFont(size: 16, weight: .semibold)
            value.alignment = .center
            caption.font = NSFont.systemFont(ofSize: 10, weight: .medium)
            caption.textColor = .secondaryLabelColor
            caption.alignment = .center
            let col = NSStackView(views: [value, caption])
            col.orientation = .vertical
            col.alignment = .centerX
            col.spacing = 2
            return col
        }

        let metricsRow = NSStackView(views: [
            makeMetricColumn(value: cpuTempValue, caption: cpuTempCaption),
            makeMetricColumn(value: gpuTempValue, caption: gpuTempCaption),
            makeMetricColumn(value: pmuTempValue, caption: pmuTempCaption)
        ])
        metricsRow.orientation = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.spacing = 8

        fansStack.orientation = .vertical
        fansStack.spacing = 6

        let heroInner = NSStackView(views: [heroTopRow, metricsRow, fansStack])
        heroInner.orientation = .vertical
        heroInner.alignment = .leading
        heroInner.spacing = 10
        heroInner.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(heroInner)
        NSLayoutConstraint.activate([
            heroInner.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 12),
            heroInner.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -12),
            heroInner.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 10),
            heroInner.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -10),
            heroTopRow.widthAnchor.constraint(equalTo: heroInner.widthAnchor),
            metricsRow.widthAnchor.constraint(equalTo: heroInner.widthAnchor),
            fansStack.widthAnchor.constraint(equalTo: heroInner.widthAnchor)
        ])

        // Quick override pills
        overrideSectionLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        overrideSectionLabel.textColor = .secondaryLabelColor

        overrideButtonsStack.orientation = .vertical
        overrideButtonsStack.spacing = 6

        let keysAndSelectors: [(String, Selector)] = [
            ("schedule", #selector(onResumeScheduleClicked)),
            ("performance", #selector(onPerformance1hClicked)),
            ("evening_quiet", #selector(onQuiet1hClicked)),
            ("night_silent", #selector(onSilent2hClicked)),
            ("auto", #selector(onAppleAutoClicked))
        ]
        var buttons: [PillToggleButton] = []
        for (key, sel) in keysAndSelectors {
            let b = PillToggleButton(frame: .zero)
            b.target = self
            b.action = sel
            buttons.append(b)
            pillButtons.append((key, b))
        }

        let row1 = NSStackView(views: [buttons[0], buttons[1], buttons[2]])
        row1.orientation = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 6

        let row2 = NSStackView(views: [buttons[3], buttons[4]])
        row2.orientation = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 6

        overrideButtonsStack.addArrangedSubview(row1)
        overrideButtonsStack.addArrangedSubview(row2)
        row1.widthAnchor.constraint(equalTo: overrideButtonsStack.widthAnchor).isActive = true
        row2.widthAnchor.constraint(equalTo: overrideButtonsStack.widthAnchor).isActive = true

        // Footer
        let sep = NSBox()
        sep.boxType = .separator

        openConsoleButton.bezelStyle = .rounded
        openConsoleButton.keyEquivalent = ","
        openConsoleButton.keyEquivalentModifierMask = .command
        openConsoleButton.target = self
        openConsoleButton.action = #selector(onOpenConsoleClicked)

        quitButton.bezelStyle = .rounded
        quitButton.target = self
        quitButton.action = #selector(onQuitClicked)

        let footerRow = NSStackView(views: [openConsoleButton, NSView(), quitButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY

        let mainStack = NSStackView(views: [
            headerRow,
            helperBanner,
            heroCard,
            overrideSectionLabel,
            overrideButtonsStack,
            sep,
            footerRow
        ])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            helperBanner.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            heroCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            overrideButtonsStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            sep.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    private func rebuildFanRows(fans: [FanReading], decision: ControlDecision, languageCode: String, isPassive: Bool) {
        fansStack.arrangedSubviews.forEach {
            fansStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        if isPassive || fans.isEmpty {
            let msg = L10n.text(
                languageCode,
                zh: String(format: "被动散热监控 · 热裕度 %.1f°C", decision.coolingHeadroomC),
                en: String(format: "Passive Cooling · Headroom %.1f°C", decision.coolingHeadroomC)
            )
            let lbl = NSTextField(labelWithString: msg)
            lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            lbl.textColor = .secondaryLabelColor
            fansStack.addArrangedSubview(lbl)
            return
        }

        for fan in fans {
            let fanName = L10n.fanDisplayName(fan.label, index: fan.index, languageCode: languageCode)
            let title = NSTextField(labelWithString: fanName)
            title.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            title.textColor = .secondaryLabelColor

            let target = fan.index < decision.perFanTargetRPM.count ? decision.perFanTargetRPM[fan.index] : fan.targetRPM
            let rpmStr = NSTextField(labelWithString: "\(L10n.formatRPM(fan.actualRPM)) → \(L10n.formatRPM(target))")
            rpmStr.font = VaneUI.monoFont(size: 11, weight: .semibold)
            rpmStr.alignment = .right

            let top = NSStackView(views: [title, NSView(), rpmStr])
            top.orientation = .horizontal

            let frac = fan.maxRPM > 0 ? (fan.actualRPM / fan.maxRPM) : 0
            let bar = FanRPMBarView(fraction: frac)

            let col = NSStackView(views: [top, bar])
            col.orientation = .vertical
            col.spacing = 2
            col.translatesAutoresizingMaskIntoConstraints = false
            fansStack.addArrangedSubview(col)
            col.widthAnchor.constraint(equalTo: fansStack.widthAnchor).isActive = true
            top.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            bar.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        }
    }

    private func updatePillTitlesAndHighlight(state: VaneUIState) {
        let lang = state.config.languageCode
        let titles: [String: String] = [
            "schedule": L10n.text(lang, zh: "恢复分时段", en: "Schedule"),
            "performance": L10n.text(lang, zh: "满血 1h", en: "Perf 1h"),
            "evening_quiet": L10n.text(lang, zh: "低噪 1h", en: "Quiet 1h"),
            "night_silent": L10n.text(lang, zh: "静音 2h", en: "Silent 2h"),
            "auto": L10n.text(lang, zh: "苹果自动", en: "Apple Auto")
        ]

        let activeKey: String
        if state.decision.reason == "override" {
            activeKey = state.decision.activeProfileID
        } else if state.decision.reason == "override_fixed" {
            activeKey = ""
        } else if state.decision.reason == "apple_auto" {
            activeKey = "auto"
        } else if state.decision.reason == "schedule" || state.config.controlMode == .smartSchedule {
            activeKey = "schedule"
        } else {
            activeKey = ""
        }

        for (key, btn) in pillButtons {
            let isSelected = (key == activeKey)
            let baseTitle = titles[key] ?? key
            btn.apply(title: baseTitle, selected: isSelected)
        }
    }

    @objc private func onInstallHelperClicked() {
        actionHandler?.installPrivilegedHelper()
    }

    @objc private func onResumeScheduleClicked() {
        actionHandler?.clearTimedOverride()
        if var cfg = actionHandler?.currentUIState().config {
            cfg.controlMode = .smartSchedule
            actionHandler?.applyConfig(cfg)
        }
    }

    @objc private func onPerformance1hClicked() {
        actionHandler?.applyTimedOverride(mode: "performance", minutes: 60)
    }

    @objc private func onQuiet1hClicked() {
        actionHandler?.applyTimedOverride(mode: "evening_quiet", minutes: 60)
    }

    @objc private func onSilent2hClicked() {
        actionHandler?.applyTimedOverride(mode: "night_silent", minutes: 120)
    }

    @objc private func onAppleAutoClicked() {
        actionHandler?.restoreAppleAutomatic()
    }

    @objc private func onOpenConsoleClicked() {
        actionHandler?.openConsole()
    }

    @objc private func onQuitClicked() {
        actionHandler?.quitApplication()
    }
}
