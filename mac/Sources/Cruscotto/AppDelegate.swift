import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store: Store
    let actions = AppActions()
    let updater = Updater()
    let copilot = CopilotViewModel()
    let playground = PlaygroundModel()

    private var statusController: StatusItemController?
    private var dashboard: DashboardWindowController?
    private var settings: SettingsWindowController?
    private var updates: UpdateWindowController?
    private let launchDashboard: Bool
    private let checkUpdatesFlag: Bool
    private let installUpdateFlag: Bool
    private let copilotPrompt: String?
    private let snapshotDelay: Double
    private let appearanceOverride: NSAppearance?
    private let snapshotPath: String?
    private let fullSnapshotPath: String?
    private let popoverSnapshotPath: String?
    private let settingsSnapshotPath: String?
    private let modelManagerSnapshotPath: String?

    override init() {
        var overrideURL: String?
        var showDashboard = false
        var snapshot: String?
        var fullSnapshot: String?
        var popoverSnapshot: String?
        var settingsSnapshot: String?
        var modelManagerSnapshot: String?
        var initialView: String?
        var initialRange: Int?
        var checkUpdates = false
        var installUpdate = false
        var openCopilot = false
        var copilotPrompt: String?
        var snapshotDelay: Double = 5
        var appearanceName: String?
        var backgroundLaunch = false
        var arguments = Array(CommandLine.arguments.dropFirst())
        while let argument = arguments.first {
            arguments.removeFirst()
            if argument == "--dashboard" {
                showDashboard = true
            } else if argument == "--background" {
                backgroundLaunch = true
            } else if argument == "--server", let value = arguments.first {
                overrideURL = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--server=") {
                overrideURL = String(argument.dropFirst("--server=".count))
            } else if argument == "--snapshot", let value = arguments.first {
                snapshot = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--snapshot=") {
                snapshot = String(argument.dropFirst("--snapshot=".count))
            } else if argument == "--snapshot-full", let value = arguments.first {
                fullSnapshot = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--snapshot-full=") {
                fullSnapshot = String(argument.dropFirst("--snapshot-full=".count))
            } else if argument == "--snapshot-popover", let value = arguments.first {
                popoverSnapshot = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--snapshot-popover=") {
                popoverSnapshot = String(argument.dropFirst("--snapshot-popover=".count))
            } else if argument == "--snapshot-settings", let value = arguments.first {
                settingsSnapshot = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--snapshot-settings=") {
                settingsSnapshot = String(argument.dropFirst("--snapshot-settings=".count))
            } else if argument == "--snapshot-models", let value = arguments.first {
                modelManagerSnapshot = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--snapshot-models=") {
                modelManagerSnapshot = String(argument.dropFirst("--snapshot-models=".count))
            } else if argument == "--view", let value = arguments.first {
                initialView = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--view=") {
                initialView = String(argument.dropFirst("--view=".count))
            } else if argument == "--range", let value = arguments.first {
                initialRange = Int(value)
                arguments.removeFirst()
            } else if argument.hasPrefix("--range=") {
                initialRange = Int(argument.dropFirst("--range=".count))
            } else if argument == "--check-updates" {
                checkUpdates = true
            } else if argument == "--install-update" {
                checkUpdates = true
                installUpdate = true
            } else if argument == "--copilot" {
                openCopilot = true
            } else if argument == "--copilot-prompt", let value = arguments.first {
                copilotPrompt = value
                openCopilot = true
                arguments.removeFirst()
            } else if argument.hasPrefix("--copilot-prompt=") {
                copilotPrompt = String(argument.dropFirst("--copilot-prompt=".count))
                openCopilot = true
            } else if argument == "--snapshot-delay", let value = arguments.first {
                snapshotDelay = Double(value) ?? 5
                arguments.removeFirst()
            } else if argument == "--appearance", let value = arguments.first {
                appearanceName = value
                arguments.removeFirst()
            } else if argument.hasPrefix("--appearance=") {
                appearanceName = String(argument.dropFirst("--appearance=".count))
            }
        }
        // A normal launch (Finder, Dock, Spotlight) opens the dashboard. The
        // login item passes --background so it only adds the menu bar item and
        // the Dock icon; the dashboard opens when the user asks for it.
        launchDashboard = showDashboard || snapshot != nil || modelManagerSnapshot != nil || !backgroundLaunch
        checkUpdatesFlag = checkUpdates
        installUpdateFlag = installUpdate
        self.copilotPrompt = copilotPrompt
        self.snapshotDelay = snapshotDelay
        if appearanceName == "light" {
            appearanceOverride = NSAppearance(named: .aqua)
        } else if appearanceName == "dark" {
            appearanceOverride = NSAppearance(named: .darkAqua)
        } else {
            appearanceOverride = nil
        }
        snapshotPath = snapshot
        fullSnapshotPath = fullSnapshot
        popoverSnapshotPath = popoverSnapshot
        settingsSnapshotPath = settingsSnapshot
        modelManagerSnapshotPath = modelManagerSnapshot
        store = Store(overrideURL: overrideURL)
        if openCopilot {
            store.copilotOpen = true
        }
        if let initialView, let view = AppView(rawValue: initialView) {
            store.selectedView = view
        }
        if let initialRange, TimeRange.all.contains(where: { $0.seconds == initialRange }) {
            store.range = initialRange
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appearanceOverride {
            NSApp.appearance = appearanceOverride
        }
        configureActions()
        if checkUpdatesFlag {
            runUpdateCli()
            return
        }
        statusController = StatusItemController(store: store, actions: actions, updater: updater)
        store.onUpdate = { [weak self] in
            self?.statusController?.refresh()
        }
        store.start()
        updater.autoCheckIfDue(serverURLString: store.serverURLString)
        buildMainMenu()
        observeWake()
        if launchDashboard {
            openDashboard()
        }
        if let copilotPrompt {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.copilot.input = copilotPrompt
                self.copilot.send(serverURL: self.store.serverURLString, rangeSeconds: self.store.range)
            }
        }
        if let snapshotPath {
            // Give the store time to complete the first polls, then capture the
            // window from inside the process (no Screen Recording permission).
            DispatchQueue.main.asyncAfter(deadline: .now() + snapshotDelay) { [weak self] in
                self?.dashboard?.writeSnapshot(to: snapshotPath)
                NSApp.terminate(nil)
            }
        }
        if let fullSnapshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.writeFullSnapshot(to: fullSnapshotPath)
            }
        }
        if let popoverSnapshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self else { return }
                self.renderSnapshot(
                    PopoverView(store: self.store, actions: self.actions).frame(width: 352),
                    width: 352,
                    to: popoverSnapshotPath
                )
            }
        }
        if let settingsSnapshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self else { return }
                self.renderSnapshot(
                    SettingsView(store: self.store, closer: WindowCloser(), openUpdates: {}).frame(width: 500),
                    width: 500,
                    to: settingsSnapshotPath
                )
            }
        }
        if let modelManagerSnapshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                self.renderSnapshot(
                    ModelManagerView(
                        store: self.store,
                        initialProviderID: "omlx",
                        initialModelID: "Qwen4-35B-A3B-4bit",
                        onUse: { _, _ in },
                        onClose: {}
                    ),
                    width: 900,
                    to: modelManagerSnapshotPath
                )
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        playground.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Clicking the Dock icon, or reopening the app from Finder/Spotlight while
    /// it runs in the background, must bring up the dashboard instead of doing
    /// nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return true
    }

    // MARK: - Actions

    private func configureActions() {
        actions.openDashboard = { [weak self] in self?.openDashboard() }
        actions.openSettings = { [weak self] in self?.openSettings() }
        actions.openUpdates = { [weak self] in self?.openUpdates() }
        actions.openCopilot = { [weak self] in
            self?.store.copilotOpen = true
            self?.openDashboard()
        }
        actions.openWeb = { [weak self] in
            guard let self, let url = URL(string: self.store.serverURLString + "/#/overview") else { return }
            NSWorkspace.shared.open(url)
        }
        actions.restartServer = {
            ServerControl.restart()
        }
        actions.quit = {
            NSApp.terminate(nil)
        }
    }

    func openDashboard() {
        if dashboard == nil {
            dashboard = DashboardWindowController(store: store, actions: actions, copilot: copilot, playground: playground)
        }
        dashboard?.show()
    }

    /// Headless check used to verify a release: prints the outcome and exits.
    private func runUpdateCli() {
        print("current \(Updater.currentVersion) server \(store.serverURLString)")
        updater.check(serverURLString: store.serverURLString, manual: false)
        Task { @MainActor in
            for _ in 0..<480 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                switch updater.state {
                case .available(let release):
                    print("available \(release.version)")
                    if installUpdateFlag {
                        updater.install()
                    } else {
                        NSApp.terminate(nil)
                        return
                    }
                case .upToDate(let current):
                    print("up-to-date \(current)")
                    NSApp.terminate(nil)
                    return
                case .failed(let message):
                    print("failed \(message)")
                    NSApp.terminate(nil)
                    return
                case .installing:
                    print("installing")
                    return
                default:
                    break
                }
            }
            print("timeout")
            NSApp.terminate(nil)
        }
    }

    func openSettings() {
        if settings == nil {
            settings = SettingsWindowController(store: store, openUpdates: actions.openUpdates)
        }
        settings?.show()
    }

    func openUpdates() {
        if updates == nil {
            updates = UpdateWindowController(updater: updater, store: store)
        }
        updates?.show()
    }

    /// Renders the selected page at 1440 px wide, independent of the screen
    /// size, and writes it to a PNG. Used to review the layout while iterating.
    private func writeFullSnapshot(to path: String) {
        let width: CGFloat = 1440
        let container = AnyView(
            Group {
                switch store.selectedView {
                case .overview: OverviewView(store: store)
                case .resources: ResourcesView(store: store)
                case .processes: ProcessesView(store: store)
                default: OverviewView(store: store)
                }
            }
            .padding(20)
            .background(Theme.bg)
            .frame(width: width)
        )
        let hosting = NSHostingView(rootView: container)
        var size = hosting.fittingSize
        size.width = width
        size.height = max(size.height, 700)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        capture(hosting, window: window, to: path)
    }

    /// Renders any SwiftUI view offscreen and writes it to a PNG, so the layout
    /// can be reviewed without Screen Recording permission.
    private func renderSnapshot<V: View>(_ view: V, width: CGFloat, to path: String) {
        let hosting = NSHostingView(rootView: AnyView(view))
        var size = hosting.fittingSize
        size.width = width
        size.height = max(size.height, 1)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        capture(hosting, window: window, to: path)
    }

    private func capture(_ hosting: NSView, window: NSWindow, to path: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: path))
                }
            }
            window.orderOut(nil)
            NSApp.terminate(nil)
        }
    }

    private func observeWake() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.store.refresh() }
        }
    }

    // MARK: - Main menu (keyboard shortcuts)

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Cruscotto", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Cruscotto", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Cruscotto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        let dashboardItem = NSMenuItem(title: "Show Dashboard", action: #selector(showDashboardAction), keyEquivalent: "d")
        dashboardItem.target = self
        viewMenu.addItem(dashboardItem)
        viewMenu.addItem(.separator())
        let shortcuts: [(String, AppView, String)] = [
            ("Overview", .overview, "1"),
            ("Resources", .resources, "2"),
            ("Processes", .processes, "3"),
        ]
        for (title, view, key) in shortcuts {
            let item = NSMenuItem(title: title, action: #selector(jumpToView(_:)), keyEquivalent: key)
            item.target = self
            item.representedObject = view.rawValue
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())

        let rangeMenu = NSMenu(title: "Time Range")
        rangeMenu.identifier = NSUserInterfaceItemIdentifier("timeRangeMenu")
        rangeMenu.delegate = self
        for (index, range) in TimeRange.all.enumerated() {
            let item = NSMenuItem(
                title: range.title,
                action: #selector(setTimeRangeAction(_:)),
                keyEquivalent: String(index + 1)
            )
            item.keyEquivalentModifierMask = [.command, .option]
            item.target = self
            item.representedObject = range.seconds
            rangeMenu.addItem(item)
        }
        let rangeItem = NSMenuItem(title: "Time Range", action: nil, keyEquivalent: "")
        rangeItem.submenu = rangeMenu
        viewMenu.addItem(rangeItem)
        viewMenu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshAction), keyEquivalent: "r")
        refreshItem.target = self
        viewMenu.addItem(refreshItem)
        viewItem.submenu = viewMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func showDashboardAction() {
        openDashboard()
    }

    @objc private func showSettingsAction() {
        openSettings()
    }

    @objc private func refreshAction() {
        store.refresh()
    }

    @objc private func setTimeRangeAction(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Int else { return }
        store.setRange(seconds)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.identifier == NSUserInterfaceItemIdentifier("timeRangeMenu") else { return }
        for item in menu.items {
            guard let seconds = item.representedObject as? Int else { continue }
            item.state = store.range == seconds ? .on : .off
        }
    }

    @objc private func jumpToView(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let view = AppView(rawValue: raw) else { return }
        store.selectedView = view
        openDashboard()
    }
}
