import AppKit
import UniformTypeIdentifiers
import VaneCore

final class CurvesPageVC: NSViewController, NSTextFieldDelegate {
    private weak var actionHandler: VaneUIActionHandling?

    private let pageTitleLabel = NSTextField(labelWithString: "")
    private let pageSubtitleLabel = NSTextField(labelWithString: "")
    private let sharePopup = NSPopUpButton(frame: .zero, pullsDown: true)

    private let profileSelector = NSSegmentedControl()
    private let newProfileBtn = NSButton(title: "+", target: nil, action: nil)
    private let duplicateBtn = NSButton(title: "", target: nil, action: nil)
    private let deleteBtn = NSButton(title: "", target: nil, action: nil)
    private let resetBtn = NSButton(title: "", target: nil, action: nil)

    private let domainSelector = NSSegmentedControl(labels: ["CPU", "GPU", "PMU", "SSD"], trackingMode: .selectOne, target: nil, action: nil)
    private let activeBadgeLabel = NSTextField(labelWithString: "")

    private let editorCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let curveEditor = CurveEditorView()

    private let nodeTempLabel = NSTextField(labelWithString: "")
    private let nodeTempField = NSTextField()
    private let nodeRPMLabel = NSTextField(labelWithString: "")
    private let nodeRPMField = NSTextField()
    private let addPointBtn = NSButton(title: "+ 节点", target: nil, action: nil)
    private let removePointBtn = NSButton(title: "− 删除", target: nil, action: nil)

    private let paramsCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let minRPMLabel = NSTextField(labelWithString: "")
    private let minRPMField = NSTextField()
    private let maxRPMLabel = NSTextField(labelWithString: "")
    private let maxRPMField = NSTextField()
    private let rampUpLabel = NSTextField(labelWithString: "")
    private let rampUpField = NSTextField()
    private let rampDownLabel = NSTextField(labelWithString: "")
    private let rampDownField = NSTextField()
    private let comboLabel = NSTextField(labelWithString: "")
    private let comboField = NSTextField()

    private var selectedProfileIndex: Int = 0
    private var selectedDomain: ThermalDomain = .cpu
    private var lastState: VaneUIState?
    private var lastProfileSelectorSig: String?
    private var lastShareMenuLang: String?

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
        // Avoid overwriting an actively dragged curve node or focused text field mid-edit
        if curveEditor.isDragging { return }
        let isEditingText = (view.window?.firstResponder as? NSTextView)?.delegate is NSTextField
        lastState = state
        if isEditingText { return }

        let lang = state.config.languageCode
        let profiles = state.config.profiles
        if selectedProfileIndex >= profiles.count {
            selectedProfileIndex = max(0, profiles.count - 1)
        }

        pageTitleLabel.stringValue = L10n.text(lang, zh: "温控曲线与档位", en: "Thermal Curves & Profiles")
        pageSubtitleLabel.stringValue = L10n.text(
            lang,
            zh: "直接拖拽曲线节点编辑风扇响应策略，支持按 CPU / GPU / PMU / SSD 分域独立调校",
            en: "Drag curve nodes directly to tune fan response across CPU, GPU, PMU & SSD domains"
        )

        // Populate profile segmented control only when profile list, active ID, or language changes
        let segSig = "\(lang)|\(state.decision.activeProfileID)|" + profiles.map { "\($0.id):\($0.displayNameZH):\($0.displayNameEN)" }.joined(separator: ",")
        if lastProfileSelectorSig != segSig {
            lastProfileSelectorSig = segSig
            profileSelector.segmentCount = max(1, profiles.count)
            for (idx, p) in profiles.enumerated() {
                let isLive = (p.id == state.decision.activeProfileID)
                let name = L10n.profileName(p, languageCode: lang)
                profileSelector.setLabel(isLive ? "● \(name)" : name, forSegment: idx)
                profileSelector.setWidth(0, forSegment: idx)
            }
        }
        if !profiles.isEmpty && profileSelector.selectedSegment != selectedProfileIndex {
            profileSelector.selectedSegment = selectedProfileIndex
        }

