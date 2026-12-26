import AppKit
import FlashCore

/// Only focus processes we observed for this wait. Never launch an app by
/// name, send keystrokes or guess from whichever app was frontmost.
@MainActor
struct PromptDestination: Identifiable {
    let token = UUID()
    let id: String
    let label: String
    let host: ProcessIdentity?
    let helper: ProcessIdentity?
    let terminal: TerminalSession?

    init(id: String, label: String, host: ProcessIdentity? = nil, helper: ProcessIdentity? = nil, terminal: TerminalSession? = nil) {
        self.id = id
        self.host = host
        self.helper = helper
        self.terminal = terminal
        let name = host.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        self.label = [name, terminal.map { String($0.device.dropFirst(5)) }, label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func origin(from pid: Int32) -> PromptOrigin? {
        PromptOrigin.find(from: pid) { candidate in
            candidate != getpid() && NSRunningApplication(processIdentifier: candidate)?.activationPolicy == .regular
        }
    }

    func target() -> NSRunningApplication? {
        if let helper {
            guard helper.isAlive else { return nil }
            // flash-askpass launches its own dialog after prompt.begin.
            let children = ProcessSnapshot.table().values.filter {
                $0.ppid == helper.pid && $0.name == "osascript"
            }
            if children.count == 1, let child = children.first, helper.isAlive,
               let dialog = NSRunningApplication(processIdentifier: child.pid) {
                return dialog
            }
        }
        guard let host, host.isAlive, host.pid != getpid() else { return nil }
        return NSRunningApplication(processIdentifier: host.pid)
    }

    func focus() -> Bool {
        guard let app = target(), !app.isTerminated else { return false }
        NSApp.yieldActivation(to: app)
        return app.activate(options: [])
    }
}
