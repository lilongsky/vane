import AppKit
import VaneCore

final class DashboardPageVC: NSViewController {
    private weak var actionHandler: VaneUIActionHandling?

    private let pageTitleLabel = NSTextField(labelWithString: "")
    private let pageSubtitleLabel = NSTextField(labelWithString: "")

    private let hardwareCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let chipTitleLabel = NSTextField(labelWithString: "")
    private let topologyMetaLabel = NSTextField(labelWithString: "")
    private let helperStatusBadge = NSTextField(labelWithString: "")
    private let installHelperBtn = NSButton(title: "", target: nil, action: nil)
    private let uninstallHelperBtn = NSButton(title: "", target: nil, action: nil)
    private let restoreAutoBtn = NSButton(title: "", target: nil, action: nil)

    private struct DomainCardRefs {
        let card: HIGCardView
        let title: NSTextField
        let value: NSTextField
        let subtitle: NSTextField
    }
    private var domainCards: [DomainCardRefs] = []

    private let chartCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let chartTitleLabel = NSTextField(labelWithString: "")
    private let chartFanReadoutLabel = NSTextField(labelWithString: "")
    private let sparklineView = SparklineView()

    private let explainCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let explainTitleLabel = NSTextField(labelWithString: "")
    private let explainDriverPill = NSTextField(labelWithString: "")
    private var equationValues: [NSTextField] = []
    private var equationCaptions: [NSTextField] = []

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

