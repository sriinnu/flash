import AppKit
import FlashCore

/// How an engine answers "is your prompt still up?" when a check falls due.
/// `abandoned` runs when Flash gives up on a prompt the engine never ended,
/// so the engine can drop its own "waiting" state and alert next time.
struct PromptProbe {
    let isUp: @MainActor () -> Bool
    var abandoned: @MainActor () -> Void = {}
}

/// Owns trigger state and fires border pulses on every connected display.
/// One trigger id per prompt ("fido", "auth:SecurityAgent", "prompt:<id>").
@MainActor
final class FlashController: ObservableObject {

    enum IconState: Equatable {
        case idle                  // plain shield
        case alerting(AlertKind)   // something wants your hands (or an agent wants you)
        case success               // green — touch/entry confirmed, fades back to idle
        case secretRead            // an agent read a secret; stays until you look

        var isAlerting: Bool { if case .alerting = self { return true }; return false }
    }

    static let shared = FlashController()

    @Published private(set) var activeTriggers: Set<String> = []
    @Published private(set) var iconState: IconState = .idle

    /// Confirmed touches since local midnight — shown in the menu-bar panel.
    /// Persisted so a relaunch mid-day doesn't zero it.
    @Published private(set) var touchesToday = 0
    /// Last *real* alert (not Test Flash), in-memory only.
    @Published private(set) var lastAlertAt: Date?
    /// Secret reads since you last opened the panel or Activity.
    @Published private(set) var unseenSecrets = 0

