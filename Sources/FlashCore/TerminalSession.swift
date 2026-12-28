import Darwin
import Foundation

/// A device path can be reused when a tab closes. Bind it to the process
/// running on that TTY and its macOS host, and re-check both before focus.
public struct TerminalSession: Equatable, Sendable {
    public let anchor: ProcessIdentity
    public let device: String

    public static func validDevice(_ path: String) -> Bool {
        path.range(of: #"\A/dev/ttys[0-9]+\z"#, options: .regularExpression) != nil
    }

    public func isCurrent(in host: ProcessIdentity) -> Bool {
        guard anchor.isAlive, host.isAlive else { return false }
        let current = PromptOrigin.find(from: anchor.pid) { $0 == host.pid }
        return current?.terminal == self && current?.host == host
    }
}

public struct PromptOrigin: Sendable {
    public let host: ProcessIdentity
    public let terminal: TerminalSession?

    /// Walk through login(1) even when it runs as root. The BSD process
    /// table exposes parent and controlling device without reading argv.
    public static func find(from pid: Int32, isHost: (Int32) -> Bool) -> Self? {
        var current = pid
        var terminal: TerminalSession?
        for _ in 0..<40 {
            guard current > 1 else { break }
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0,
                  size == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == current else { return nil }
            if let identity = ProcessIdentity(pid: current) {
                if isHost(current) {
                    return Self(host: identity, terminal: terminal)
                }
                // Prefer the outer shell on the host's PTY over a nested
                // command's short-lived pseudo-terminal.
                let device = info.kp_eproc.e_tdev
                var name = [CChar](repeating: 0, count: 64)
                if device != -1, devname_r(device, S_IFCHR, &name, Int32(name.count)) != nil {
                    let path = "/dev/" + String(cString: name)
                    if TerminalSession.validDevice(path) {
                        terminal = TerminalSession(anchor: identity, device: path)
                    }
                }
            }
            current = info.kp_eproc.e_ppid
        }
        return nil
    }

    /// The hook can exit before the inbox is drained. Pass only a durable
    /// process ID and start time, never a path or a script supplied by a hook.
    public static func hookSource(from pid: Int32) -> ProcessIdentity? {
        let origin = find(from: pid) { candidate in
            var path = [CChar](repeating: 0, count: 4096)
            return proc_pidpath(candidate, &path, UInt32(path.count)) > 0
                && String(cString: path).contains(".app/Contents/MacOS/")
        }
        return origin?.terminal?.anchor ?? origin?.host
    }
}
