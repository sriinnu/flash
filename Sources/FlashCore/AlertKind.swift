/// What an alert is about. Each kind has its own motion and colour, so you
/// know what happened before reading anything. `.auth` is the original
/// alert and keeps the original settings keys. Labels, styles and colours
/// live with the settings in the app (`Settings.swift`).
public enum AlertKind: String, CaseIterable, Identifiable, Sendable {
    case auth          // security key, keychain, Touch ID, PIN: needs you
    case agentWaiting  // an agent is blocked on your approval
    case secretAccess  // an agent read a secret without asking; plays once

    public var id: String { rawValue }
}