        newProfileBtn.title = L10n.text(lang, zh: "+ 新建", en: "+ New")
        duplicateBtn.title = L10n.text(lang, zh: "复制", en: "Duplicate")
        deleteBtn.title = L10n.text(lang, zh: "删除", en: "Delete")
        resetBtn.title = L10n.text(lang, zh: "重置默认", en: "Reset")
        rebuildShareMenuIfNeeded(languageCode: lang)

        guard !profiles.isEmpty else { return }
        let profile = profiles[selectedProfileIndex]
        let isBuiltIn = ["day_balanced", "evening_quiet", "night_silent", "performance"].contains(profile.id)
        deleteBtn.isEnabled = !isBuiltIn && profiles.count > 1

        let isLiveRunning = (profile.id == state.decision.activeProfileID)
        activeBadgeLabel.stringValue = isLiveRunning
            ? L10n.text(lang, zh: "● 当前正在生效", en: "● Currently Active")
            : L10n.profileDescription(profile, languageCode: lang)
        activeBadgeLabel.textColor = isLiveRunning ? VaneUI.accessibleGreen : .secondaryLabelColor

        let curve = curveFor(profile: profile, domain: selectedDomain)
        let supportsZero = state.snapshot.fans.first?.supportsZeroRPM ?? false
        let domainTemp: Double
        switch selectedDomain {
        case .cpu: domainTemp = state.decision.effectiveCPUC
        case .gpu: domainTemp = state.decision.effectiveGPUC
        case .pmu: domainTemp = state.snapshot.pmuMax
        case .ssd: domainTemp = state.snapshot.ssdMax
        default: domainTemp = state.snapshot.cpuHot
        }
        let targetRPM = state.decision.perFanTargetRPM.first ?? state.snapshot.fans.first?.targetRPM

        curveEditor.configure(
            curve: curve,
            minRPM: profile.minRPM,
            maxRPM: profile.maxRPM,
            supportsZeroRPM: supportsZero,
            accentColor: VaneUI.profileAccentColor(for: profile.id),
            currentTemp: isLiveRunning ? domainTemp : nil,
            currentRPM: isLiveRunning ? targetRPM : nil,
            languageCode: lang,
            keepSelection: true
        )

        nodeTempLabel.stringValue = L10n.text(lang, zh: "选中节点温度 (°C)", en: "Node Temp (°C)")
        nodeRPMLabel.stringValue = L10n.text(lang, zh: "节点转速 (RPM)", en: "Node RPM")
        addPointBtn.title = L10n.text(lang, zh: "+ 添加节点", en: "+ Add Point")
        removePointBtn.title = L10n.text(lang, zh: "− 删除节点", en: "− Remove")
        refreshSelectedNodeFields(curve: curve)

        minRPMLabel.stringValue = L10n.text(lang, zh: "最小 RPM", en: "Min RPM")
        maxRPMLabel.stringValue = L10n.text(lang, zh: "最大 RPM", en: "Max RPM")
        rampUpLabel.stringValue = L10n.text(lang, zh: "升速/秒", en: "RampUp/s")
        rampDownLabel.stringValue = L10n.text(lang, zh: "降速/秒", en: "RampDn/s")
        comboLabel.stringValue = L10n.text(lang, zh: "联合权重", en: "Combo Wt")