    private init() {
        refreshStats()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { FlashController.shared.rebuildRail() }
        }
        // Back from sleep: the checks' timer slept too, and whatever is still
        // waiting deserves to be seen again once the screen is back.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FlashController.shared.runChecks(reason: "wake") }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FlashController.shared.showAgain(reason: "screens woke") }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { FlashController.shared.showAgain(reason: "screen unlocked") }
        }
    }

    /// The steady edge light that stays up while something waits on you —
    /// the part the Titan's LED does and a 3s animation doesn't.
    private var railWindows: [OverlayWindow] = []
    private var railKind: AlertKind?
    /// The screen frames the rail was drawn for. macOS posts "screen
    /// parameters changed" for more than display changes (the Dock, menu
    /// bar, Spaces), so a rebuild checks this before tearing the rail down.
    private var railScreens: [CGRect] = []

    /// Alert and celebration windows tracked apart so a touch can cut the
    /// alert short without also killing the ripple it's about to trigger.
    /// Each alert window remembers its kind, so answering one prompt only
    /// cuts the alerts nothing else is still waiting on.
    private var alertWindows: [(window: OverlayWindow, kind: AlertKind)] = []
    private var celebrationWindows: [OverlayWindow] = []

    /// Passes per comet alert. Two ≈ 3s, about what four classic flashes
    /// take — one pass alone was too easy to miss with reminders off.
    private let cometPasses = 2
    private var reminderTask: Task<Void, Never>?
    private var successResetTask: Task<Void, Never>?
    /// What's waiting and when to check on it (FlashCore, tested there).
    @Published private(set) var destinations: [PromptDestination] = []
    @Published private(set) var navigationIssue: String?
    private var navigationToken: UUID?

    func follow(_ wait: PromptDestination) async -> Bool {
        let token = UUID()
        navigationToken = token
        navigationIssue = nil
        guard destinations.contains(where: { $0.token == wait.token }),
              let app = wait.target() else {
            navigationIssue = "No live window found for this prompt."
            return false
        }
        // A dedicated askpass dialog takes priority over its parent terminal.
        guard app.processIdentifier == wait.host?.pid,
              let bundle = app.bundleIdentifier,
              let navigator = TerminalNavigation(rawValue: bundle) else {
            if wait.focus() { return true }
            navigationIssue = "Couldn’t bring the waiting app forward."
            return false
        }
        guard let session = wait.terminal, let host = wait.host, session.isCurrent(in: host) else {
            navigationIssue = "No matching terminal session. The tab may have closed."
            return false
        }
        let allowed = await navigator.permission()
        guard navigationToken == token, destinations.contains(where: { $0.token == wait.token }) else {
            return false
        }
        guard allowed else {
            navigationIssue = "Allow Flash to control this terminal in System Settings → Privacy & Security → Automation."
            return false
        }
        guard session.isCurrent(in: host), wait.target()?.processIdentifier == host.pid,
              navigator.select(session.device) else {
            navigationIssue = "Couldn’t select a unique tab for " + session.device + "."
            return false
        }
        return true
    }

    private var ledger = PromptLedger()
    /// How to ask each probed prompt whether it's still up.
    private var probes: [String: PromptProbe] = [:]
    /// Sleeps until the ledger's next check.
    private var checkTask: Task<Void, Never>?
    /// Screens-woke and unlock can both arrive for one return to the desk.
    private var lastShownAgain: Date = .distantPast

    /// Shortest an alert stays up before a touch may cut it. A ready hand
    /// answers inside a second, and the comet then faded in 0.18s: it looked
    /// like Flash never fired. Slower touches are unaffected.
    private let minimumAlertTime: TimeInterval = 1.2

    /// Begin an alert for a trigger. Ignored if that trigger is already active.
    /// With a `probe`, the light stays on for as long as the engine says the
    /// prompt is up; without one, it's cleared when its check falls due
    /// (`PromptLedger.checkInterval`), in case the engine died mid-prompt.
    func trigger(_ id: String, kind: AlertKind = .auth, probe: PromptProbe? = nil, destination: PromptDestination? = nil) {
        guard ledger.begin(id, kind: kind, probed: probe != nil, at: Date()) else { return }
        let fallback = id == "fido" ? "Security key" : "SSH signing"
        destinations.append(destination ?? PromptDestination(id: id, label: fallback))
        activeTriggers.insert(id)
        probes[id] = probe
        lastAlertAt = Date()
        successResetTask?.cancel()
        iconState = restingState()
        pulseAll(kind: kind)
        scheduleReminder()
        scheduleCheck()
    }

    /// Something worth seeing that nobody has to answer (an agent read a
    /// secret): one alert, no trigger state, no reminders.
    func notice(_ kind: AlertKind) {
        lastAlertAt = Date()
        pulseAll(kind: kind)
        if kind == .secretAccess {
            unseenSecrets += 1
            if !iconState.isAlerting && iconState != .success { iconState = restingState() }
        }
    }

    /// You opened the panel or Activity: the secret reads have been seen.
    func markSecretsSeen() {
        guard unseenSecrets > 0 else { return }
        unseenSecrets = 0
        if iconState == .secretRead { iconState = restingState() }
    }

    /// What the icon shows when nothing is animating: the most urgent
    /// thing waiting on you, else an unseen secret read, else idle.
    private func restingState() -> IconState {
        if let kind = topKind { return .alerting(kind) }
        return unseenSecrets > 0 ? .secretRead : .idle
    }

    /// A key prompt outranks an agent: it times out on its own.
    private var topKind: AlertKind? { ledger.topKind }

    /// The prompt ended. `success` = answered (key touched, password entered);
    /// `false` = cancelled or vanished without an answer.
    func resolve(_ id: String, success: Bool) {
        guard let kind = ledger.end(id) else { return }
        navigationIssue = nil
        destinations.removeAll { $0.id == id }
        activeTriggers.remove(id)
        probes[id] = nil
        scheduleCheck()

        if success && kind != .auth {
            // An approved agent prompt isn't a key touch: no count, no ripple.
            fadeAfterMinimum(kind, celebrate: false)
            iconState = restingState()
        } else if success {
            recordTouch()
            fadeAfterMinimum(kind, celebrate: FlashSettings.shared.successRipple)
            iconState = .success
            successResetTask?.cancel()
            successResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self, self.iconState == .success else { return }
                self.iconState = self.restingState()
            }
        } else {
            iconState = restingState()
        }

        if activeTriggers.isEmpty {
            reminderTask?.cancel()
            reminderTask = nil
        }
        updateRail()
    }

    /// Fades the answered kind's alert once it has been up `minimumAlertTime`.
    /// Only the windows up now: an alert that starts during the wait must keep
    /// running. And none while another prompt of that kind still waits: a
    /// reminder pulse for it isn't answered yet.
    private func fadeAfterMinimum(_ kind: AlertKind, celebrate: Bool) {
        let shown = ledger.isWaiting(on: kind) ? [] : alertWindows.filter { $0.kind == kind }.map(\.window)
        let wait = minimumAlertTime - Date().timeIntervalSince(lastAlertAt ?? .distantPast)
        Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            shown.forEach { $0.fadeOut() }
            if celebrate { self?.celebrateAll() }
        }
    }

    /// Hard reset — used when watching is paused.
    func resolveAll() {
        dismissAlerts()
        navigationIssue = nil
        destinations.removeAll()
        activeTriggers.removeAll()
        ledger.removeAll()
        probes.removeAll()
        reminderTask?.cancel()
        reminderTask = nil
        successResetTask?.cancel()
        checkTask?.cancel()
        checkTask = nil
        updateRail()
        iconState = restingState()
    }

    /// Manual pulse from the menu or Settings: no trigger state, just the fireworks.
    func testPulse(_ kind: AlertKind = .auth) {
        pulseAll(kind: kind)
    }

    /// Manual success ripple from the menu — ignores the settings toggle,
    /// since asking to see it is the whole point.
    func testSuccess() {
        dismissAlerts()
        celebrateAll()
    }

    // MARK: Stats

    private static let statsDayKey = "statsDay"
    private static let statsTouchesKey = "statsTouches"

    /// Re-reads today's count, zeroing it if the stored day isn't today.
    /// Called on launch and each time the panel opens, so an app left
    /// running overnight doesn't show yesterday's number.
    func refreshStats() {
        let defaults = UserDefaults.standard
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        if defaults.double(forKey: Self.statsDayKey) != today {
            defaults.set(today, forKey: Self.statsDayKey)
            defaults.set(0, forKey: Self.statsTouchesKey)
        }
        touchesToday = defaults.integer(forKey: Self.statsTouchesKey)
    }

    private func recordTouch() {
        refreshStats()
        touchesToday += 1
        UserDefaults.standard.set(touchesToday, forKey: Self.statsTouchesKey)
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// `escalated` = a reminder re-pulse: the first alert was ignored, so
    /// skip the finesse and go full classic. Reduce Motion gets one fade in
    /// and out instead, no motion and no blinking: classic blinks the whole
    /// border, the opposite of what that setting asks for.
    private func pulseAll(kind: AlertKind, escalated: Bool = false) {
        let settings = FlashSettings.shared
        let calm = reduceMotion
        let style: AlertStyle = escalated ? .classic : settings.style(for: kind)
        let preset = settings.color(for: kind)
        let count = settings.flashCount
        let passes = cometPasses
        // Resolved once per pulse, not per screen, so a "random" roll shows
        // the same colors on every display and the glow matches the stroke.
        let gradient = preset == .random ? FlashColor.randomVividGradient() : preset.gradient
        let glow = gradient[0]
        Log.write("[controller] alert — \(calm ? "steady (Reduce Motion)" : style.rawValue)\(kind == .auth ? "" : " for \(kind.rawValue)")\(escalated ? " (escalated)" : "")")

        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen) { frame in
                if calm { return SteadyFadeView(frame: frame, gradient: gradient, glowColor: glow) }
                switch style {
                case .comet:
                    return CometChaseView(frame: frame, gradient: gradient, glowColor: glow, passes: passes)
                case .marquee:
                    return MarqueeView(frame: frame, gradient: gradient)
                case .targetLock:
                    return TargetLockView(frame: frame, gradient: gradient, glowColor: glow)
                case .heartbeat:
                    return HeartbeatView(frame: frame, gradient: gradient, glowColor: glow)
                case .shockwave:
                    return ShockwaveView(frame: frame, gradient: gradient, glowColor: glow)
                case .supernova:
                    return SupernovaView(frame: frame, gradient: gradient, glowColor: glow)
                case .lightning:
                    return LightningView(frame: frame, gradient: gradient, glowColor: glow)
                case .aurora:
                    return AuroraView(frame: frame, gradient: gradient)
                case .breathe:
                    return BreatheView(frame: frame, gradient: gradient, glowColor: glow)
                case .classic:
                    return ClassicFlashView(frame: frame, gradient: gradient, glowColor: glow, flashes: count)
                }
            }
            alertWindows.append((window, kind))
            let name = screen.localizedName
            window.play { [weak self] in
                // Paired with the "alert —" line above: if the app dies and
                // this never shows, it died mid-animation, not in cleanup.
                Log.write("[overlay] \(style.rawValue) finished on \(name)")
                Task { @MainActor in
                    self?.alertWindows.removeAll { $0.window === window }
                    Log.write("[overlay] window released, \(self?.alertWindows.count ?? -1) still up")
                    // The animation's done; if it's still waiting on you, the
                    // light stays on.
                    self?.updateRail()
                }
            }
        }
    }

    private func celebrateAll() {
        let calm = reduceMotion
        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen) { frame in
                SuccessRippleView(frame: frame, reduceMotion: calm)
            }
            celebrationWindows.append(window)
            window.play { [weak self] in
                Task { @MainActor in
                    self?.celebrationWindows.removeAll { $0 === window }
                }
            }
        }
    }

    /// Fades any in-flight alert. The windows still clean themselves up via
    /// their `play` completion once the underlying animations finish.
    private func dismissAlerts() {
        alertWindows.forEach { $0.window.fadeOut() }
    }

    // MARK: Hold rail

    /// Shows, recolours or clears the steady rail to match what's waiting.
    private func updateRail() {
        let want: AlertKind? = FlashSettings.shared.holdUntilAnswered ? topKind : nil
        guard want != railKind else { return }
        railWindows.forEach { $0.retire() }
        railWindows.removeAll()
        railKind = want
        guard let want else {
            Log.write("[controller] hold rail off")
            return
        }
        let preset = FlashSettings.shared.color(for: want)
        let gradient = preset == .random ? FlashColor.randomVividGradient() : preset.gradient
        let calm = reduceMotion
        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen) { frame in HoldRailView(frame: frame, gradient: gradient, calm: calm) }
            // Under the alerts, so a reminder pulse draws over it.
            window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue)
            railWindows.append(window)
            window.play {}
        }
        railScreens = NSScreen.screens.map(\.frame)
        Log.write("[controller] hold rail on for \(want.rawValue) until it's answered")
    }

    /// A display came or went: redraw the rail on the screens there are now.
    fileprivate func rebuildRail() {
        guard railKind != nil else { return }
        let screens = NSScreen.screens.map(\.frame)
        guard screens != railScreens else { return }
        Log.write("[controller] displays changed: redrawing the hold rail on \(screens.count) screen(s)")
        railWindows.forEach { $0.retire() }
        railWindows.removeAll()
        railKind = nil
        updateRail()
    }

    // MARK: Checks

    private static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Sleeps until the ledger's next check is due, then runs the checks.
    private func scheduleCheck() {
        checkTask?.cancel()
        checkTask = nil
        guard let next = ledger.nextCheck else { return }
        checkTask = Task { @MainActor [weak self] in
            let wait = next.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            self?.runChecks(reason: nil)
        }
    }

    /// Asks each prompt that's due whether it's still up. One that is gets
    /// another interval; one that isn't, or whose engine can't say, is
    /// cleared so its id can alert again. Wall-clock based, so after a sleep
    /// everything overdue is checked at once.
    fileprivate func runChecks(reason: String?) {
        let now = Date()
        if let reason, !ledger.isEmpty { Log.write("[controller] \(reason): checking \(ledger.prompts.count) waiting prompt(s)") }
        for (id, probed) in ledger.due(at: now) {
            let up = Int(ledger.prompts[id].map { now.timeIntervalSince($0.began) } ?? 0)
            if probed, let probe = probes[id], probe.isUp() {
                ledger.stillUp(id, at: now)
                Log.write("[controller] '\(id)' still waiting after \(up)s — light stays on")
            } else {
                Log.write("[controller] '\(id)' \(probed ? "is gone without an answer" : "never resolved") after \(up)s — clearing so it can rearm")
                probes[id]?.abandoned()
                resolve(id, success: false)
            }
        }
        scheduleCheck()
    }

    /// Back at the desk (screens woke, screen unlocked): whatever is still
    /// waiting pulses again and the rail is redrawn, since an alert that
    /// played to a sleeping display was never seen. Overdue checks run
    /// first, so nothing that ended while asleep comes back. Not while the
    /// lock screen is up: the overlay can't draw over it, and the unlock
    /// that follows is the moment you can see it.
    fileprivate func showAgain(reason: String) {
        runChecks(reason: nil)
        guard let kind = topKind, !Self.screenIsLocked,
              Date().timeIntervalSince(lastShownAgain) > 2 else { return }
        lastShownAgain = Date()
        Log.write("[controller] \(reason): still waiting on \(kind.rawValue), showing it again")
        pulseAll(kind: kind)
        railWindows.forEach { $0.retire() }
        railWindows.removeAll()
        railKind = nil
        updateRail()
    }

    private func scheduleReminder() {
        reminderTask?.cancel()
        let interval = FlashSettings.shared.reminderInterval.rawValue
        guard interval > 0 else { return }
        reminderTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, !self.activeTriggers.isEmpty else { return }
                self.pulseAll(kind: self.topKind ?? .auth, escalated: true)
            }
        }
    }
}
