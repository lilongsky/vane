import AppKit

enum ConsolePage: Int, CaseIterable {
    case dashboard = 0
    case curves = 1
    case schedule = 2
    case settings = 3

    func title(languageCode: String) -> String {
        switch self {
        case .dashboard: return L10n.text(languageCode, zh: "热控概览", en: "Dashboard")
        case .curves: return L10n.text(languageCode, zh: "曲线与档位", en: "Curves & Profiles")
        case .schedule: return L10n.text(languageCode, zh: "分时段日程", en: "24h Schedule")
        case .settings: return L10n.text(languageCode, zh: "硬件与系统", en: "Hardware & System")
        }
    }

    var symbolName: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.33percent"
        case .curves: return "point.topleft.down.curvedto.point.bottomright.up"
        case .schedule: return "clock.arrow.2.circlepath"
        case .settings: return "slider.horizontal.3"
        }
    }
}

private final class SidebarTableViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let visualEffect = NSVisualEffectView()
    private let brandRow = NSStackView()
    private let brandIcon = AppBrandIconView()
    private let brandTitle = NSTextField(labelWithString: "Vane")
    private let tableView = NSTableView()
    private let footerBadge = NSTextField(labelWithString: "")

    var selectedPage: ConsolePage = .dashboard
    var languageCode: String = "zh-Hans"
    var onSelectPage: ((ConsolePage) -> Void)?

    override func loadView() {
        visualEffect.material = .sidebar
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .followsWindowActiveState
        visualEffect.translatesAutoresizingMaskIntoConstraints = false
        self.view = visualEffect

        brandIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brandIcon.widthAnchor.constraint(equalToConstant: 26),
            brandIcon.heightAnchor.constraint(equalToConstant: 26)
        ])
        brandTitle.font = NSFont.systemFont(ofSize: 16, weight: .bold)

        brandRow.orientation = .horizontal
        brandRow.alignment = .centerY
        brandRow.spacing = 8
        brandRow.addArrangedSubview(brandIcon)
        brandRow.addArrangedSubview(brandTitle)
        brandRow.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("nav"))
        col.width = 192
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.style = .sourceList
        tableView.rowHeight = 32
        tableView.dataSource = self
        tableView.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        footerBadge.font = VaneUI.monoFont(size: 10.5, weight: .medium)
        footerBadge.textColor = VaneUI.accessibleSecondaryText
        footerBadge.translatesAutoresizingMaskIntoConstraints = false

        visualEffect.addSubview(brandRow)
        visualEffect.addSubview(scroll)
        visualEffect.addSubview(footerBadge)

        NSLayoutConstraint.activate([
            brandRow.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 16),
            brandRow.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -14),
            brandRow.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 38),

            scroll.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: brandRow.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: footerBadge.topAnchor, constant: -10),

            footerBadge.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 16),
            footerBadge.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -14),
            footerBadge.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -14)
        ])

        tableView.selectRowIndexes(IndexSet(integer: selectedPage.rawValue), byExtendingSelection: false)
    }

    func refresh(languageCode: String, chipName: String, selectedPage: ConsolePage) {
        self.languageCode = languageCode
        self.selectedPage = selectedPage
        footerBadge.stringValue = chipName
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedPage.rawValue), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        ConsolePage.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = ConsolePage(rawValue: row) else { return nil }
        let cell = NSTableCellView()
        let imgView = NSImageView()
        imgView.image = VaneUI.symbolImage(page.symbolName, pointSize: 13.5, weight: .medium)
        imgView.translatesAutoresizingMaskIntoConstraints = false

        let txt = NSTextField(labelWithString: page.title(languageCode: languageCode))
        txt.font = NSFont.systemFont(ofSize: 13, weight: page == selectedPage ? .semibold : .regular)
        txt.lineBreakMode = .byTruncatingTail
        txt.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(imgView)
        cell.addSubview(txt)
        NSLayoutConstraint.activate([
            imgView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            imgView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            imgView.widthAnchor.constraint(equalToConstant: 18),
            txt.leadingAnchor.constraint(equalTo: imgView.trailingAnchor, constant: 8),
            txt.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            txt.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard let page = ConsolePage(rawValue: row), page != selectedPage else { return }
        selectedPage = page
        onSelectPage?(page)
    }
}