        minRPMField.stringValue = String(format: "%.0f", profile.minRPM)
        maxRPMField.stringValue = String(format: "%.0f", profile.maxRPM)
        rampUpField.stringValue = String(format: "%.0f", profile.rampUpPerSec)
        rampDownField.stringValue = String(format: "%.0f", profile.rampDownPerSec)
        comboField.stringValue = String(format: "%.2f", profile.comboWeight)
    }

    private func refreshSelectedNodeFields(curve: ThermalCurve) {
        if let idx = curveEditor.selectedIndex, idx >= 0, idx < curve.points.count {
            let pt = curve.points[idx]
            nodeTempField.stringValue = String(format: "%.0f", pt.tempC)
            nodeRPMField.stringValue = String(format: "%.0f", pt.rpm)
            nodeTempField.isEnabled = true
            nodeRPMField.isEnabled = true
            removePointBtn.isEnabled = curve.points.count > 2
        } else {
            nodeTempField.stringValue = ""
            nodeRPMField.stringValue = ""
            nodeTempField.isEnabled = false
            nodeRPMField.isEnabled = false
            removePointBtn.isEnabled = false
        }
    }

    private func curveFor(profile: FanProfile, domain: ThermalDomain) -> ThermalCurve {
        switch domain {
        case .cpu: return profile.cpuCurve
        case .gpu: return profile.gpuCurve
        case .pmu: return profile.pmuCurve
        case .ssd: return profile.ssdCurve
        default: return profile.cpuCurve
        }
    }

    private func setCurve(_ curve: ThermalCurve, on profile: inout FanProfile, domain: ThermalDomain) {
        switch domain {
        case .cpu: profile.cpuCurve = curve
        case .gpu: profile.gpuCurve = curve
        case .pmu: profile.pmuCurve = curve
        case .ssd: profile.ssdCurve = curve
        default: profile.cpuCurve = curve
        }
    }

    private func buildLayout(in root: NSView) {
        pageTitleLabel.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        pageSubtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        pageSubtitleLabel.textColor = .secondaryLabelColor

        let headerStack = NSStackView(views: [pageTitleLabel, pageSubtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2

        sharePopup.bezelStyle = .rounded
        sharePopup.controlSize = .small
        sharePopup.setContentHuggingPriority(.required, for: .horizontal)

        let topHeaderRow = NSStackView(views: [headerStack, NSView(), sharePopup])
        topHeaderRow.orientation = .horizontal
        topHeaderRow.alignment = .centerY
        topHeaderRow.spacing = 10

        profileSelector.trackingMode = .selectOne
        profileSelector.segmentStyle = .rounded
        profileSelector.target = self
        profileSelector.action = #selector(onProfileChanged)

        for (btn, sel) in [
            (newProfileBtn, #selector(onNewProfile)),
            (duplicateBtn, #selector(onDuplicateProfile)),
            (deleteBtn, #selector(onDeleteProfile)),
            (resetBtn, #selector(onResetProfiles))
        ] {
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.target = self
            btn.action = sel
        }

        let profileRow = NSStackView(views: [profileSelector, NSView(), newProfileBtn, duplicateBtn, deleteBtn, resetBtn])
        profileRow.orientation = .horizontal
        profileRow.alignment = .centerY
        profileRow.spacing = 6

        domainSelector.selectedSegment = 0
        domainSelector.target = self
        domainSelector.action = #selector(onDomainChanged)

        activeBadgeLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        activeBadgeLabel.alignment = .right
        activeBadgeLabel.lineBreakMode = .byTruncatingTail

        let domainRow = NSStackView(views: [domainSelector, NSView(), activeBadgeLabel])
        domainRow.orientation = .horizontal
        domainRow.alignment = .centerY

        // Editor Card
        curveEditor.translatesAutoresizingMaskIntoConstraints = false
        curveEditor.heightAnchor.constraint(greaterThanOrEqualToConstant: 245).isActive = true

        curveEditor.onSelectionChanged = { [weak self] _ in
            guard let self, let state = self.lastState, self.selectedProfileIndex < state.config.profiles.count else { return }
            let curve = self.curveFor(profile: state.config.profiles[self.selectedProfileIndex], domain: self.selectedDomain)
            self.refreshSelectedNodeFields(curve: curve)
        }
        curveEditor.onCurveChanged = { [weak self] updatedCurve, isFinal in
            guard let self, var state = self.lastState, self.selectedProfileIndex < state.config.profiles.count else { return }
            self.setCurve(updatedCurve, on: &state.config.profiles[self.selectedProfileIndex], domain: self.selectedDomain)
            self.lastState = state
            self.refreshSelectedNodeFields(curve: updatedCurve)
            if isFinal {
                self.actionHandler?.applyConfig(state.config)
            }
        }

        for tf in [nodeTempField, nodeRPMField, minRPMField, maxRPMField, rampUpField, rampDownField, comboField] {
            tf.font = VaneUI.monoFont(size: 12, weight: .medium)
            tf.alignment = .right
            tf.controlSize = .small
            tf.delegate = self
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.widthAnchor.constraint(equalToConstant: 66).isActive = true
        }
        for lbl in [nodeTempLabel, nodeRPMLabel, minRPMLabel, maxRPMLabel, rampUpLabel, rampDownLabel, comboLabel] {
            lbl.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            lbl.textColor = .secondaryLabelColor
        }

        addPointBtn.bezelStyle = .rounded
        addPointBtn.controlSize = .small
        addPointBtn.target = self
        addPointBtn.action = #selector(onAddPoint)

        removePointBtn.bezelStyle = .rounded
        removePointBtn.controlSize = .small
        removePointBtn.target = self
        removePointBtn.action = #selector(onRemovePoint)

        let nodeControlsRow = NSStackView(views: [
            nodeTempLabel, nodeTempField,
            nodeRPMLabel, nodeRPMField,
            NSView(),
            addPointBtn, removePointBtn
        ])
        nodeControlsRow.orientation = .horizontal
        nodeControlsRow.alignment = .centerY
        nodeControlsRow.spacing = 8

        let editorInner = NSStackView(views: [curveEditor, nodeControlsRow])
        editorInner.orientation = .vertical
        editorInner.spacing = 8
        editorInner.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(editorInner)
        NSLayoutConstraint.activate([
            editorInner.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 12),
            editorInner.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -12),
            editorInner.topAnchor.constraint(equalTo: editorCard.topAnchor, constant: 10),
            editorInner.bottomAnchor.constraint(equalTo: editorCard.bottomAnchor, constant: -10),
            curveEditor.widthAnchor.constraint(equalTo: editorInner.widthAnchor),
            nodeControlsRow.widthAnchor.constraint(equalTo: editorInner.widthAnchor)
        ])

        // Profile Parameters Card
        func paramPair(_ lbl: NSTextField, _ fld: NSTextField) -> NSStackView {
            let s = NSStackView(views: [lbl, fld])
            s.orientation = .horizontal
            s.alignment = .centerY
            s.spacing = 5
            return s
        }

        let paramsRow = NSStackView(views: [
            paramPair(minRPMLabel, minRPMField),
            paramPair(maxRPMLabel, maxRPMField),
            paramPair(rampUpLabel, rampUpField),
            paramPair(rampDownLabel, rampDownField),
            paramPair(comboLabel, comboField)
        ])
        paramsRow.orientation = .horizontal
        paramsRow.distribution = .equalSpacing
        paramsRow.alignment = .centerY
        paramsRow.translatesAutoresizingMaskIntoConstraints = false
        paramsCard.addSubview(paramsRow)
        NSLayoutConstraint.activate([
            paramsRow.leadingAnchor.constraint(equalTo: paramsCard.leadingAnchor, constant: 14),
            paramsRow.trailingAnchor.constraint(equalTo: paramsCard.trailingAnchor, constant: -14),
            paramsRow.topAnchor.constraint(equalTo: paramsCard.topAnchor, constant: 10),
            paramsRow.bottomAnchor.constraint(equalTo: paramsCard.bottomAnchor, constant: -10)
        ])

        let mainStack = NSStackView(views: [topHeaderRow, profileRow, domainRow, editorCard, paramsCard])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            topHeaderRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            profileRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            domainRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            editorCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            paramsCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard var state = lastState, selectedProfileIndex < state.config.profiles.count else { return }
        var profile = state.config.profiles[selectedProfileIndex]
        var changed = false

        if let tf = obj.object as? NSTextField {
            if tf === nodeTempField || tf === nodeRPMField, let idx = curveEditor.selectedIndex {
                var curve = curveFor(profile: profile, domain: selectedDomain)
                if idx < curve.points.count,
                   let t = Double(nodeTempField.stringValue),
                   let r = Double(nodeRPMField.stringValue) {
                    var pts = curve.points
                    pts[idx] = CurvePoint(
                        tempC: min(105, max(25, t)),
                        rpm: min(profile.maxRPM, max(0, r))
                    )
                    curve = ThermalCurve(points: pts)
                    setCurve(curve, on: &profile, domain: selectedDomain)
                    changed = true
                }
            } else if tf === minRPMField, let v = Double(minRPMField.stringValue) {
                profile.minRPM = max(0, min(profile.maxRPM - 100, v))
                changed = true
            } else if tf === maxRPMField, let v = Double(maxRPMField.stringValue) {
                profile.maxRPM = max(profile.minRPM + 200, min(10000, v))
                changed = true
            } else if tf === rampUpField, let v = Double(rampUpField.stringValue) {
                profile.rampUpPerSec = max(20, min(3000, v))
                changed = true
            } else if tf === rampDownField, let v = Double(rampDownField.stringValue) {
                profile.rampDownPerSec = max(10, min(2000, v))
                changed = true
            } else if tf === comboField, let v = Double(comboField.stringValue) {
                profile.comboWeight = max(0, min(1.0, v))
                changed = true
            }
        }

        if changed {
            state.config.profiles[selectedProfileIndex] = profile
            lastState = state
            actionHandler?.applyConfig(state.config)
            update(state: state)
        }
    }

    @objc private func onProfileChanged() {
        commitPendingEdits()
        selectedProfileIndex = max(0, profileSelector.selectedSegment)
        if let state = actionHandler?.currentUIState() {
            update(state: state)
        }
    }

    @objc private func onDomainChanged() {
        commitPendingEdits()
        let domains: [ThermalDomain] = [.cpu, .gpu, .pmu, .ssd]
        let idx = domainSelector.selectedSegment
        if idx >= 0 && idx < domains.count {
            selectedDomain = domains[idx]
        }
        if let state = actionHandler?.currentUIState() {
            update(state: state)
        }
    }

    @objc private func onAddPoint() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(), selectedProfileIndex < state.config.profiles.count else { return }
        var profile = state.config.profiles[selectedProfileIndex]
        var pts = curveFor(profile: profile, domain: selectedDomain).points
        let newPoint: CurvePoint
        if pts.count >= 2 {
            let i = min(pts.count - 2, max(0, curveEditor.selectedIndex ?? (pts.count / 2 - 1)))
            let a = pts[i]
            let b = pts[i + 1]
            let midT = ((a.tempC + b.tempC) * 0.5).rounded()
            let midR = (((a.rpm + b.rpm) * 0.5) / 50.0).rounded() * 50.0
            newPoint = CurvePoint(tempC: midT, rpm: midR)
        } else {
            newPoint = CurvePoint(tempC: 60, rpm: (profile.minRPM + profile.maxRPM) * 0.5)
        }
        pts.append(newPoint)
        setCurve(ThermalCurve(points: pts), on: &profile, domain: selectedDomain)
        state.config.profiles[selectedProfileIndex] = profile
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onRemovePoint() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(),
              selectedProfileIndex < state.config.profiles.count,
              let idx = curveEditor.selectedIndex else { return }
        var profile = state.config.profiles[selectedProfileIndex]
        var pts = curveFor(profile: profile, domain: selectedDomain).points
        guard pts.count > 2, idx >= 0, idx < pts.count else { return }
        pts.remove(at: idx)
        setCurve(ThermalCurve(points: pts), on: &profile, domain: selectedDomain)
        state.config.profiles[selectedProfileIndex] = profile
        curveEditor.selectNode(at: min(idx, pts.count - 1))
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onNewProfile() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(), selectedProfileIndex < state.config.profiles.count else { return }
        let base = state.config.profiles[selectedProfileIndex]
        let n = state.config.profiles.count + 1
        var copy = base
        copy.id = "custom_\(Int(Date().timeIntervalSince1970) % 100000)"
        copy.displayNameZH = "自定义档位 \(n)"
        copy.displayNameEN = "Custom \(n)"
        copy.descriptionZH = "用户自定义温控曲线"
        copy.descriptionEN = "User custom thermal curve"
        state.config.profiles.append(copy)
        selectedProfileIndex = state.config.profiles.count - 1
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onDuplicateProfile() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(), selectedProfileIndex < state.config.profiles.count else { return }
        var copy = state.config.profiles[selectedProfileIndex]
        copy.id = "\(copy.id)_copy_\(Int(Date().timeIntervalSince1970) % 10000)"
        copy.displayNameZH = "\(copy.displayNameZH) 副本"
        copy.displayNameEN = "\(copy.displayNameEN) Copy"
        state.config.profiles.append(copy)
        selectedProfileIndex = state.config.profiles.count - 1
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onDeleteProfile() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(),
              selectedProfileIndex < state.config.profiles.count,
              state.config.profiles.count > 1 else { return }
        let removed = state.config.profiles.remove(at: selectedProfileIndex)
        if state.config.defaultProfileID == removed.id {
            state.config.defaultProfileID = state.config.profiles[0].id
        }
        selectedProfileIndex = max(0, selectedProfileIndex - 1)
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onResetProfiles() {
        commitPendingEdits()
        actionHandler?.resetProfilesToTopologyDefaults()
        selectedProfileIndex = 0
        if let state = actionHandler?.currentUIState() {
            update(state: state)
        }
    }

    // MARK: - Portable Strategy Share & Import

    private func rebuildShareMenuIfNeeded(languageCode lang: String) {
        guard lastShareMenuLang != lang else { return }
        lastShareMenuLang = lang

        let menu = NSMenu()
        let headerItem = NSMenuItem(title: L10n.text(lang, zh: "分享与导入", en: "Share & Import"), action: nil, keyEquivalent: "")
        menu.addItem(headerItem)

        func addActionItem(_ title: String, action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        addActionItem(
            L10n.text(lang, zh: "复制当前档位分享码 (vane1:…)", en: "Copy Current Profile Share Code (vane1:…)"),
            action: #selector(onCopyProfileShareCode)
        )
        addActionItem(
            L10n.text(lang, zh: "复制完整策略分享码 (含分时段/安全线)", en: "Copy Full Strategy Share Code"),
            action: #selector(onCopyFullStrategyShareCode)
        )
        menu.addItem(.separator())
        addActionItem(
            L10n.text(lang, zh: "从剪贴板导入分享码 / JSON…", en: "Import from Clipboard (Code / JSON)…"),
            action: #selector(onImportFromClipboard)
        )
        menu.addItem(.separator())
        addActionItem(
            L10n.text(lang, zh: "导出当前档位为文件 (.vaneprofile.json)…", en: "Export Current Profile to File…"),
            action: #selector(onExportProfileFile)
        )
        addActionItem(
            L10n.text(lang, zh: "导出完整策略包为文件 (.vaneprofile.json)…", en: "Export Full Strategy Pack to File…"),
            action: #selector(onExportFullStrategyFile)
        )
        addActionItem(
            L10n.text(lang, zh: "从文件导入策略…", en: "Import from File…"),
            action: #selector(onImportFromFile)
        )

        sharePopup.menu = menu
    }

    @objc private func onCopyProfileShareCode() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState(),
              selectedProfileIndex < state.config.profiles.count else { return }
        let lang = state.config.languageCode
        let profile = state.config.profiles[selectedProfileIndex]
        let topo = state.config.topologyOverride ?? state.snapshot.hardware.detectedTopology
        let bundle = StrategyShareCodec.makeSingleProfileBundle(
            profile: profile,
            hardware: state.snapshot.hardware,
            fans: state.snapshot.fans,
            topology: topo
        )
        copyShareCode(bundle: bundle, titleName: L10n.profileName(profile, languageCode: lang), languageCode: lang)
    }

    @objc private func onCopyFullStrategyShareCode() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState() else { return }
        let lang = state.config.languageCode
        let bundle = StrategyShareCodec.makeFullStrategyBundle(
            config: state.config,
            hardware: state.snapshot.hardware,
            fans: state.snapshot.fans
        )
        copyShareCode(
            bundle: bundle,
            titleName: L10n.text(lang, zh: "完整温控策略包（\(state.config.profiles.count) 个档位 + 日程 + 安全线）", en: "Full Thermal Strategy (\(state.config.profiles.count) profiles + schedule + safety)"),
            languageCode: lang
        )
    }

    private func copyShareCode(bundle: VaneShareBundle, titleName: String, languageCode lang: String) {
        do {
            let code = try StrategyShareCodec.encodeShareCode(bundle)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(code, forType: .string)
            showAlert(
                style: .informational,
                title: L10n.text(lang, zh: "已复制便携分享码", en: "Portable Share Code Copied"),
                message: L10n.text(
                    lang,
                    zh: "已将「\(titleName)」复制为 \(code.count) 字符的 vane1 分享码。\n对方在任意型号 Mac 的 Vane 中选择「从剪贴板导入」或执行 `vanectl import` 即可自动适配转速区间并应用。",
                    en: "Copied \"\(titleName)\" as a \(code.count)-char vane1 share code.\nAny other Mac running Vane can import it via Share & Import or `vanectl import` with automatic fan RPM scaling."
                )
            )
        } catch {
            showAlert(
                style: .warning,
                title: L10n.text(lang, zh: "生成分享码失败", en: "Share Export Failed"),
                message: error.localizedDescription
            )
        }
    }

    @objc private func onExportProfileFile() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState(),
              selectedProfileIndex < state.config.profiles.count else { return }
        let profile = state.config.profiles[selectedProfileIndex]
        let topo = state.config.topologyOverride ?? state.snapshot.hardware.detectedTopology
        let bundle = StrategyShareCodec.makeSingleProfileBundle(
            profile: profile,
            hardware: state.snapshot.hardware,
            fans: state.snapshot.fans,
            topology: topo
        )
        exportBundleToFile(bundle, defaultFilename: "\(profile.id).vaneprofile.json", languageCode: state.config.languageCode)
    }

    @objc private func onExportFullStrategyFile() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState() else { return }
        let bundle = StrategyShareCodec.makeFullStrategyBundle(
            config: state.config,
            hardware: state.snapshot.hardware,
            fans: state.snapshot.fans
        )
        exportBundleToFile(bundle, defaultFilename: "vane-strategy.vaneprofile.json", languageCode: state.config.languageCode)
    }

    private func exportBundleToFile(_ bundle: VaneShareBundle, defaultFilename: String, languageCode lang: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = defaultFilename
        panel.canCreateDirectories = true

        guard let win = view.window else { return }
        panel.beginSheetModal(for: win) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try StrategyShareCodec.encodeJSON(bundle)
                try data.write(to: url, options: .atomic)
            } catch {
                self?.showAlert(
                    style: .warning,
                    title: L10n.text(lang, zh: "导出失败", en: "Export Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc private func onImportFromClipboard() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState() else { return }
        let lang = state.config.languageCode
        guard let raw = NSPasteboard.general.string(forType: .string), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showAlert(
                style: .warning,
                title: L10n.text(lang, zh: "剪贴板为空", en: "Clipboard Empty"),
                message: L10n.text(lang, zh: "请先复制一条以 `vane1:` 开头的 Vane 分享码或策略 JSON。", en: "Copy a `vane1:` Vane share code or strategy JSON first.")
            )
            return
        }
        do {
            let bundle = try StrategyShareCodec.decode(raw)
            handleDecodedImportBundle(bundle, currentState: state)
        } catch {
            showAlert(
                style: .warning,
                title: L10n.text(lang, zh: "无法识别剪贴板内容", en: "Unrecognized Share Payload"),
                message: error.localizedDescription
            )
        }
    }

    @objc private func onImportFromFile() {
        commitPendingEdits()
        guard let state = actionHandler?.currentUIState(), let win = view.window else { return }
        let lang = state.config.languageCode
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let bundle = try StrategyShareCodec.decode(data: data)
                self.handleDecodedImportBundle(bundle, currentState: state)
            } catch {
                self.showAlert(
                    style: .warning,
                    title: L10n.text(lang, zh: "导入文件失败", en: "File Import Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    private func handleDecodedImportBundle(_ bundle: VaneShareBundle, currentState state: VaneUIState) {
        let lang = state.config.languageCode
        var overwriteExisting = false

        if bundle.kind == .singleProfile,
           let incoming = bundle.profiles.first,
           state.config.profiles.contains(where: { $0.id == incoming.id }) {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.text(
                lang,
                zh: "发现同名档位「\(incoming.id)」",
                en: "Profile \"\(incoming.id)\" Already Exists"
            )
            alert.informativeText = L10n.text(
                lang,
                zh: "请选择将其作为独立新档位追加，或覆盖本机现有同名档位。",
                en: "Choose whether to add this as a new copy or overwrite the existing local profile."
            )
            alert.addButton(withTitle: L10n.text(lang, zh: "作为新档位添加", en: "Add as New"))
            alert.addButton(withTitle: L10n.text(lang, zh: "覆盖现有档位", en: "Overwrite"))
            alert.addButton(withTitle: L10n.text(lang, zh: "取消", en: "Cancel"))

            let res = alert.runModal()
            if res == .alertThirdButtonReturn {
                return
            }
            overwriteExisting = (res == .alertSecondButtonReturn)
        } else if bundle.kind == .fullStrategy {
            let alert = NSAlert()
            alert.alertStyle = .informational
            let sourceLabel = bundle.sourceModelIdentifier ?? bundle.sourceTopology.displayNameEN
            alert.messageText = L10n.text(lang, zh: "导入完整策略包？", en: "Import Full Strategy Pack?")
            alert.informativeText = L10n.text(
                lang,
                zh: "来源机型：\(sourceLabel)（\(bundle.profiles.count) 个档位 · \(bundle.schedules?.count ?? 0) 条分时段规则）。导入将替换当前档位曲线与排程，并自动按本机风扇转速范围缩放。",
                en: "Source: \(sourceLabel) (\(bundle.profiles.count) profiles · \(bundle.schedules?.count ?? 0) schedule rules). Importing replaces current profiles & schedules and automatically scales RPM bounds for this Mac."
            )
            alert.addButton(withTitle: L10n.text(lang, zh: "确认导入", en: "Import Strategy"))
            alert.addButton(withTitle: L10n.text(lang, zh: "取消", en: "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        do {
            let applied = try StrategyShareCodec.apply(
                bundle,
                to: state.config,
                targetHardware: state.snapshot.hardware,
                targetFans: state.snapshot.fans,
                adaptToHardware: true,
                overwriteExistingProfile: overwriteExisting
            )
            actionHandler?.applyConfig(applied.config)
            if let firstID = applied.importedProfileIDs.first,
               let newIdx = applied.config.profiles.firstIndex(where: { $0.id == firstID }) {
                selectedProfileIndex = newIdx
            }
            if let latest = actionHandler?.currentUIState() {
                update(state: latest)
            }
            let adaptNote = applied.adaptedBounds
                ? L10n.text(lang, zh: "\n已自动按本机风扇转速区间重映射曲线。", en: "\nRPM curves were automatically scaled to match this Mac's fan bounds.")
                : ""
            showAlert(
                style: .informational,
                title: L10n.text(lang, zh: "导入成功", en: "Import Complete"),
                message: L10n.text(
                    lang,
                    zh: "已导入档位：\(applied.importedProfileIDs.joined(separator: ", "))\(adaptNote)",
                    en: "Imported profile(s): \(applied.importedProfileIDs.joined(separator: ", "))\(adaptNote)"
                )
            )
        } catch {
            showAlert(
                style: .warning,
                title: L10n.text(lang, zh: "导入失败", en: "Import Failed"),
                message: error.localizedDescription
            )
        }
    }

    private func showAlert(style: NSAlert.Style, title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
