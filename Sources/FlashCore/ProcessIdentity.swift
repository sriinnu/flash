import Darwin

/// One particular process: its pid plus its start time, so a pid the
/// kernel has since handed to something else doesn't count as the same
/// process. Used to ask "is the helper that opened this prompt still
/// running?" (flash-askpass lives exactly as long as its dialog).
public struct ProcessIdentity: Equatable, Sendable {
    public let pid: Int32
    /// Start time in microseconds since the epoch.
    public let started: UInt64

    /// The process running as `pid` now, or nil if there's none (or it
    /// isn't ours to read: libproc only answers for the same user).
    public init?(pid: Int32) {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        self.pid = pid
        self.started = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    init(pid: Int32, started: UInt64) {
        self.pid = pid
        self.started = started
    }

    /// Still the same process: the pid exists and started when it did.
    public var isAlive: Bool { ProcessIdentity(pid: pid) == self }
}
