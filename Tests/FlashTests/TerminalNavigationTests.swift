import AppKit
import Testing
@testable import Flash

@MainActor
@Suite struct TerminalNavigationTests {
    /// Exercise the shipped search loop, substituting only its two Terminal
    /// queries. Never request Automation permission or focus real tabs in CI.
    private func search(_ windowIDs: String) throws -> String? {
        let source = try #require(TerminalNavigation.terminal.script(device: "/dev/ttys004"))
        let start = try #require(source.range(of: "set matchesFound to 0"))
        let end = try #require(source.range(of: "if (tty of tab targetIndex"))
        let scan = source[start.lowerBound..<end.lowerBound]
            .replacingOccurrences(of: "(get id of every window)", with: windowIDs)
            .replacingOccurrences(of: "(get tty of every tab of window id candidateID)",
                                  with: "fixtureTabs(candidateID)")
        let fixture = """
        on fixtureTabs(windowID)
            if windowID is 10 then error number -1728
            if windowID is 20 then return {"/dev/ttys003", "/dev/ttys004"}
            if windowID is 30 then return {"/dev/ttys004"}
            return {}
        end fixtureTabs

        \(scan)
        return (targetID as text) & "/" & (targetIndex as text)
        """
        let script = try #require(NSAppleScript(source: fixture))
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        try #require(error == nil)
        return result.stringValue
    }

    @Test func skipsMissingAndTablessWindows() throws {
        #expect(try search("{missing value, 10, 20, 40}") == "20/2")
    }

    @Test func refusesAmbiguousAndMissingDevices() throws {
        #expect(try search("{20, 10, 30}") == "false")
        #expect(try search("{missing value, 10, 40}") == "false")
    }
}
