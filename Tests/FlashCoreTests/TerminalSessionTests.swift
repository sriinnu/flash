import Darwin
import Foundation
import Testing
@testable import FlashCore

@Suite struct TerminalSessionTests {
    @Test func onlyLocalTTYPathsReachTheScript() {
        #expect(TerminalSession.validDevice("/dev/ttys012"))
        for bad in ["/dev/tty", "/dev/ttys", "/dev/ttys003\n", "/dev/ttys004\"", "ttys000", "/dev/console"] {
            #expect(!TerminalSession.validDevice(bad))
        }
    }

    /// Two synthetic tabs, both running the same command in the same folder.
    /// No terminal UI, Apple Events or user input required.
    @Test func distinguishesSessionsAndRejectsClosedTab() throws {
        var inputs: [Pipe] = []
        var children: [Process] = []
        defer {
            for process in children where process.isRunning { process.terminate(); process.waitUntilExit() }
        }
        func tab() throws -> (TerminalSession, ProcessIdentity) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            proc.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "echo $$; read -t 5 answer"]
            let input = Pipe()
            inputs.append(input)
            proc.standardInput = input
            let output = Pipe()
            proc.standardOutput = output
            try proc.run()
            children.append(proc)
            let data = output.fileHandleForReading.availableData
            let pid = try #require(Int32(String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)))
            let host = try #require(ProcessIdentity(pid: proc.processIdentifier))
            let info = try #require(PromptOrigin.find(from: pid) { $0 == host.pid })
            return (try #require(info.terminal), host)
        }
        let (first, host) = try tab()
        let (second, otherHost) = try tab()
        #expect(first.device != second.device)
        #expect(first.isCurrent(in: host))
        #expect(second.isCurrent(in: otherHost))
        let reused = ProcessIdentity(pid: first.anchor.pid, started: first.anchor.started + 1)
        #expect(!TerminalSession(anchor: reused, device: first.device).isCurrent(in: host))
        #expect(!TerminalSession(anchor: first.anchor, device: second.device).isCurrent(in: host))
        #expect(!first.isCurrent(in: otherHost))
        inputs[0].fileHandleForWriting.write(Data([10]))
        children[0].waitUntilExit()
        #expect(!first.isCurrent(in: host))
        #expect(second.isCurrent(in: otherHost))
        inputs[1].fileHandleForWriting.write(Data([10]))
        children[1].waitUntilExit()
    }
}
