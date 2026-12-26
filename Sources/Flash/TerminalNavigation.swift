import AppKit
import FlashCore

enum TerminalNavigation: String, Sendable {
    case ghostty = "com.mitchellh.ghostty"
    case terminal = "com.apple.Terminal"

    /// Only requested after an explicit click. A first-use Automation prompt
    /// can stay up indefinitely, so keep it off the main thread.
    func permission() async -> Bool {
        await Task.detached {
            let target = NSAppleEventDescriptor(bundleIdentifier: self.rawValue)
            return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr
        }.value
    }

    /// The only interpolated value is an OS-derived, allowlisted device.
    /// Search every window and refuse missing or ambiguous matches.
    func script(device: String) -> String? {
        guard TerminalSession.validDevice(device) else { return nil }
        switch self {
        case .ghostty:
            return """
            if application id "com.mitchellh.ghostty" is not running then return false
            tell application id "com.mitchellh.ghostty"
                with timeout of 3 seconds
                    set matchesFound to {}
                    repeat with surfaceRef in (get terminals)
                        if (tty of surfaceRef) is "\(device)" then set end of matchesFound to contents of surfaceRef
                    end repeat
                    if (count of matchesFound) is not 1 then return false
                    set targetSurface to item 1 of matchesFound
                    if (tty of targetSurface) is not "\(device)" then return false
                    focus targetSurface
                    activate
                    return true
                end timeout
            end tell
            """
        case .terminal:
            return """
            if application id "com.apple.Terminal" is not running then return false
            tell application id "com.apple.Terminal"
                with timeout of 3 seconds
                    set matchesFound to 0
                    repeat with winRef in (get windows)
                        repeat with tabRef in (get tabs of winRef)
                            if (tty of tabRef) is "\(device)" then
                                set targetWindow to contents of winRef
                                set targetTab to contents of tabRef
                                set matchesFound to matchesFound + 1
                            end if
                        end repeat
                    end repeat
                    if matchesFound is not 1 then return false
                    if (tty of targetTab) is not "\(device)" then return false
                    set selected tab of targetWindow to targetTab
                    set miniaturized of targetWindow to false
                    set frontmost of targetWindow to true
                    activate
                    return true
                end timeout
            end tell
            """
        }
    }

    @MainActor
    func select(_ device: String) -> Bool {
        guard let source = script(device: device), let script = NSAppleScript(source: source) else { return false }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        return error == nil && result.booleanValue
    }
}
