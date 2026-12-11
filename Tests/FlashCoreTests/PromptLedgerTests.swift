import Foundation
import Testing
@testable import FlashCore

@Suite struct PromptLedgerTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func beginIsOncePerID() {
        var ledger = PromptLedger()
        let first = ledger.begin("fido", kind: .auth, probed: true, at: t0)
        let again = ledger.begin("fido", kind: .auth, probed: true, at: t0 + 5)
        #expect(first && !again)
        #expect(ledger.prompts["fido"]?.began == t0)
        let ended = ledger.end("fido"), endedTwice = ledger.end("fido")
        #expect(ended == .auth && endedTwice == nil)
        #expect(ledger.isEmpty)
    }

    @Test func keyPromptOutranksAgent() {
        var ledger = PromptLedger()
        #expect(ledger.topKind == nil)
        ledger.begin("agent:a", kind: .agentWaiting, probed: false, at: t0)
        #expect(ledger.topKind == .agentWaiting)
        ledger.begin("auth:SecurityAgent", kind: .auth, probed: true, at: t0)
        #expect(ledger.topKind == .auth)
        ledger.end("auth:SecurityAgent")
        #expect(ledger.topKind == .agentWaiting)
    }

    @Test func checksFallDuePerKind() {
        var ledger = PromptLedger()
        ledger.begin("fido", kind: .auth, probed: true, at: t0)
        ledger.begin("agent:a", kind: .agentWaiting, probed: false, at: t0)
        #expect(ledger.nextCheck == t0 + 45)
        #expect(ledger.due(at: t0 + 44).isEmpty)
        let due = ledger.due(at: t0 + 45)
        #expect(due.map(\.id) == ["fido"] && due.map(\.probed) == [true])
        #expect(ledger.due(at: t0 + 600).map(\.id) == ["agent:a", "fido"])
    }

    /// The bug this type exists for: a prompt still up must not be cleared.
    @Test func stillUpPushesTheCheckOut() {
        var ledger = PromptLedger()
        ledger.begin("auth:SecurityAgent", kind: .auth, probed: true, at: t0)
        ledger.stillUp("auth:SecurityAgent", at: t0 + 45)
        #expect(ledger.due(at: t0 + 89).isEmpty)
        #expect(ledger.nextCheck == t0 + 90)
        #expect(ledger.contains("auth:SecurityAgent"))
        ledger.stillUp("gone", at: t0 + 45)   // unknown id: no entry appears
        #expect(!ledger.contains("gone"))
    }

    @Test func waitingOnKind() {
        var ledger = PromptLedger()
        ledger.begin("prompt:1", kind: .auth, probed: true, at: t0)
        ledger.begin("prompt:2", kind: .auth, probed: true, at: t0)
        ledger.end("prompt:1")
        #expect(ledger.isWaiting(on: .auth))
        #expect(!ledger.isWaiting(on: .agentWaiting))
        ledger.removeAll()
        #expect(!ledger.isWaiting(on: .auth) && ledger.nextCheck == nil)
    }
}

@Suite struct ProcessIdentityTests {
    @Test func thisProcessIsAlive() throws {
        let me = try #require(ProcessIdentity(pid: getpid()))
        #expect(me.isAlive)
    }

    @Test func reusedPIDIsNotTheSameProcess() throws {
        let me = try #require(ProcessIdentity(pid: getpid()))
        #expect(!ProcessIdentity(pid: me.pid, started: me.started + 1).isAlive)
    }

    @Test func exitedProcessIsNotAlive() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        let pid = child.processIdentifier
        let seen = ProcessIdentity(pid: pid)   // may already be gone; that's fine
        child.waitUntilExit()
        #expect(seen?.isAlive != true)
        #expect(ProcessIdentity(pid: 0) == nil && ProcessIdentity(pid: -1) == nil)
    }
}