final class ConsoleSplitViewController: NSSplitViewController {
    private let sidebarVC = SidebarTableViewController()
    private let detailContainerVC = NSViewController()

    private let dashboardVC: DashboardPageVC
    private let curvesVC: CurvesPageVC
    private let scheduleVC: SchedulePageVC
    private let settingsVC: SettingsPageVC

    private var activePage: ConsolePage = .dashboard
    private var activePageVC: NSViewController?

    init(actionHandler: VaneUIActionHandling?) {
        self.dashboardVC = DashboardPageVC(actionHandler: actionHandler)
        self.curvesVC = CurvesPageVC(actionHandler: actionHandler)
        self.scheduleVC = SchedulePageVC(actionHandler: actionHandler)
        self.settingsVC = SettingsPageVC(actionHandler: actionHandler)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        detailContainerVC.view = NSView()
        detailContainerVC.view.translatesAutoresizingMaskIntoConstraints = false

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 208
        sidebarItem.maximumThickness = 232
        sidebarItem.canCollapse = false

        let detailItem = NSSplitViewItem(viewController: detailContainerVC)
        detailItem.minimumThickness = 672

        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)

        sidebarVC.onSelectPage = { [weak self] page in
            self?.selectPage(page)
        }

        selectPage(.dashboard)
    }

    func selectPage(_ page: ConsolePage) {
        commitPendingEdits()
        activePage = page

        if let current = activePageVC {
            current.view.removeFromSuperview()
            current.removeFromParent()
        }

        let nextVC: NSViewController
        switch page {
        case .dashboard: nextVC = dashboardVC
        case .curves: nextVC = curvesVC
        case .schedule: nextVC = scheduleVC
        case .settings: nextVC = settingsVC
        }

        detailContainerVC.addChild(nextVC)
        nextVC.view.translatesAutoresizingMaskIntoConstraints = false
        detailContainerVC.view.addSubview(nextVC.view)
        NSLayoutConstraint.activate([
            nextVC.view.leadingAnchor.constraint(equalTo: detailContainerVC.view.leadingAnchor),
            nextVC.view.trailingAnchor.constraint(equalTo: detailContainerVC.view.trailingAnchor),
            nextVC.view.topAnchor.constraint(equalTo: detailContainerVC.view.topAnchor),
            nextVC.view.bottomAnchor.constraint(equalTo: detailContainerVC.view.bottomAnchor)
        ])
        activePageVC = nextVC
    }

    func commitPendingEdits() {
        view.window?.makeFirstResponder(nil)
    }

    func refresh(state: VaneUIState) {
        sidebarVC.refresh(
            languageCode: state.config.languageCode,
            chipName: state.snapshot.hardware.chipName,
            selectedPage: activePage
        )
        switch activePage {
        case .dashboard: dashboardVC.update(state: state)
        case .curves: curvesVC.update(state: state)
        case .schedule: scheduleVC.update(state: state)
        case .settings: settingsVC.update(state: state)
        }
    }
}

/// Lazily allocated Console window controller. Releases all views and stops its UI timer when closed.
final class ConsoleWindowController: NSWindowController, NSWindowDelegate {
    private let splitVC: ConsoleSplitViewController
    private weak var actionHandler: VaneUIActionHandling?
    private var uiRefreshTimer: Timer?
    var onWindowClosed: (() -> Void)?

    init(actionHandler: VaneUIActionHandling?) {
        self.actionHandler = actionHandler
        self.splitVC = ConsoleSplitViewController(actionHandler: actionHandler)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 880, height: 620)
        window.center()
        window.contentViewController = splitVC

        super.init(window: window)
        window.delegate = self

        startTimer()
        refreshNow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        uiRefreshTimer?.invalidate()
    }

    func selectPage(_ page: ConsolePage) {
        splitVC.selectPage(page)
        refreshNow()
    }

    func refreshNow() {
        guard let state = actionHandler?.currentUIState() else { return }
        splitVC.refresh(state: state)
    }

    private func startTimer() {
        uiRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshNow()
        }
        RunLoop.main.add(timer, forMode: .common)
        uiRefreshTimer = timer
    }

    func windowWillClose(_ notification: Notification) {
        splitVC.commitPendingEdits()
        uiRefreshTimer?.invalidate()
        uiRefreshTimer = nil
        onWindowClosed?()
    }
}
