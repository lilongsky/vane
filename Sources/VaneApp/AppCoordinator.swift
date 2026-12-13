import AppKit
import VaneCore

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate, VaneUIActionHandling, NSPopoverDelegate {
    private let hardware = SMCHardwareProvider()
    private let helper = HelperClient()
    private let configStore = ConfigStore()
    private let engine = ThermalEngine()
    private let launchManager = LaunchAtLoginManager()
    private lazy var runner = ControlLoopRunner(
        hardware: hardware,
        helper: helper,
        engine: engine,
        configStore: configStore,
        maxHistoryCount: 60
    )

    private var statusItem: NSStatusItem?
    private var cachedStatusBarImage: NSImage?
    private var lastMenuLanguage: String?
    private var popover: NSPopover?
    private var popoverVC: PopoverViewController?
    private var consoleWindowController: ConsoleWindowController?

    private var latestSnapshot: ThermalSnapshot
    private var latestDecision: ControlDecision
    private var latestHelperStatus: HelperStatus
    private let history = TelemetryHistory(capacity: 60)

    override init() {
        let initialSnap = hardware.sampleSnapshot()
        let initialCfg = configStore.loadConfig(
            fallbackHardware: initialSnap.hardware,
            fans: initialSnap.fans,
            saveIfMissing: true
        )
        let initialDec = ThermalEngine().evaluate(snapshot: initialSnap, config: initialCfg)
        self.latestSnapshot = initialSnap
        self.latestDecision = initialDec
        self.latestHelperStatus = helper.ping()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusItem()

        runner.setTickHandler { [weak self] snapshot, decision, helperStatus in
            DispatchQueue.main.async {
                self?.handleTick(snapshot: snapshot, decision: decision, helperStatus: helperStatus)
            }
        }
        runner.start(startIPCServer: true, intervalSeconds: 1.0)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Always restore Apple automatic fan control on exit unless user explicitly configured passive/auto already
        runner.stop(restoreAutomaticOnExit: true)
    }

    // MARK: - Tick Handling (Zero heavy UI work when closed)

    private func handleTick(snapshot: ThermalSnapshot, decision: ControlDecision, helperStatus: HelperStatus) {
        latestSnapshot = snapshot
        latestDecision = decision
        latestHelperStatus = helperStatus
        history.append(snapshot: snapshot, decision: decision)

        updateStatusItemAppearance()

        if let popover, popover.isShown {
            popoverVC?.renderIfVisible(state: currentUIState())
        }
    }

    // MARK: - Status Item & Popover

    private func setupStatusItem() {
        cachedStatusBarImage = VaneUI.symbolImage("fan.fill", pointSize: 12.5, weight: .medium)
            ?? VaneGlyphRenderer.makeMenuBarTemplateImage(size: 15)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = cachedStatusBarImage
            button.imagePosition = .imageLeading
            button.font = VaneUI.monoFont(size: 12, weight: .medium)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item
        updateStatusItemAppearance()
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let cfg = runner.currentConfig()
        let style = cfg.menuBarStyle

        if button.image !== cachedStatusBarImage {
            button.image = cachedStatusBarImage
        }

        let peakTemp = max(latestSnapshot.cpuHot, latestSnapshot.gpuHot)
        let primaryRPM = latestSnapshot.fans.first?.actualRPM ?? latestDecision.perFanTargetRPM.first ?? 0

        let newTitle: String
        let newImagePos: NSControl.ImagePosition
        switch style {
        case .iconOnly:
            newTitle = ""
            newImagePos = .imageOnly
        case .tempOnly:
            newImagePos = .imageLeading
            let t = peakTemp.isFinite && peakTemp > 0 ? String(format: "%2.0f°", peakTemp.rounded()) : "--°"
            newTitle = " \(t)"
        case .tempAndRPM:
            newImagePos = .imageLeading
            let t = peakTemp.isFinite && peakTemp > 0 ? String(format: "%2.0f°", peakTemp.rounded()) : "--°"
            if latestSnapshot.fans.isEmpty {
                newTitle = " \(t)"
            } else {
                let r = primaryRPM < 50 ? " 0.0k" : String(format: "%4.1fk", primaryRPM / 1000.0)
                newTitle = " \(t) · \(r)"
            }
        }
        if button.imagePosition != newImagePos {
            button.imagePosition = newImagePos
        }
        if button.title != newTitle {
            button.title = newTitle
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if let popover, popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = statusItem?.button else { return }

        let vc = popoverVC ?? PopoverViewController(actionHandler: self)
        popoverVC = vc

        let pop = popover ?? NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = vc
        popover = pop

        vc.render(state: currentUIState())
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        // Release popover view controller when closed to keep resident RSS ultra-low
        popover?.contentViewController = nil
        popoverVC = nil
        popover = nil
    }

    // MARK: - VaneUIActionHandling

    func currentUIState() -> VaneUIState {
        VaneUIState(
            config: runner.currentConfig(),
            snapshot: latestSnapshot,
            decision: latestDecision,
            helperStatus: latestHelperStatus,
            history: history.points
        )
    }

    func applyConfig(_ newConfig: VaneConfig) {
        let prevLaunch = runner.currentConfig().launchAtLogin
        runner.updateConfig(newConfig, save: true)

        if newConfig.launchAtLogin != prevLaunch {
            let execPath = Bundle.main.executablePath
            try? launchManager.setEnabled(newConfig.launchAtLogin, executablePath: execPath, runLaunchctl: true)
        }

        if newConfig.languageCode != lastMenuLanguage {
            setupMainMenu(languageCode: newConfig.languageCode)
        }
        updateStatusItemAppearance()
        popoverVC?.renderIfVisible(state: currentUIState())
        consoleWindowController?.refreshNow()
        runner.triggerTickAsync()
    }

    func applyTimedOverride(mode: String, minutes: Int?) {
        let duration = minutes.map { TimeInterval($0 * 60) }
        runner.setOverride(mode: mode, durationSeconds: duration, persist: true)
        runner.triggerTickAsync()
    }

    func clearTimedOverride() {
        runner.clearOverride(persist: true)
        runner.triggerTickAsync()
    }

    func restoreAppleAutomatic() {
        var cfg = runner.currentConfig()
        cfg.controlMode = .appleAutomatic
        runner.clearOverride(persist: true)
        runner.updateConfig(cfg, save: true)
        runner.triggerTickAsync()
    }

    func installPrivilegedHelper() {
        let lang = runner.currentConfig().languageCode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = HelperInstaller.install()
            DispatchQueue.main.async {
                guard let self else { return }
                self.latestHelperStatus = self.helper.ping()
                self.popoverVC?.renderIfVisible(state: self.currentUIState())
                self.consoleWindowController?.refreshNow()

                let alert = NSAlert()
                alert.alertStyle = result.success ? .informational : .warning
                alert.messageText = result.success
                    ? L10n.text(lang, zh: "SMC Helper 安装成功", en: "SMC Helper Installed")
                    : L10n.text(lang, zh: "SMC Helper 安装未完成", en: "SMC Helper Installation Failed")
                alert.informativeText = result.message
                alert.runModal()
            }
        }
    }

    func uninstallPrivilegedHelper() {
        let lang = runner.currentConfig().languageCode
        runner.setWriteSuspended(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = HelperInstaller.uninstall()
            DispatchQueue.main.async {
                guard let self else { return }
                if result.success {
                    var cfg = self.runner.currentConfig()
                    cfg.controlMode = .appleAutomatic
                    self.runner.clearOverride(persist: true)
                    self.runner.updateConfig(cfg, save: true)
                    self.runner.setWriteSuspended(false)
                } else {
                    self.runner.setWriteSuspended(false)
                    self.runner.triggerTickAsync()
                }
                self.latestHelperStatus = self.helper.ping()
                self.popoverVC?.renderIfVisible(state: self.currentUIState())
                self.consoleWindowController?.refreshNow()

                let alert = NSAlert()
                alert.alertStyle = result.success ? .informational : .warning
                alert.messageText = result.success
                    ? L10n.text(lang, zh: "已卸载 Helper 并恢复苹果自动", en: "Helper Uninstalled & Apple Auto Restored")
                    : L10n.text(lang, zh: "卸载失败", en: "Uninstall Failed")
                alert.informativeText = result.message
                alert.runModal()
            }
        }
    }

    @objc func openConsole() {
        popover?.performClose(nil)
        if let wc = consoleWindowController {
            wc.showWindow(nil)
            wc.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let wc = ConsoleWindowController(actionHandler: self)
        wc.onWindowClosed = { [weak self] in
            self?.consoleWindowController = nil
        }
        consoleWindowController = wc
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func resetProfilesToTopologyDefaults() {
        var cfg = runner.currentConfig()
        let topo = cfg.topologyOverride ?? latestSnapshot.hardware.detectedTopology
        cfg.profiles = TopologyProfiles.defaultProfiles(for: topo, fans: latestSnapshot.fans)
        cfg.defaultProfileID = cfg.profiles.first?.id ?? "day_balanced"
        if !cfg.profiles.contains(where: { $0.id == cfg.fixedProfileID }) {
            cfg.fixedProfileID = cfg.defaultProfileID
        }
        applyConfig(cfg)
    }

    func resetSchedulesToTopologyDefaults() {
        var cfg = runner.currentConfig()
        let topo = cfg.topologyOverride ?? latestSnapshot.hardware.detectedTopology
        cfg.schedules = TopologyProfiles.defaultSchedules(for: topo)
        applyConfig(cfg)
    }

    func quitApplication() {
        NSApp.terminate(nil)
    }

    // MARK: - Localized App Menu (supports Cmd+, / Cmd+W / Copy-Paste)

    private func setupMainMenu(languageCode: String? = nil) {
        let lang = languageCode ?? runner.currentConfig().languageCode
        lastMenuLanguage = lang
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.text(lang, zh: "打开控制台", en: "Open Console"), action: #selector(openConsole), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.text(lang, zh: "退出 Vane", en: "Quit Vane"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.text(lang, zh: "编辑", en: "Edit"))
        editMenu.addItem(withTitle: L10n.text(lang, zh: "剪切", en: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.text(lang, zh: "拷贝", en: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.text(lang, zh: "粘贴", en: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.text(lang, zh: "全选", en: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: L10n.text(lang, zh: "窗口", en: "Window"))
        winMenu.addItem(withTitle: L10n.text(lang, zh: "关闭窗口", en: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
