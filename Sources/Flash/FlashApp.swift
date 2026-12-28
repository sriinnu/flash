import SwiftUI
import AppKit
import FlashCore
import ServiceManagement
import Combine

@main
struct FlashApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before anything else: an old signing wrapper's SIGUSR1 must never
        // terminate Flash, even while watching is paused.
        SignTrigger.ignoreSignals()
    }

    var body: some Scene {
        Settings {
            SettingsView()
        }
    }
}

/// No SwiftUI window ever appears (`LSUIElement` in Info.plist), so the menu
/// bar item built here is the entire visible surface of the app.
// Whole class on the main actor: it's all AppKit/UI work, and only the
// NSApplicationDelegate witnesses get that isolation implicitly — plain
// @objc actions like openSettings() don't.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    /// Left-click: the rich panel. Right-click: `quickMenu`, a plain NSMenu
    /// for muscle memory and for when a popover is the wrong tool.
    private let popover = NSPopover()
    private let quickMenu = NSMenu()
    private let quickToggleItem = NSMenuItem()
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var activityWindow: NSWindow?
    private var logsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Sriinnu: the app was quitting right after Test Flash with nothing
        // in the log. If an Obj-C exception (CoreAnimation / AppKit) is what
        // kills it, this at least leaves its name, reason and stack behind.
        NSSetUncaughtExceptionHandler { exception in
            Log.write("[crash] uncaught \(exception.name.rawValue): \(exception.reason ?? "no reason")")
            Log.write("[crash] stack:\n" + exception.callStackSymbols.joined(separator: "\n"))
        }

        // Singleton: if another Flash is already running, defer to it and die.
        // `make install` also pkills any prior instance before copying the
        // new build in, so this mainly guards against double-clicking the
        // .app while a launch-at-login instance is already up.
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0 != NSRunningApplication.current }
            if !others.isEmpty {
                Log.write("[app] another instance already running — exiting")
                NSApp.terminate(nil)
                return
            }
        }

        // Menu bar status item. No `statusItem.menu` — a set menu swallows
        // the button's action, and the action is what opens the popover.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "bolt.shield.fill", accessibilityDescription: "Flash")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let hosting = NSHostingController(rootView: MenuPanelView(
            flash: FlashController.shared,
            watch: WatchManager.shared,
            activity: ActivityLog.shared,
            closePanel: { [weak self] in self?.popover.performClose(nil) },
            openSettings: { [weak self] in
                self?.popover.performClose(nil)
                self?.openSettings()
            },
            openActivity: { [weak self] in
                self?.popover.performClose(nil)
                self?.openActivity()
            },
            openLogs: { [weak self] in
                self?.popover.performClose(nil)
                self?.openLogs()
            },
            quit: { NSApp.terminate(nil) }
        ))
        // Popover follows the SwiftUI view's size as its content changes.
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        // The panel says what was read; closing it counts as seen.
        NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { _ in
            MainActor.assumeIsolated { FlashController.shared.markSecretsSeen() }
        }
        popover.behavior = .transient
        popover.animates = true

        buildQuickMenu()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        Log.write("[app] status item installed in menu bar (v\(version), build \(build))")

        // Icon tint + menu text follow watcher + flash state. `receive(on:
        // RunLoop.main)` is what makes the `updateStatus` call below safe —
        // it guarantees this sink only ever fires already on the main run
        // loop, which is what lets it call a @MainActor method synchronously.
        WatchManager.shared.$isRunning
            .combineLatest(FlashController.shared.$iconState, FlashController.shared.$destinations)
            .receive(on: RunLoop.main)
            .sink { [weak self] running, state, _ in
                self?.updateStatus(running: running, state: state)
            }
            .store(in: &cancellables)

        // Exists from first launch so flash-notify can tell Flash is installed,
        // even while watching is paused.
        EventInbox.ensureDirectory()
        if FlashSettings.shared.routeSSHPrompts {
            SSHPromptRouting.apply(enabled: true)   // launchd forgot it at reboot
        }

        // Start the engines if the user left them on.
        if WatchManager.shared.enabledPreference {
            WatchManager.shared.start()
        }
    }

    /// `open flash://logs` (Terminal, Spotlight, Raycast) opens the Logs
    /// window, launching Flash first if it isn't running.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "flash" {
            switch url.host ?? url.path {
            case "logs":
                if let scope = LogScope(url: url) { LogViewer.shared.scope = scope }
                openLogs()
            case "activity": openActivity()
            case "settings": openSettings()
            default: Log.write("[app] unknown URL \(url.absoluteString)")
            }
        }
    }

    private func buildQuickMenu() {
        quickToggleItem.action = #selector(toggleWatching)
        quickToggleItem.target = self
        quickMenu.addItem(quickToggleItem)

        let test = NSMenuItem(title: "Test Flash", action: #selector(testFlash), keyEquivalent: "")
        test.target = self
        quickMenu.addItem(test)

        let logs = NSMenuItem(title: "Logs…", action: #selector(openLogs), keyEquivalent: "l")
        logs.target = self
        quickMenu.addItem(logs)

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        quickMenu.addItem(settings)

        quickMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Flash", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        quickMenu.addItem(quit)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Attach, pop synchronously, detach — so the next left-click
            // still reaches this action instead of the menu.
            popover.performClose(nil)
            statusItem.menu = quickMenu
            sender.performClick(nil)
            statusItem.menu = nil
            return
        }

        // Option-click: straight to the logs, no panel in between.
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            popover.performClose(nil)
            openLogs()
            return
        }

        if popover.isShown {
            popover.performClose(sender)
            return
        }
        let waits = FlashController.shared.destinations
        if NSApp.currentEvent?.modifierFlags.contains(.shift) != true,
           waits.count == 1, waits[0].target() != nil {
            Task { @MainActor in
                if !(await FlashController.shared.follow(waits[0])),
                   !self.popover.isShown, FlashController.shared.navigationIssue != nil {
                    self.showPanel(sender)
                }
            }
            return
        }
        showPanel(sender)
    }

    private func showPanel(_ sender: NSStatusBarButton) {
        FlashController.shared.refreshStats()
        // Accessory apps aren't active by default; without this the popover
        // can't become key, so ⌘, / ⌘Q and click-outside-to-close misbehave.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private var currentSymbol = "bolt.shield.fill"

    private func updateStatus(running: Bool, state: FlashController.IconState) {
        quickToggleItem.title = running ? "Pause Watching" : "Resume Watching"
        // Paused reads as a dimmed shield — visible at a glance, no popover needed.
        statusItem.button?.appearsDisabled = !running

        defer {
            let waits = FlashController.shared.destinations
            if running && !waits.isEmpty {
                statusItem.button?.toolTip = "Waiting: " + waits.map(\.label).joined(separator: ", ")
                    + "\nShift-click for the Flash menu"
            }
        }
        guard running else {
            if currentSymbol != "bolt.shield.fill" {
                currentSymbol = "bolt.shield.fill"
                statusItem.button?.image = NSImage(systemSymbolName: currentSymbol, accessibilityDescription: "Flash")
            }
            statusItem.button?.toolTip = "Flash — paused"
            statusItem.button?.contentTintColor = nil
            return
        }
        // The symbol says what kind, so it still reads with colour off
        // (or for colour-blind eyes): shield, raised hand, eye.
        let symbol: String
        switch state {
        case .idle:
            symbol = "bolt.shield.fill"
            statusItem.button?.toolTip = "Flash — watching"
            statusItem.button?.contentTintColor = nil
        case .alerting(.agentWaiting):
            symbol = "hand.raised.fill"
            statusItem.button?.toolTip = "Flash — an agent is waiting on you"
            statusItem.button?.contentTintColor = .systemPurple
        case .alerting:
            symbol = "bolt.shield.fill"
            statusItem.button?.toolTip = "Flash — your key or a password prompt is waiting"
            statusItem.button?.contentTintColor = .systemOrange
        case .success:
            symbol = "bolt.shield.fill"
            statusItem.button?.toolTip = "Flash — touch confirmed"
            statusItem.button?.contentTintColor = .systemGreen
        case .secretRead:
            symbol = "eye.trianglebadge.exclamationmark.fill"
            statusItem.button?.toolTip = "Flash — an agent read a secret; open Activity to see it"
            statusItem.button?.contentTintColor = .systemRed
        }
        if symbol != currentSymbol {
            currentSymbol = symbol
            statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Flash")
        }
    }

    @objc private func toggleWatching() {
        WatchManager.shared.toggle()
    }

    @objc private func testFlash() {
        Task { @MainActor in FlashController.shared.testPulse() }
    }

    @objc private func openSettings() {
        // Deliberately not using the private `showSettingsWindow:` selector
        // SwiftUI's `Settings` scene relies on — it depends on the scene
        // having registered on the responder chain, which .accessory apps
        // (no Dock icon, never "activate" a window on launch) don't
        // reliably reach. Owning the window ourselves always works.
        if settingsWindow == nil {
            // Explicit NSHostingView set directly as contentView, sized from
            // SettingsView.windowSize (the view fixes its own frame). The
            // contentViewController route rendered blank — overriding
            // styleMask right after that convenience initializer likely
            // fought its own auto-sizing rather than adding to it.
            let hostingView = NSHostingView(rootView: SettingsView())
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: SettingsView.windowSize),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Flash Settings"
            window.contentView = hostingView
            window.isReleasedWhenClosed = false
            centerInVisibleFrame(window)
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Same hand-owned window approach as Settings, for the same reasons.
    private func openActivity() {
        FlashController.shared.markSecretsSeen()
        if activityWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: ActivityView.windowSize),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Flash Activity"
            window.contentView = NSHostingView(rootView: ActivityView(
                activity: ActivityLog.shared,
                openLogs: { [weak self] in self?.openLogs() }
            ))
            window.isReleasedWhenClosed = false
            centerInVisibleFrame(window)
            activityWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        activityWindow?.makeKeyAndOrderFront(nil)
    }

    /// Resizable, unlike the others: log lines are long. The file is only
    /// tailed while this window is open.
    @objc private func openLogs() {
        if logsWindow == nil {
            let hostingView = NSHostingView(rootView: LogsView(viewer: LogViewer.shared))
            // Only a minimum: the default options pin the window to the
            // view's ideal size, which would make it unresizable.
            hostingView.sizingOptions = [.minSize]
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: LogsView.windowSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Flash Logs"
            window.contentView = hostingView
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("FlashLogs")
            if !window.setFrameUsingName("FlashLogs") { centerInVisibleFrame(window) }
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { LogViewer.shared.stop() }
            }
            logsWindow = window
        }
        LogViewer.shared.start()
        NSApp.activate(ignoringOtherApps: true)
        logsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Centre inside the *visible* frame (menu bar and Dock excluded).
    /// `center()` sits windows above centre, too close to the top edge.
    private func centerInVisibleFrame(_ window: NSWindow) {
        guard let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let frame = window.frame
        window.setFrameOrigin(NSPoint(
            x: visible.midX - frame.width / 2,
            y: visible.minY + (visible.height - frame.height) / 2
        ))
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
