import AppKit
import VaneCore

final class SettingsPageVC: NSViewController, NSTextFieldDelegate {
    private weak var actionHandler: VaneUIActionHandling?

    private let pageTitleLabel = NSTextField(labelWithString: "")
    private let pageSubtitleLabel = NSTextField(labelWithString: "")

    // Hardware & Topology
    private let topoCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let topoTitleLabel = NSTextField(labelWithString: "")
    private let topoPopup = NSPopUpButton()
    private let topoDetectedLabel = NSTextField(labelWithString: "")

    // Safety thresholds
    private let safetyCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let safetyTitleLabel = NSTextField(labelWithString: "")
    private let cpuStartField = NSTextField()
    private let cpuFullField = NSTextField()
    private let gpuStartField = NSTextField()
    private let gpuFullField = NSTextField()
    private let pmuStartField = NSTextField()
    private let batteryMaxField = NSTextField()
    private let skinMaxField = NSTextField()
    private let hystField = NSTextField()
    private var safetyCaptions: [NSTextField] = []

    // Response Sensitivity
    private let dynamicsCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let dynamicsTitleLabel = NSTextField(labelWithString: "")
    private let alphaUpSlider = NSSlider(value: 0.45, minValue: 0.10, maxValue: 0.90, target: nil, action: nil)
    private let alphaUpValue = NSTextField(labelWithString: "0.45")
    private let alphaDownSlider = NSSlider(value: 0.12, minValue: 0.03, maxValue: 0.50, target: nil, action: nil)
    private let alphaDownValue = NSTextField(labelWithString: "0.12")
    private let deadbandField = NSTextField()
    private let batteryQuietField = NSTextField()
    private var dynamicsCaptions: [NSTextField] = []

    // System & UI
    private let systemCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let systemTitleLabel = NSTextField(labelWithString: "")
    private let launchAtLoginCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let menuStyleLabel = NSTextField(labelWithString: "")
    private let menuStylePopup = NSPopUpButton()
    private let langLabel = NSTextField(labelWithString: "")
    private let langPopup = NSPopUpButton()
    private let aboutBtn = NSButton(title: "", target: nil, action: nil)

    private var lastState: VaneUIState?
    private var lastPopupsLang: String?

    init(actionHandler: VaneUIActionHandling?) {
        self.actionHandler = actionHandler
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root
        buildLayout(in: root)
    }

    func commitPendingEdits() {
        view.window?.makeFirstResponder(nil)
    }