    func update(state: VaneUIState) {
        let lang = state.config.languageCode
        let snap = state.snapshot
        let dec = state.decision
        let topo = state.config.topologyOverride ?? snap.hardware.detectedTopology

        pageTitleLabel.stringValue = L10n.text(lang, zh: "热控概览", en: "Thermal Dashboard")
        pageSubtitleLabel.stringValue = L10n.text(
            lang,
            zh: "实时多域传感器融合、60 秒双轴轨迹与控制决策可解释拆解",
            en: "Live multi-domain sensor fusion, 60s dual-axis telemetry & decision breakdown"
        )

        chipTitleLabel.stringValue = "\(snap.hardware.machineName) · \(snap.hardware.chipName) (\(snap.hardware.coreCount)C)"
        let powerText = L10n.powerLabel(snap.powerSource, lowPower: snap.lowPowerMode, languageCode: lang)
        topologyMetaLabel.stringValue = "\(snap.hardware.modelIdentifier) · \(L10n.topologyName(topo, languageCode: lang)) · \(powerText)"

        let installedOnDisk = HelperInstaller.isInstalledOnDisk
        let msgLower = state.helperStatus.message.lowercased()
        let hasFailure = msgLower.contains("err") || msgLower.contains("fail")
        let needsUpgrade = msgLower.contains("upgrade")
        if state.helperStatus.reachable && !hasFailure && !needsUpgrade {
            helperStatusBadge.stringValue = L10n.text(
                lang,
                zh: "● Helper v\(state.helperStatus.version) 已就绪",
                en: "● Helper v\(state.helperStatus.version) Connected"
            )
            helperStatusBadge.textColor = VaneUI.accessibleGreen
        } else if state.helperStatus.reachable && needsUpgrade {
            helperStatusBadge.stringValue = L10n.text(
                lang,
                zh: "● Helper v\(state.helperStatus.version) 可用（建议升级）",
                en: "● Helper v\(state.helperStatus.version) Connected (Upgrade Suggested)"
            )
            helperStatusBadge.textColor = VaneUI.accessibleAmber
        } else if state.helperStatus.reachable && hasFailure {
            helperStatusBadge.stringValue = L10n.text(
                lang,
                zh: "● Helper 指令异常: \(state.helperStatus.message)",
                en: "● Helper Error: \(state.helperStatus.message)"
            )
            helperStatusBadge.textColor = VaneUI.accessibleRed
        } else if installedOnDisk {
            helperStatusBadge.stringValue = L10n.text(
                lang,
                zh: "● Helper 已安装但未连接 (只读监控)",
                en: "● Helper Installed, Unreachable (Read-Only)"
            )
            helperStatusBadge.textColor = VaneUI.accessibleOrange
        } else {
            helperStatusBadge.stringValue = L10n.text(
                lang,
                zh: "● Helper 未安装 (只读监控)",
                en: "● Helper Not Installed (Read-Only)"
            )
            helperStatusBadge.textColor = VaneUI.accessibleOrange
        }

        installHelperBtn.title = (installedOnDisk || needsUpgrade)
            ? L10n.text(lang, zh: "升级 / 修复", en: "Repair / Upgrade")
            : L10n.text(lang, zh: "安装 Helper", en: "Install Helper")
        installHelperBtn.isHidden = state.helperStatus.reachable && !needsUpgrade && !hasFailure
        uninstallHelperBtn.title = L10n.text(lang, zh: "卸载 Helper", en: "Uninstall")
        uninstallHelperBtn.isHidden = !installedOnDisk
        restoreAutoBtn.title = L10n.text(lang, zh: "恢复苹果自动", en: "Restore Apple Auto")

        // 5 Domain Thermal Cards
        let cardSpecs: [(String, Double, String)] = [
            (
                L10n.text(lang, zh: "CPU 热点", en: "CPU Hotspot"),
                snap.cpuHot,
                L10n.text(lang, zh: String(format: "均值 %.1f° / E核 %.1f°", snap.cpuAverage, snap.cpuEfficiencyMax), en: String(format: "Avg %.1f° / E %.1f°", snap.cpuAverage, snap.cpuEfficiencyMax))
            ),
            (
                L10n.text(lang, zh: "GPU 热点", en: "GPU Hotspot"),
                snap.gpuHot,
                L10n.text(lang, zh: String(format: "均值 %.1f°C", snap.gpuAverage), en: String(format: "Avg %.1f°C", snap.gpuAverage))
            ),
            (
                L10n.text(lang, zh: "PMU 供电", en: "PMU VRM"),
                snap.pmuMax,
                {
                    if let die = snap.pmuDieMax, die > snap.pmuMax + 1.0 {
                        return L10n.text(
                            lang,
                            zh: String(format: "供电等效 · 裸片 %.0f°C", die),
                            en: String(format: "VRM Equiv · Die %.0f°C", die)
                        )
                    }
                    return L10n.text(lang, zh: "电源管理峰值", en: "Power Delivery Peak")
                }()
            ),
            (
                L10n.text(lang, zh: "SSD 闪存", en: "SSD NAND"),
                snap.ssdMax,
                L10n.text(lang, zh: "主控与颗粒", en: "Controller & NAND")
            ),
            (
                L10n.text(lang, zh: "机身 / 进风", en: "Skin / Intake"),
                (snap.hasSkinTelemetry && snap.skinTemp > 0)
                    ? snap.skinTemp
                    : (snap.hasAmbientTelemetry ? snap.ambientTemp : .nan),
                {
                    if snap.hasSkinTelemetry && snap.skinTemp > 0 {
                        return snap.hasAmbientTelemetry
                            ? L10n.text(lang, zh: String(format: "进风 %.1f°C", snap.ambientTemp), en: String(format: "Ambient %.1f°C", snap.ambientTemp))
                            : L10n.text(lang, zh: "无进风探头", en: "No Intake Sensor")
                    }
                    if snap.hasAmbientTelemetry {
                        return L10n.text(lang, zh: "进风实测", en: "Intake Sensor")
                    }
                    return L10n.text(lang, zh: "无进风探头", en: "No Intake Sensor")
                }()
            )
        ]

        for (idx, spec) in cardSpecs.enumerated() where idx < domainCards.count {
            domainCards[idx].title.stringValue = spec.0
            domainCards[idx].value.stringValue = spec.1.isFinite ? L10n.formatTemp(spec.1) : "--°C"
            domainCards[idx].value.textColor = idx == 4 ? .labelColor : VaneUI.thermalColor(for: spec.1)
            domainCards[idx].subtitle.stringValue = spec.2
        }

        // Sparkline
        chartTitleLabel.stringValue = L10n.text(lang, zh: "60 秒温度与风扇转速轨迹", en: "60-Second Thermal & Fan Trajectory")
        if let firstFan = snap.fans.first {
            let fanName = L10n.fanDisplayName(firstFan.label, index: firstFan.index, languageCode: lang)
            let target = dec.perFanTargetRPM.first ?? firstFan.targetRPM
            let modeStr = firstFan.mode == .manual
                ? L10n.text(lang, zh: "Vane 接管", en: "Vane Active")
                : L10n.text(lang, zh: "苹果自动", en: "Apple Auto")
            chartFanReadoutLabel.stringValue = "\(fanName): \(L10n.formatRPM(firstFan.actualRPM)) → \(L10n.formatRPM(target)) [\(modeStr)]"
        } else {
            chartFanReadoutLabel.stringValue = L10n.text(
                lang,
                zh: String(format: "被动散热 · 热裕度 %.1f°C", dec.coolingHeadroomC),
                en: String(format: "Passive · Headroom %.1f°C", dec.coolingHeadroomC)
            )
        }
        let maxFanRPM = snap.fans.map(\.maxRPM).max() ?? 4900
        sparklineView.update(samples: state.history, maxRPMScale: maxFanRPM, languageCode: lang)

        // Explainability strip
        explainTitleLabel.stringValue = L10n.text(lang, zh: "决策依据拆解", en: "Decision Explainability Breakdown")
        let driverStr = L10n.driverLabel(dec.primaryDriver, languageCode: lang)
        let profileStr = L10n.decisionProfileName(dec, languageCode: lang)
        explainDriverPill.stringValue = L10n.text(
            lang,
            zh: "主驱源: \(driverStr) · 档位: \(profileStr)",
            en: "Driver: \(driverStr) · Profile: \(profileStr)"
        )
        explainDriverPill.textColor = dec.safetyActive ? VaneUI.accessibleRed : VaneUI.profileAccentColor(for: dec.activeProfileID)

        let rawPeak = max(dec.rawCPUHotC, dec.rawGPUHotC)
        let effPeak = max(dec.effectiveCPUC, dec.effectiveGPUC)
        let targetRPM = dec.perFanTargetRPM.first ?? 0

        let eqItems: [(String, String)] = [
            (L10n.formatTemp(rawPeak), L10n.text(lang, zh: "原始热点", en: "Raw Hotspot")),
            (String(format: "+%.1f°C", dec.comboBoostC), L10n.text(lang, zh: "联合加成", en: "Combo Boost")),
            (String(format: "+%.1f°C", dec.derivativeBoostC), L10n.text(lang, zh: "温升前馈", en: "dT/dt Feedfwd")),
            (String(format: "+%.1f°C", dec.soakBoostC), L10n.text(lang, zh: "热饱和", en: "Thermal Soak")),
            (String(format: "%+.1f°C", dec.ambientDeltaC), L10n.text(lang, zh: "室温补偿", en: "Ambient")),
            (L10n.formatTemp(effPeak), L10n.text(lang, zh: "有效温度", en: "Effective")),
            (topo == .fanlessPassive ? String(format: "%.1f°C", dec.coolingHeadroomC) : L10n.formatRPM(targetRPM),
             topo == .fanlessPassive ? L10n.text(lang, zh: "散热裕度", en: "Headroom") : L10n.text(lang, zh: "目标转速", en: "Target RPM"))
        ]
        for (i, item) in eqItems.enumerated() where i < equationValues.count {
            equationValues[i].stringValue = item.0
            equationCaptions[i].stringValue = item.1
        }
    }

