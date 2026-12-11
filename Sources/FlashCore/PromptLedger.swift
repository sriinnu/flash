import Foundation

/// Everything waiting on you right now, and when to check that each prompt
/// is still there. Pure state: the caller passes the time, so tests drive
/// the clock and the app owns every timer and side effect.
///
/// The check exists because an engine can die mid-prompt (a killed helper,
/// an unplugged key) without ever reporting the end. A prompt nobody ends
/// would otherwise stay "active" forever and swallow every later alert for
/// its id. But a blind timeout is wrong too: a keychain dialog can sit for
/// minutes, and the light has to stay on for as long as it does. So when a
/// check falls due, a prompt whose engine can answer "still up?" is asked
/// (`probed`), and only one whose engine can't is cleared on the timer.
public struct PromptLedger: Sendable {

    public struct Prompt: Equatable, Sendable {
        public let kind: AlertKind
        public let began: Date
        /// The engine can say whether the prompt is still up.
        public let probed: Bool
        public fileprivate(set) var checkAt: Date
    }

    public private(set) var prompts: [String: Prompt] = [:]

    public init() {}

    /// How long between checks. An agent can sit on a permission prompt for
    /// minutes while you're away, so with no way to ask it gets longer.
    public static func checkInterval(for kind: AlertKind) -> TimeInterval {
        kind == .agentWaiting ? 600 : 45
    }

    /// Starts tracking a prompt. `false` if that id is already waiting.
    @discardableResult
    public mutating func begin(_ id: String, kind: AlertKind, probed: Bool, at now: Date) -> Bool {
        guard prompts[id] == nil else { return false }
        prompts[id] = Prompt(kind: kind, began: now, probed: probed,
                             checkAt: now.addingTimeInterval(Self.checkInterval(for: kind)))
        return true
    }

    /// Stops tracking a prompt; its kind, or nil if it wasn't waiting.
    @discardableResult
    public mutating func end(_ id: String) -> AlertKind? {
        prompts.removeValue(forKey: id)?.kind
    }

    public mutating func removeAll() { prompts.removeAll() }

    public var isEmpty: Bool { prompts.isEmpty }
    public func contains(_ id: String) -> Bool { prompts[id] != nil }
    public func isWaiting(on kind: AlertKind) -> Bool { prompts.values.contains { $0.kind == kind } }

    /// The most urgent thing waiting. A key prompt outranks an agent: it
    /// times out on its own.
    public var topKind: AlertKind? {
        if prompts.isEmpty { return nil }
        return isWaiting(on: .auth) ? .auth : prompts.values.first?.kind
    }

    /// When the next check falls due.
    public var nextCheck: Date? { prompts.values.map(\.checkAt).min() }

    /// Prompts whose check is due, in id order.
    public func due(at now: Date) -> [(id: String, probed: Bool)] {
        prompts.filter { $0.value.checkAt <= now }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.probed) }
    }

    /// The engine says it's still up: check again one interval from now.
    public mutating func stillUp(_ id: String, at now: Date) {
        guard let prompt = prompts[id] else { return }
        prompts[id]?.checkAt = now.addingTimeInterval(Self.checkInterval(for: prompt.kind))
    }
}
