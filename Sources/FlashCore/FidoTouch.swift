/// UP_NEEDED reports repeat while a key waits for a touch. If the key goes
/// silent, a new report can arrive before the ledger checks the old prompt.
public struct FidoTouch: Sendable {
    public enum Update: Sendable { case started, continued, replaced }

    private var last: ContinuousClock.Instant?

    public init() {}

    public func isPending(at now: ContinuousClock.Instant) -> Bool {
        guard let last else { return false }
        return last.duration(to: now) < .seconds(5)
    }

    public mutating func keepalive(at now: ContinuousClock.Instant) -> Update {
        defer { last = now }
        guard last != nil else { return .started }
        return isPending(at: now) ? .continued : .replaced
    }

    @discardableResult
    public mutating func end() -> Bool {
        defer { last = nil }
        return last != nil
    }
}