    func update(state: VaneUIState) {
        let isEditingText = (view.window?.firstResponder as? NSTextView)?.delegate is NSTextField
        lastState = state
        if isEditingText { return }

        let lang = state.config.languageCode
        let langChanged = (lastPopupsLang != lang)
        pageTitleLabel.stringValue = L10n.text(lang, zh: "硬件、安全与系统", en: "Hardware, Safety & System")
        pageSubtitleLabel.stringValue = L10n.text(
            lang,
            zh: "配置机型拓扑覆盖、全球安全接管迟滞阈值、平滑阻尼与界面偏好",
            en: "Configure Mac topology, safety hysteresis guardrails, EWMA response & app preferences"
        )

        topoTitleLabel.stringValue = L10n.text(lang, zh: "Mac 散热拓扑分类", en: "Mac Thermal Topology")
        topoDetectedLabel.stringValue = L10n.text(
            lang,
            zh: "自动检测结果: \(L10n.topologyName(state.snapshot.hardware.detectedTopology, languageCode: lang))",
            en: "Auto-Detected: \(L10n.topologyName(state.snapshot.hardware.detectedTopology, languageCode: lang))"
        )
        if langChanged {
            topoPopup.removeAllItems()
            topoPopup.addItem(withTitle: L10n.text(lang, zh: "自动识别 (推荐)", en: "Automatic (Recommended)"))
            topoPopup.lastItem?.representedObject = "auto"
            for topo in MacTopology.allCases {
                topoPopup.addItem(withTitle: L10n.topologyName(topo, languageCode: lang))
                topoPopup.lastItem?.representedObject = topo.rawValue
            }
        }
        let targetTopoIdx = state.config.topologyOverride.flatMap { MacTopology.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        if topoPopup.indexOfSelectedItem != targetTopoIdx {
            topoPopup.selectItem(at: targetTopoIdx)
        }

        // Safety
        safetyTitleLabel.stringValue = L10n.text(lang, zh: "全局安全接管与迟滞回差", en: "Global Safety Guardrails & Hysteresis")
        let sCaptions = [
            L10n.text(lang, zh: "CPU 接管 (°C)", en: "CPU Start (°C)"),
            L10n.text(lang, zh: "CPU 满转 (°C)", en: "CPU Full (°C)"),
            L10n.text(lang, zh: "GPU 接管 (°C)", en: "GPU Start (°C)"),
            L10n.text(lang, zh: "GPU 满转 (°C)", en: "GPU Full (°C)"),
            L10n.text(lang, zh: "PMU 接管 (°C)", en: "PMU Start (°C)"),
            L10n.text(lang, zh: "电池上限 (°C)", en: "Battery Max (°C)"),
            L10n.text(lang, zh: "机身上限 (°C)", en: "Skin Max (°C)"),
            L10n.text(lang, zh: "迟滞回差 (°C)", en: "Hysteresis (°C)")
        ]
        for (i, c) in sCaptions.enumerated() where i < safetyCaptions.count {
            safetyCaptions[i].stringValue = c
        }
        let s = state.config.safety
        cpuStartField.stringValue = String(format: "%.0f", s.cpuStartC)
        cpuFullField.stringValue = String(format: "%.0f", s.cpuFullC)
        gpuStartField.stringValue = String(format: "%.0f", s.gpuStartC)
        gpuFullField.stringValue = String(format: "%.0f", s.gpuFullC)
        pmuStartField.stringValue = String(format: "%.0f", s.pmuStartC)
        batteryMaxField.stringValue = String(format: "%.0f", s.batteryMaxC)
        skinMaxField.stringValue = String(format: "%.0f", s.skinMaxC)
        hystField.stringValue = String(format: "%.1f", s.hysteresisC)

        // Dynamics
        dynamicsTitleLabel.stringValue = L10n.text(lang, zh: "响应灵敏度与阻尼平滑", en: "Response Sensitivity & EWMA Damping")
        let dCaptions = [
            L10n.text(lang, zh: "升温平滑 (α_up)", en: "Ramp-Up (α_up)"),
            L10n.text(lang, zh: "降温平滑 (α_down)", en: "Ramp-Dn (α_down)"),
            L10n.text(lang, zh: "防抖死区 (RPM)", en: "Deadband (RPM)"),
            L10n.text(lang, zh: "电池静音降速", en: "Battery Offset (RPM)")
        ]
        for (i, c) in dCaptions.enumerated() where i < dynamicsCaptions.count {
            dynamicsCaptions[i].stringValue = c
        }
        alphaUpSlider.doubleValue = state.config.alphaUp
        alphaUpValue.stringValue = String(format: "%.2f", state.config.alphaUp)
        alphaDownSlider.doubleValue = state.config.alphaDown
        alphaDownValue.stringValue = String(format: "%.2f", state.config.alphaDown)
        deadbandField.stringValue = String(format: "%.0f", state.config.deadbandRPM)
        batteryQuietField.stringValue = String(format: "%.0f", state.config.batteryQuietOffsetRPM)

        // System
        systemTitleLabel.stringValue = L10n.text(lang, zh: "系统集成与界面偏好", en: "System Integration & Preferences")
        launchAtLoginCheck.title = L10n.text(lang, zh: "登录时自动启动 Vane (LaunchAgent)", en: "Launch Vane at Login (LaunchAgent)")
        launchAtLoginCheck.state = state.config.launchAtLogin ? .on : .off

        menuStyleLabel.stringValue = L10n.text(lang, zh: "菜单栏样式", en: "Menu Bar Style")
        if langChanged {
            menuStylePopup.removeAllItems()
            menuStylePopup.addItems(withTitles: [
                L10n.text(lang, zh: "温度 + 转速 (46° · 1.0k)", en: "Temp + RPM (46° · 1.0k)"),
                L10n.text(lang, zh: "仅显示温度 (46°)", en: "Temp Only (46°)"),
                L10n.text(lang, zh: "仅图标", en: "Icon Only")
            ])
        }
        let targetStyleIdx: Int
        switch state.config.menuBarStyle {
        case .tempAndRPM: targetStyleIdx = 0
        case .tempOnly: targetStyleIdx = 1
        case .iconOnly: targetStyleIdx = 2
        }
        if menuStylePopup.indexOfSelectedItem != targetStyleIdx {
            menuStylePopup.selectItem(at: targetStyleIdx)
        }

        langLabel.stringValue = L10n.text(lang, zh: "界面语言", en: "Language")
        if langChanged {
            langPopup.removeAllItems()
            langPopup.addItems(withTitles: [
                L10n.text(lang, zh: "跟随系统 (Auto)", en: "Follow System (Auto)"),
                "简体中文",
                "English"
            ])
            lastPopupsLang = lang
        }
        let targetLangIdx: Int
        switch state.config.languageCode {
        case "zh-Hans": targetLangIdx = 1
        case "en": targetLangIdx = 2
        default: targetLangIdx = 0
        }
        if langPopup.indexOfSelectedItem != targetLangIdx {
            langPopup.selectItem(at: targetLangIdx)
        }

        aboutBtn.title = L10n.text(lang, zh: "关于 Vane 与开源致谢…", en: "About Vane & Acknowledgments…")
    }

    private func buildLayout(in root: NSView) {
        pageTitleLabel.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        pageSubtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        pageSubtitleLabel.textColor = .secondaryLabelColor

        let headerStack = NSStackView(views: [pageTitleLabel, pageSubtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2

        // Topology Card
        topoTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        topoDetectedLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        topoDetectedLabel.textColor = .secondaryLabelColor
        topoPopup.target = self
        topoPopup.action = #selector(onTopologyChanged)

        let topoTop = NSStackView(views: [topoTitleLabel, NSView(), topoPopup])
        topoTop.orientation = .horizontal
        topoTop.alignment = .centerY
        let topoInner = NSStackView(views: [topoTop, topoDetectedLabel])
        topoInner.orientation = .vertical
        topoInner.alignment = .leading
        topoInner.spacing = 5
        topoInner.translatesAutoresizingMaskIntoConstraints = false
        topoCard.addSubview(topoInner)
        NSLayoutConstraint.activate([
            topoInner.leadingAnchor.constraint(equalTo: topoCard.leadingAnchor, constant: 14),
            topoInner.trailingAnchor.constraint(equalTo: topoCard.trailingAnchor, constant: -14),
            topoInner.topAnchor.constraint(equalTo: topoCard.topAnchor, constant: 10),
            topoInner.bottomAnchor.constraint(equalTo: topoCard.bottomAnchor, constant: -10),
            topoTop.widthAnchor.constraint(equalTo: topoInner.widthAnchor)
        ])

        // Safety Card (3 rows x 3 columns -> generous >=190pt per cell so English labels never truncate)
        safetyTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let safetyFields = [
            cpuStartField, cpuFullField, gpuStartField, gpuFullField,
            pmuStartField, batteryMaxField, skinMaxField, hystField
        ]
        var safetyCells: [NSView] = []
        for fld in safetyFields {
            let cap = NSTextField(labelWithString: "")
            cap.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            cap.textColor = .secondaryLabelColor
            cap.lineBreakMode = .byTruncatingTail
            fld.font = VaneUI.monoFont(size: 12, weight: .medium)
            fld.alignment = .right
            fld.controlSize = .small
            fld.delegate = self
            fld.translatesAutoresizingMaskIntoConstraints = false
            fld.widthAnchor.constraint(equalToConstant: 58).isActive = true

            let row = NSStackView(views: [cap, NSView(), fld])
            row.orientation = .horizontal
            row.alignment = .centerY
            safetyCaptions.append(cap)
            safetyCells.append(row)
        }
        let sRow1 = NSStackView(views: Array(safetyCells[0..<3]))
        sRow1.orientation = .horizontal
        sRow1.distribution = .fillEqually
        sRow1.spacing = 16

        let sRow2 = NSStackView(views: Array(safetyCells[3..<6]))
        sRow2.orientation = .horizontal
        sRow2.distribution = .fillEqually
        sRow2.spacing = 16

        let sRow3 = NSStackView(views: [safetyCells[6], safetyCells[7], NSView()])
        sRow3.orientation = .horizontal
        sRow3.distribution = .fillEqually
        sRow3.spacing = 16

        let safetyInner = NSStackView(views: [safetyTitleLabel, sRow1, sRow2, sRow3])
        safetyInner.orientation = .vertical
        safetyInner.alignment = .leading
        safetyInner.spacing = 8
        safetyInner.translatesAutoresizingMaskIntoConstraints = false
        safetyCard.addSubview(safetyInner)
        NSLayoutConstraint.activate([
            safetyInner.leadingAnchor.constraint(equalTo: safetyCard.leadingAnchor, constant: 14),
            safetyInner.trailingAnchor.constraint(equalTo: safetyCard.trailingAnchor, constant: -14),
            safetyInner.topAnchor.constraint(equalTo: safetyCard.topAnchor, constant: 10),
            safetyInner.bottomAnchor.constraint(equalTo: safetyCard.bottomAnchor, constant: -10),
            sRow1.widthAnchor.constraint(equalTo: safetyInner.widthAnchor),
            sRow2.widthAnchor.constraint(equalTo: safetyInner.widthAnchor),
            sRow3.widthAnchor.constraint(equalTo: safetyInner.widthAnchor)
        ])

        // Dynamics Card
        dynamicsTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        for _ in 0..<4 {
            let c = NSTextField(labelWithString: "")
            c.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            c.textColor = .secondaryLabelColor
            dynamicsCaptions.append(c)
        }
        alphaUpSlider.target = self
        alphaUpSlider.action = #selector(onSlidersChanged)
        alphaUpSlider.translatesAutoresizingMaskIntoConstraints = false
        alphaUpSlider.widthAnchor.constraint(equalToConstant: 155).isActive = true

        alphaDownSlider.target = self
        alphaDownSlider.action = #selector(onSlidersChanged)
        alphaDownSlider.translatesAutoresizingMaskIntoConstraints = false
        alphaDownSlider.widthAnchor.constraint(equalToConstant: 155).isActive = true

        alphaUpValue.font = VaneUI.monoFont(size: 11.5, weight: .semibold)
        alphaUpValue.alignment = .right
        alphaUpValue.translatesAutoresizingMaskIntoConstraints = false
        alphaUpValue.widthAnchor.constraint(equalToConstant: 36).isActive = true

        alphaDownValue.font = VaneUI.monoFont(size: 11.5, weight: .semibold)
        alphaDownValue.alignment = .right
        alphaDownValue.translatesAutoresizingMaskIntoConstraints = false
        alphaDownValue.widthAnchor.constraint(equalToConstant: 36).isActive = true

        for tf in [deadbandField, batteryQuietField] {
            tf.font = VaneUI.monoFont(size: 12, weight: .medium)
            tf.alignment = .right
            tf.controlSize = .small
            tf.delegate = self
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.widthAnchor.constraint(equalToConstant: 66).isActive = true
        }

        let dRow1 = NSStackView(views: [
            dynamicsCaptions[0], alphaUpSlider, alphaUpValue,
            NSView(),
            dynamicsCaptions[1], alphaDownSlider, alphaDownValue
        ])
        dRow1.orientation = .horizontal
        dRow1.alignment = .centerY
        dRow1.spacing = 8

        let dRow2 = NSStackView(views: [
            dynamicsCaptions[2], deadbandField,
            dynamicsCaptions[3], batteryQuietField,
            NSView()
        ])
        dRow2.orientation = .horizontal
        dRow2.alignment = .centerY
        dRow2.spacing = 10

        let dynInner = NSStackView(views: [dynamicsTitleLabel, dRow1, dRow2])
        dynInner.orientation = .vertical
        dynInner.alignment = .leading
        dynInner.spacing = 8
        dynInner.translatesAutoresizingMaskIntoConstraints = false
        dynamicsCard.addSubview(dynInner)
        NSLayoutConstraint.activate([
            dynInner.leadingAnchor.constraint(equalTo: dynamicsCard.leadingAnchor, constant: 14),
            dynInner.trailingAnchor.constraint(equalTo: dynamicsCard.trailingAnchor, constant: -14),
            dynInner.topAnchor.constraint(equalTo: dynamicsCard.topAnchor, constant: 10),
            dynInner.bottomAnchor.constraint(equalTo: dynamicsCard.bottomAnchor, constant: -10),
            dRow1.widthAnchor.constraint(equalTo: dynInner.widthAnchor),
            dRow2.widthAnchor.constraint(equalTo: dynInner.widthAnchor)
        ])

        // System Card
        systemTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        launchAtLoginCheck.target = self
        launchAtLoginCheck.action = #selector(onLaunchAtLoginToggled)

        menuStyleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        menuStyleLabel.textColor = .secondaryLabelColor
        menuStylePopup.target = self
        menuStylePopup.action = #selector(onMenuStyleChanged)

        langLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        langLabel.textColor = .secondaryLabelColor
        langPopup.target = self
        langPopup.action = #selector(onLanguageChanged)

        aboutBtn.bezelStyle = .rounded
        aboutBtn.target = self
        aboutBtn.action = #selector(onOpenAbout)

        let sysRow1 = NSStackView(views: [launchAtLoginCheck, NSView(), aboutBtn])
        sysRow1.orientation = .horizontal
        sysRow1.alignment = .centerY

        let sysRow2 = NSStackView(views: [menuStyleLabel, menuStylePopup, langLabel, langPopup, NSView()])
        sysRow2.orientation = .horizontal
        sysRow2.alignment = .centerY
        sysRow2.spacing = 10

        let sysInner = NSStackView(views: [systemTitleLabel, sysRow1, sysRow2])
        sysInner.orientation = .vertical
        sysInner.alignment = .leading
        sysInner.spacing = 8
        sysInner.translatesAutoresizingMaskIntoConstraints = false
        systemCard.addSubview(sysInner)
        NSLayoutConstraint.activate([
            sysInner.leadingAnchor.constraint(equalTo: systemCard.leadingAnchor, constant: 14),
            sysInner.trailingAnchor.constraint(equalTo: systemCard.trailingAnchor, constant: -14),
            sysInner.topAnchor.constraint(equalTo: systemCard.topAnchor, constant: 10),
            sysInner.bottomAnchor.constraint(equalTo: systemCard.bottomAnchor, constant: -10),
            sysRow1.widthAnchor.constraint(equalTo: sysInner.widthAnchor),
            sysRow2.widthAnchor.constraint(equalTo: sysInner.widthAnchor)
        ])

        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)

        let mainStack = NSStackView(views: [headerStack, topoCard, safetyCard, dynamicsCard, systemCard, bottomSpacer])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            topoCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            safetyCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            dynamicsCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            systemCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard var state = lastState else { return }
        if let v = Double(cpuStartField.stringValue) { state.config.safety.cpuStartC = min(105, max(65, v)) }
        if let v = Double(cpuFullField.stringValue) { state.config.safety.cpuFullC = min(110, max(state.config.safety.cpuStartC + 2, v)) }
        if let v = Double(gpuStartField.stringValue) { state.config.safety.gpuStartC = min(105, max(65, v)) }
        if let v = Double(gpuFullField.stringValue) { state.config.safety.gpuFullC = min(110, max(state.config.safety.gpuStartC + 2, v)) }
        if let v = Double(pmuStartField.stringValue) { state.config.safety.pmuStartC = min(115, max(60, v)) }
        if let v = Double(batteryMaxField.stringValue) { state.config.safety.batteryMaxC = min(55, max(30, v)) }
        if let v = Double(skinMaxField.stringValue) { state.config.safety.skinMaxC = min(65, max(32, v)) }
        if let v = Double(hystField.stringValue) { state.config.safety.hysteresisC = min(15, max(1.0, v)) }
        if let v = Double(deadbandField.stringValue) { state.config.deadbandRPM = min(250, max(0, v)) }
        if let v = Double(batteryQuietField.stringValue) { state.config.batteryQuietOffsetRPM = min(1500, max(0, v)) }

        lastState = state
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onTopologyChanged() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(),
              let raw = topoPopup.selectedItem?.representedObject as? String else { return }
        state.config.topologyOverride = raw == "auto" ? nil : MacTopology(rawValue: raw)
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onSlidersChanged() {
        guard var state = actionHandler?.currentUIState() else { return }
        state.config.alphaUp = (alphaUpSlider.doubleValue * 100).rounded() / 100
        state.config.alphaDown = (alphaDownSlider.doubleValue * 100).rounded() / 100
        alphaUpValue.stringValue = String(format: "%.2f", state.config.alphaUp)
        alphaDownValue.stringValue = String(format: "%.2f", state.config.alphaDown)
        actionHandler?.applyConfig(state.config)
    }

    @objc private func onLaunchAtLoginToggled() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        state.config.launchAtLogin = (launchAtLoginCheck.state == .on)
        actionHandler?.applyConfig(state.config)
    }

    @objc private func onMenuStyleChanged() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        switch menuStylePopup.indexOfSelectedItem {
        case 0: state.config.menuBarStyle = .tempAndRPM
        case 1: state.config.menuBarStyle = .tempOnly
        default: state.config.menuBarStyle = .iconOnly
        }
        actionHandler?.applyConfig(state.config)
    }

    @objc private func onLanguageChanged() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        switch langPopup.indexOfSelectedItem {
        case 1: state.config.languageCode = "zh-Hans"
        case 2: state.config.languageCode = "en"
        default: state.config.languageCode = "auto"
        }
        actionHandler?.applyConfig(state.config)
    }

    @objc private func onOpenAbout() {
        let lang = lastState?.config.languageCode ?? "auto"
        let sheet = AboutSheetController(languageCode: lang)
        presentAsSheet(sheet)
    }
}