    private func buildLayout(in root: NSView) {
        pageTitleLabel.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        pageSubtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        pageSubtitleLabel.textColor = VaneUI.accessibleSecondaryText

        let headerStack = NSStackView(views: [pageTitleLabel, pageSubtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2

        // Hardware Card
        chipTitleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        topologyMetaLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        topologyMetaLabel.textColor = VaneUI.accessibleSecondaryText
        helperStatusBadge.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)

        let hwInfoCol = NSStackView(views: [chipTitleLabel, topologyMetaLabel, helperStatusBadge])
        hwInfoCol.orientation = .vertical
        hwInfoCol.alignment = .leading
        hwInfoCol.spacing = 3

        installHelperBtn.bezelStyle = .rounded
        installHelperBtn.controlSize = .regular
        installHelperBtn.target = self
        installHelperBtn.action = #selector(onInstallHelper)

        uninstallHelperBtn.bezelStyle = .rounded
        uninstallHelperBtn.controlSize = .regular
        uninstallHelperBtn.target = self
        uninstallHelperBtn.action = #selector(onUninstallHelper)

        restoreAutoBtn.bezelStyle = .rounded
        restoreAutoBtn.controlSize = .regular
        restoreAutoBtn.target = self
        restoreAutoBtn.action = #selector(onRestoreAuto)

        let hwButtons = NSStackView(views: [installHelperBtn, uninstallHelperBtn, restoreAutoBtn])
        hwButtons.orientation = .horizontal
        hwButtons.spacing = 8

        let hwRow = NSStackView(views: [hwInfoCol, NSView(), hwButtons])
        hwRow.orientation = .horizontal
        hwRow.alignment = .centerY
        hwRow.translatesAutoresizingMaskIntoConstraints = false
        hardwareCard.addSubview(hwRow)
        NSLayoutConstraint.activate([
            hwRow.leadingAnchor.constraint(equalTo: hardwareCard.leadingAnchor, constant: 14),
            hwRow.trailingAnchor.constraint(equalTo: hardwareCard.trailingAnchor, constant: -14),
            hwRow.topAnchor.constraint(equalTo: hardwareCard.topAnchor, constant: 12),
            hwRow.bottomAnchor.constraint(equalTo: hardwareCard.bottomAnchor, constant: -12)
        ])

        // Domain Grid (5 cards)
        let domainsGrid = NSStackView()
        domainsGrid.orientation = .horizontal
        domainsGrid.distribution = .fillEqually
        domainsGrid.spacing = 10
        domainsGrid.translatesAutoresizingMaskIntoConstraints = false

        for _ in 0..<5 {
            let card = HIGCardView(cornerRadius: 10, fillsBackground: true)
            let title = NSTextField(labelWithString: "")
            title.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            title.textColor = VaneUI.accessibleSecondaryText

            let value = NSTextField(labelWithString: "--°C")
            value.font = VaneUI.monoFont(size: 20, weight: .bold)

            let sub = NSTextField(labelWithString: "")
            sub.font = VaneUI.monoFont(size: 10.5, weight: .regular)
            sub.textColor = VaneUI.accessibleMutedText
            sub.lineBreakMode = .byTruncatingTail

            let col = NSStackView(views: [title, value, sub])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 4
            col.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(col)
            NSLayoutConstraint.activate([
                col.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 11),
                col.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
                col.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                col.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
            ])
            domainsGrid.addArrangedSubview(card)
            domainCards.append(DomainCardRefs(card: card, title: title, value: value, subtitle: sub))
        }

        // Sparkline Card
        chartTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        chartFanReadoutLabel.font = VaneUI.monoFont(size: 12, weight: .semibold)
        chartFanReadoutLabel.textColor = VaneUI.accessibleSecondaryText
        chartFanReadoutLabel.alignment = .right

        let chartTop = NSStackView(views: [chartTitleLabel, NSView(), chartFanReadoutLabel])
        chartTop.orientation = .horizontal
        chartTop.alignment = .centerY

        sparklineView.translatesAutoresizingMaskIntoConstraints = false
        sparklineView.heightAnchor.constraint(greaterThanOrEqualToConstant: 185).isActive = true

        let chartStack = NSStackView(views: [chartTop, sparklineView])
        chartStack.orientation = .vertical
        chartStack.spacing = 8
        chartStack.translatesAutoresizingMaskIntoConstraints = false
        chartCard.addSubview(chartStack)
        NSLayoutConstraint.activate([
            chartStack.leadingAnchor.constraint(equalTo: chartCard.leadingAnchor, constant: 14),
            chartStack.trailingAnchor.constraint(equalTo: chartCard.trailingAnchor, constant: -14),
            chartStack.topAnchor.constraint(equalTo: chartCard.topAnchor, constant: 12),
            chartStack.bottomAnchor.constraint(equalTo: chartCard.bottomAnchor, constant: -10),
            chartTop.widthAnchor.constraint(equalTo: chartStack.widthAnchor),
            sparklineView.widthAnchor.constraint(equalTo: chartStack.widthAnchor)
        ])

        // Explainability Strip Card
        explainTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        explainDriverPill.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        explainDriverPill.alignment = .right

        let explainTop = NSStackView(views: [explainTitleLabel, NSView(), explainDriverPill])
        explainTop.orientation = .horizontal
        explainTop.alignment = .centerY

        let eqRow = NSStackView()
        eqRow.orientation = .horizontal
        eqRow.distribution = .fill
        eqRow.alignment = .centerY
        eqRow.spacing = 6

        let operators = ["+", "+", "+", "+", "=", "→", ""]
        for i in 0..<7 {
            let valLbl = NSTextField(labelWithString: "--")
            valLbl.font = VaneUI.monoFont(size: 13.5, weight: i >= 5 ? .bold : .semibold)
            valLbl.alignment = .center
            if i == 5 { valLbl.textColor = VaneUI.accessibleOrange }
            if i == 6 { valLbl.textColor = VaneUI.accessibleGreen }

            let capLbl = NSTextField(labelWithString: "")
            capLbl.font = NSFont.systemFont(ofSize: 10, weight: .medium)
            capLbl.textColor = VaneUI.accessibleSecondaryText
            capLbl.alignment = .center

            let termCol = NSStackView(views: [valLbl, capLbl])
            termCol.orientation = .vertical
            termCol.alignment = .centerX
            termCol.spacing = 2
            termCol.setContentHuggingPriority(.defaultLow, for: .horizontal)

            equationValues.append(valLbl)
            equationCaptions.append(capLbl)
            eqRow.addArrangedSubview(termCol)

            if !operators[i].isEmpty {
                let opLbl = NSTextField(labelWithString: operators[i])
                opLbl.font = VaneUI.monoFont(size: 13, weight: .semibold)
                opLbl.textColor = VaneUI.accessibleSecondaryText
                opLbl.setContentHuggingPriority(.required, for: .horizontal)
                eqRow.addArrangedSubview(opLbl)
            }
        }
        eqRow.distribution = .equalSpacing

        let explainInner = NSStackView(views: [explainTop, eqRow])
        explainInner.orientation = .vertical
        explainInner.spacing = 10
        explainInner.translatesAutoresizingMaskIntoConstraints = false
        explainCard.addSubview(explainInner)
        NSLayoutConstraint.activate([
            explainInner.leadingAnchor.constraint(equalTo: explainCard.leadingAnchor, constant: 14),
            explainInner.trailingAnchor.constraint(equalTo: explainCard.trailingAnchor, constant: -14),
            explainInner.topAnchor.constraint(equalTo: explainCard.topAnchor, constant: 11),
            explainInner.bottomAnchor.constraint(equalTo: explainCard.bottomAnchor, constant: -11),
            explainTop.widthAnchor.constraint(equalTo: explainInner.widthAnchor),
            eqRow.widthAnchor.constraint(equalTo: explainInner.widthAnchor)
        ])

        let mainStack = NSStackView(views: [headerStack, hardwareCard, domainsGrid, chartCard, explainCard])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 12
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            hardwareCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            domainsGrid.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            chartCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            explainCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    @objc private func onInstallHelper() {
        actionHandler?.installPrivilegedHelper()
    }

    @objc private func onUninstallHelper() {
        actionHandler?.uninstallPrivilegedHelper()
    }

    @objc private func onRestoreAuto() {
        actionHandler?.restoreAppleAutomatic()
    }
}
