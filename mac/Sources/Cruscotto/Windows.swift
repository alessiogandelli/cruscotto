import AppKit
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let store: Store
    private let actions: AppActions
    private let updater: Updater
    private let popover = NSPopover()

    init(store: Store, actions: AppActions, updater: Updater) {
        self.store = store
        self.actions = actions
        self.updater = updater
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureButton()
        configurePopover()
        refresh()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "macmini", accessibilityDescription: "Mac mini")
            ?? NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: "Mac")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        button.target = self
        button.action = #selector(buttonClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Cruscotto"
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 352, height: 430)
        popover.contentViewController = NSHostingController(
            rootView: AnyView(
                PopoverView(store: store, actions: actions)
            )
        )
    }

    func refresh() {
        guard let button = statusItem.button else { return }
        let ram = store.sample?.memPressure
        let temp = store.sample?.cpuTemp
        let ramText = ram.map { "RAM \(Int($0.rounded()))%" } ?? "RAM —"
        let tempText = temp.map { "\(Int($0.rounded()))°" } ?? "—°"
        button.attributedTitle = NSAttributedString(
            string: " \(ramText) · \(tempText)",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)]
        )
        button.contentTintColor = store.health.level >= 2 ? .systemRed : nil
        let name = store.info?.displayName ?? "Mac"
        button.toolTip = "\(name) — \(store.health.label) · RAM \(Fmt.pct(ram)) · CPU \(Fmt.temp(temp))"
    }

    // MARK: - Click

    @objc private func buttonClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func showMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        menu.addItem(menuItem("Open Dashboard", #selector(openDashboardAction)))
        menu.addItem(menuItem("Copilot", #selector(openCopilotAction)))
        menu.addItem(menuItem("Browser dashboard (complete)", #selector(openWebAction)))
        menu.addItem(.separator())
        if let release = updater.availableRelease {
            menu.addItem(menuItem("Update available: \(release.version)…", #selector(openUpdatesAction)))
        }
        menu.addItem(menuItem("Check for Updates…", #selector(openUpdatesAction)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", #selector(openSettingsAction)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Restart server service", #selector(restartServerAction)))
        menu.addItem(menuItem("Open server logs", #selector(openLogsAction)))
        menu.addItem(.separator())
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let about = NSMenuItem(title: "Cruscotto \(version)", action: nil, keyEquivalent: "")
        about.isEnabled = false
        menu.addItem(about)
        menu.addItem(menuItem("Quit Cruscotto", #selector(quitAction)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openDashboardAction() { actions.openDashboard() }
    @objc private func openSettingsAction() { actions.openSettings() }
    @objc private func openUpdatesAction() { actions.openUpdates() }
    @objc private func openCopilotAction() { actions.openCopilot() }
    @objc private func openWebAction() { actions.openWeb() }
    @objc private func restartServerAction() { actions.restartServer() }
    @objc private func quitAction() { actions.quit() }

    @objc private func openLogsAction() {
        let directory = ServerControl.logDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }
}

// MARK: - Windows

@MainActor
final class DashboardWindowController: NSWindowController {
    init(store: Store, actions: AppActions, copilot: CopilotViewModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Cruscotto"
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 1080, height: 700)
        window.titlebarAppearsTransparent = false
        window.backgroundColor = NSColor(hex: 0x111318)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: AnyView(
                RootView(store: store, actions: actions, copilot: copilot)
            )
        )
        // The hosting controller adopts its fitting size (the view minimum), so
        // the initial 1440x900 is restored after the view is installed.
        if !window.setFrameUsingName("CruscottoDashboardV2") {
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.center()
        }
        window.setFrameAutosaveName("CruscottoDashboardV2")
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func writeSnapshot(to path: String) {
        guard let window, let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    private let closer = WindowCloser()

    init(store: Store, openUpdates: @escaping () -> Void) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Server"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(hex: 0x111318)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: AnyView(
                SettingsView(store: store, closer: closer, openUpdates: openUpdates)
            )
        )
        window.center()
        super.init(window: window)
        closer.close = { [weak self] in
            self?.close()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class UpdateWindowController: NSWindowController {
    private let closer = WindowCloser()

    init(updater: Updater, store: Store) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Software Update"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(hex: 0x111318)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: AnyView(
                UpdateView(updater: updater, store: store, closer: closer)
            )
        )
        window.center()
        super.init(window: window)
        closer.close = { [weak self] in
            self?.close()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
