import AppKit
import VaneCore

final class SchedulePageVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private weak var actionHandler: VaneUIActionHandling?

    private let pageTitleLabel = NSTextField(labelWithString: "")
    private let pageSubtitleLabel = NSTextField(labelWithString: "")

    private let modeSelector = NSSegmentedControl()
    private let fixedProfilePopup = NSPopUpButton()

    private let timelineCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let timelineTitleLabel = NSTextField(labelWithString: "")
    private let validationBadgeLabel = NSTextField(labelWithString: "")
    private let timelineView = TimelineRibbonView()

    private let tableCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let addRuleBtn = NSButton(title: "+", target: nil, action: nil)
    private let removeRuleBtn = NSButton(title: "−", target: nil, action: nil)
    private let resetRulesBtn = NSButton(title: "", target: nil, action: nil)
    private let tableHintLabel = NSTextField(labelWithString: "")

    private var lastState: VaneUIState?
    private var lastPopupSignature: String?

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
        let prevSchedules = lastState?.config.schedules
        let prevProfiles = lastState?.config.profiles
        let prevLang = lastState?.config.languageCode
        lastState = state

        let lang = state.config.languageCode
        pageTitleLabel.stringValue = L10n.text(lang, zh: "24 小时分时段日程", en: "24-Hour Smart Schedule")
        pageSubtitleLabel.stringValue = L10n.text(
            lang,
            zh: "按昼夜与工作日/周末自动切换温控档位，支持跨夜时段 (如 23:30 → 08:00)",
            en: "Automatically switch fan profiles by time & day, with overnight wraparound (e.g. 23:30 → 08:00)"
        )

        if modeSelector.segmentCount != 3 || prevLang != lang {
            modeSelector.segmentCount = 3
            modeSelector.setLabel(L10n.text(lang, zh: "智能分时段", en: "Smart Schedule"), forSegment: 0)
            modeSelector.setLabel(L10n.text(lang, zh: "固定档位", en: "Fixed Profile"), forSegment: 1)
            modeSelector.setLabel(L10n.text(lang, zh: "苹果自动", en: "Apple Auto"), forSegment: 2)
        }
        let targetSegment: Int
        switch state.config.controlMode {
        case .smartSchedule: targetSegment = 0
        case .fixedProfile: targetSegment = 1
        case .appleAutomatic: targetSegment = 2
        }
        if modeSelector.selectedSegment != targetSegment {
            modeSelector.selectedSegment = targetSegment
        }

        let popupSig = "\(lang)|" + state.config.profiles.map { "\($0.id):\($0.displayNameZH):\($0.displayNameEN)" }.joined(separator: ",")
        if lastPopupSignature != popupSig {
            lastPopupSignature = popupSig
            fixedProfilePopup.removeAllItems()
            for p in state.config.profiles {
                fixedProfilePopup.addItem(withTitle: L10n.profileName(p, languageCode: lang))
                fixedProfilePopup.lastItem?.representedObject = p.id
            }
        }
        if let idx = state.config.profiles.firstIndex(where: { $0.id == state.config.fixedProfileID }),
           fixedProfilePopup.indexOfSelectedItem != idx {
            fixedProfilePopup.selectItem(at: idx)
        }
        fixedProfilePopup.isHidden = (state.config.controlMode != .fixedProfile)

        timelineTitleLabel.stringValue = L10n.text(lang, zh: "全天覆盖时间轴", en: "24-Hour Coverage Timeline")
        timelineView.update(
            rules: state.config.schedules,
            profiles: state.config.profiles,
            now: state.snapshot.timestamp,
            languageCode: lang
        )

        let validation = TimelineRibbonView.validate(rules: state.config.schedules)
        if validation.isValid {
            validationBadgeLabel.stringValue = L10n.text(lang, zh: "✓ 24h 全覆盖无冲突", en: "✓ 24h Full Coverage")
            validationBadgeLabel.textColor = VaneUI.accessibleGreen
        } else {
            let gaps = max(validation.weekdayUncoveredMinutes, validation.weekendUncoveredMinutes)
            if validation.overlapMinutes > 0 {
                validationBadgeLabel.stringValue = L10n.text(
                    lang,
                    zh: "⚠ 存在规则重叠 (\(validation.overlapMinutes)m)",
                    en: "⚠ Overlapping rules (\(validation.overlapMinutes)m)"
                )
            } else {
                validationBadgeLabel.stringValue = L10n.text(
                    lang,
                    zh: "⚠ 未覆盖时段 (\(gaps)m，将回退默认)",
                    en: "⚠ Uncovered gap (\(gaps)m, uses default)"
                )
            }
            validationBadgeLabel.textColor = VaneUI.accessibleOrange
        }

        updateTableHeaders(languageCode: lang)
        addRuleBtn.title = L10n.text(lang, zh: "+ 添加时段", en: "+ Add Rule")
        removeRuleBtn.title = L10n.text(lang, zh: "− 删除", en: "− Remove")
        resetRulesBtn.title = L10n.text(lang, zh: "恢复默认", en: "Reset Defaults")
        tableHintLabel.stringValue = L10n.text(
            lang,
            zh: "提示：结束时间早于开始时间即表示跨夜时段",
            en: "Tip: An end time earlier than start time wraps overnight"
        )

        let tableDataChanged = prevSchedules != state.config.schedules
            || prevProfiles != state.config.profiles
            || prevLang != lang
            || tableView.numberOfRows != state.config.schedules.count
        if !isEditingText && tableDataChanged {
            let selectedRow = tableView.selectedRow
            tableView.reloadData()
            if selectedRow >= 0 && selectedRow < state.config.schedules.count {
                tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
            }
        }
        removeRuleBtn.isEnabled = tableView.selectedRow >= 0 && state.config.schedules.count > 1
    }

    private func updateTableHeaders(languageCode lang: String) {
        let titles = [
            L10n.text(lang, zh: "开始时间", en: "Start"),
            L10n.text(lang, zh: "结束时间", en: "End"),
            L10n.text(lang, zh: "生效日期", en: "Days"),
            L10n.text(lang, zh: "目标档位", en: "Profile")
        ]
        for (i, col) in tableView.tableColumns.enumerated() where i < titles.count {
            col.title = titles[i]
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

        modeSelector.trackingMode = .selectOne
        modeSelector.target = self
        modeSelector.action = #selector(onModeChanged)

        fixedProfilePopup.target = self
        fixedProfilePopup.action = #selector(onFixedProfileChanged)

        let modeRow = NSStackView(views: [modeSelector, fixedProfilePopup, NSView()])
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY
        modeRow.spacing = 10

        // Timeline Card
        timelineTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        validationBadgeLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        validationBadgeLabel.alignment = .right

        let tlHeader = NSStackView(views: [timelineTitleLabel, NSView(), validationBadgeLabel])
        tlHeader.orientation = .horizontal
        tlHeader.alignment = .centerY

        timelineView.translatesAutoresizingMaskIntoConstraints = false
        timelineView.heightAnchor.constraint(equalToConstant: 112).isActive = true

        let tlInner = NSStackView(views: [tlHeader, timelineView])
        tlInner.orientation = .vertical
        tlInner.spacing = 6
        tlInner.translatesAutoresizingMaskIntoConstraints = false
        timelineCard.addSubview(tlInner)
        NSLayoutConstraint.activate([
            tlInner.leadingAnchor.constraint(equalTo: timelineCard.leadingAnchor, constant: 14),
            tlInner.trailingAnchor.constraint(equalTo: timelineCard.trailingAnchor, constant: -14),
            tlInner.topAnchor.constraint(equalTo: timelineCard.topAnchor, constant: 10),
            tlInner.bottomAnchor.constraint(equalTo: timelineCard.bottomAnchor, constant: -10),
            tlHeader.widthAnchor.constraint(equalTo: tlInner.widthAnchor),
            timelineView.widthAnchor.constraint(equalTo: tlInner.widthAnchor)
        ])

        // Table Card
        let colSpecs: [(String, CGFloat)] = [
            ("start", 110),
            ("end", 110),
            ("days", 145),
            ("profile", 210)
        ]
        for (id, width) in colSpecs {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.width = width
            col.minWidth = 85
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 28
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        addRuleBtn.bezelStyle = .rounded
        addRuleBtn.controlSize = .small
        addRuleBtn.target = self
        addRuleBtn.action = #selector(onAddRule)

        removeRuleBtn.bezelStyle = .rounded
        removeRuleBtn.controlSize = .small
        removeRuleBtn.target = self
        removeRuleBtn.action = #selector(onRemoveRule)

        resetRulesBtn.bezelStyle = .rounded
        resetRulesBtn.controlSize = .small
        resetRulesBtn.target = self
        resetRulesBtn.action = #selector(onResetRules)

        tableHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        tableHintLabel.textColor = .secondaryLabelColor

        let tableFooter = NSStackView(views: [addRuleBtn, removeRuleBtn, resetRulesBtn, NSView(), tableHintLabel])
        tableFooter.orientation = .horizontal
        tableFooter.alignment = .centerY
        tableFooter.spacing = 8

        let tableInner = NSStackView(views: [scrollView, tableFooter])
        tableInner.orientation = .vertical
        tableInner.spacing = 10
        tableInner.translatesAutoresizingMaskIntoConstraints = false
        tableCard.addSubview(tableInner)
        NSLayoutConstraint.activate([
            tableInner.leadingAnchor.constraint(equalTo: tableCard.leadingAnchor, constant: 12),
            tableInner.trailingAnchor.constraint(equalTo: tableCard.trailingAnchor, constant: -12),
            tableInner.topAnchor.constraint(equalTo: tableCard.topAnchor, constant: 10),
            tableInner.bottomAnchor.constraint(equalTo: tableCard.bottomAnchor, constant: -10),
            scrollView.widthAnchor.constraint(equalTo: tableInner.widthAnchor),
            tableFooter.widthAnchor.constraint(equalTo: tableInner.widthAnchor)
        ])

        let mainStack = NSStackView(views: [headerStack, modeRow, timelineCard, tableCard])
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
            modeRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            timelineCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            tableCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        lastState?.config.schedules.count ?? 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let count = lastState?.config.schedules.count ?? 0
        removeRuleBtn.isEnabled = tableView.selectedRow >= 0 && count > 1
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let state = lastState, row < state.config.schedules.count, let col = tableColumn else { return nil }
        let rule = state.config.schedules[row]
        let lang = state.config.languageCode

        switch col.identifier.rawValue {
        case "start", "end":
            let tf = NSTextField()
            tf.isBordered = false
            tf.drawsBackground = false
            tf.font = VaneUI.monoFont(size: 12, weight: .medium)
            tf.stringValue = L10n.formatMinute(col.identifier.rawValue == "start" ? rule.startMinute : rule.endMinute)
            tf.tag = row * 10 + (col.identifier.rawValue == "start" ? 1 : 2)
            tf.delegate = self
            return tf

        case "days":
            let pop = NSPopUpButton()
            pop.isBordered = false
            pop.font = NSFont.systemFont(ofSize: 12)
            for filter in DayFilter.allCases {
                pop.addItem(withTitle: L10n.dayFilterName(filter, languageCode: lang))
                pop.lastItem?.representedObject = filter.rawValue
            }
            if let idx = DayFilter.allCases.firstIndex(of: rule.days) {
                pop.selectItem(at: idx)
            }
            pop.tag = row
            pop.target = self
            pop.action = #selector(onRowDaysChanged(_:))
            return pop

        case "profile":
            let pop = NSPopUpButton()
            pop.isBordered = false
            pop.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            for p in state.config.profiles {
                pop.addItem(withTitle: L10n.profileName(p, languageCode: lang))
                pop.lastItem?.representedObject = p.id
            }
            if let idx = state.config.profiles.firstIndex(where: { $0.id == rule.profileID }) {
                pop.selectItem(at: idx)
            }
            pop.tag = row
            pop.target = self
            pop.action = #selector(onRowProfileChanged(_:))
            return pop

        default:
            return nil
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField, var state = lastState else { return }
        let row = tf.tag / 10
        let fieldKind = tf.tag % 10
        guard row >= 0, row < state.config.schedules.count else { return }

        guard let mins = L10n.parseMinute(tf.stringValue) else {
            let old = fieldKind == 1 ? state.config.schedules[row].startMinute : state.config.schedules[row].endMinute
            tf.stringValue = L10n.formatMinute(old)
            return
        }

        if fieldKind == 1 {
            state.config.schedules[row].startMinute = mins
        } else {
            state.config.schedules[row].endMinute = mins
        }
        lastState = state
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onRowDaysChanged(_ sender: NSPopUpButton) {
        commitPendingEdits()
        guard var state = lastState, sender.tag >= 0, sender.tag < state.config.schedules.count,
              let raw = sender.selectedItem?.representedObject as? String,
              let filter = DayFilter(rawValue: raw) else { return }
        state.config.schedules[sender.tag].days = filter
        lastState = state
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onRowProfileChanged(_ sender: NSPopUpButton) {
        commitPendingEdits()
        guard var state = lastState, sender.tag >= 0, sender.tag < state.config.schedules.count,
              let pid = sender.selectedItem?.representedObject as? String else { return }
        state.config.schedules[sender.tag].profileID = pid
        lastState = state
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onModeChanged() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        switch modeSelector.selectedSegment {
        case 0:
            state.config.controlMode = .smartSchedule
            actionHandler?.clearTimedOverride()
        case 1:
            state.config.controlMode = .fixedProfile
            actionHandler?.clearTimedOverride()
        case 2:
            state.config.controlMode = .appleAutomatic
            actionHandler?.restoreAppleAutomatic()
        default: break
        }
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onFixedProfileChanged() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState(),
              let pid = fixedProfilePopup.selectedItem?.representedObject as? String else { return }
        state.config.fixedProfileID = pid
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onAddRule() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        let defaultID = state.config.profiles.first?.id ?? "day_balanced"
        let newRule = ScheduleRule(startMinute: 12 * 60, endMinute: 14 * 60, days: .weekday, profileID: defaultID)
        state.config.schedules.append(newRule)
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onRemoveRule() {
        commitPendingEdits()
        guard var state = actionHandler?.currentUIState() else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < state.config.schedules.count, state.config.schedules.count > 1 else { return }
        state.config.schedules.remove(at: row)
        actionHandler?.applyConfig(state.config)
        update(state: state)
    }

    @objc private func onResetRules() {
        commitPendingEdits()
        actionHandler?.resetSchedulesToTopologyDefaults()
        if let state = actionHandler?.currentUIState() {
            update(state: state)
        }
    }
}
