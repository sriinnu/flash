import Foundation
import Testing
@testable import Flash

/// Exercise the bundled scripts and real event parser without a key, a running
/// app or access to the user's inbox. Only ssh-keygen is replaced.
struct SigningHelperTests {
    private let folder: URL
    private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tools")

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private func run(_ tool: String, _ arguments: [String], status: Int = 0) throws -> Process {
        let process = Process()
        process.executableURL = tools.appendingPathComponent(tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = [
            "PATH": "/usr/bin:/bin", "FLASH_INBOX": folder.path, "TMPDIR": folder.path,
            "FLASH_SSH_KEYGEN": folder.appendingPathComponent("keygen").path,
            "SSH_ASKPASS_PROMPT": "none", "TEST_EXIT": String(status), "CLAUDECODE": "1"
        ]
        try process.run()
        return process
    }

    private func events(_ count: Int) throws -> [[String: String]] {
        let deadline = Date().addingTimeInterval(5)
        repeat {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "event" }
            if files.count >= count {
                return try files.map { EventInbox.parse(try String(contentsOf: $0, encoding: .utf8)) }
            }
            Thread.sleep(forTimeInterval: 0.02)
        } while Date() < deadline
        throw CocoaError(.fileReadNoSuchFile)
    }

    @Test func overlappingSignaturesKeepSeparateResults() throws {
        defer { cleanUp() }
        let stub = folder.appendingPathComponent("keygen")
        try """
        #!/bin/bash
        for ((i=0; i<200; i++)); do
            [[ -f "$FLASH_INBOX/go" ]] && exit "$TEST_EXIT"
            sleep 0.05
        done
        exit 99
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        try "sk-ssh-ed25519@openssh.com fixture".write(to: folder.appendingPathComponent("key.pub"),
                                                       atomically: true, encoding: .utf8)
        let tool = "git-ssh-keygen-flash"
        let first = try run(tool, ["-Y", "sign", "-f", "key"])
        let second = try run(tool, ["-Y", "sign", "-f", "key.pub"], status: 17)
        let starts = try events(2)
        #expect(Set(starts.compactMap { $0["id"] }).count == 2)
        #expect(starts.allSatisfy { $0["event"] == "prompt.begin" && $0["kind"] == "touch" && $0["actor"] == "agent" })
        try Data().write(to: folder.appendingPathComponent("go"))
        first.waitUntilExit()
        second.waitUntilExit()
        #expect(first.terminationStatus == 0)
        #expect(second.terminationStatus == 17)
        let all = try events(4)
        for process in [first, second] {
            let id = try #require(starts.first { $0["pid"] == String(process.processIdentifier) }?["id"])
            let end = try #require(all.first { $0["event"] == "prompt.end" && $0["id"] == id })
            #expect(end["ok"] == (process.terminationStatus == 0 ? "1" : "0"))
        }

        try "ssh-ed25519 fixture desk-key".write(to: folder.appendingPathComponent("plain.pub"),
                                                 atomically: true, encoding: .utf8)
        for args in [["-Y", "verify", "-f", "key.pub"], ["-Y", "sign", "-f", "plain.pub"]] {
            let passthrough = try run(tool, args, status: 5)
            passthrough.waitUntilExit()
            #expect(passthrough.terminationStatus == 5)
        }
        let final = try events(4)
        #expect(final.count == 4)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("flash-signing-result").path))
    }

    @Test(arguments: [SIGINT, SIGHUP, SIGTERM])
    func askpassEndsOnce(signal: Int32) throws {
        defer { cleanUp() }
        let process = try run("flash-askpass", ["Confirm user presence"])
        defer { if process.isRunning { process.terminate() } }
        let start = try #require(try events(1).first)
        #expect(start["event"] == "prompt.begin")
        #expect(kill(process.processIdentifier, signal) == 0)
        let all = try events(2)
        process.waitUntilExit()
        let end = try #require(all.first { $0["event"] == "prompt.end" })
        #expect(end["id"] == start["id"])
        #expect(end["ok"] == (signal == SIGTERM ? "1" : "0"))
        #expect(process.terminationStatus == (signal == SIGTERM ? 0 : 130))
    }

    @Test func legacyResultIsConsumedOnce() throws {
        defer { cleanUp() }
        let file = folder.appendingPathComponent("flash-signing-result")
        for value in ["0\n", "1", "invalid"] {
            try value.write(to: file, atomically: true, encoding: .utf8)
            #expect(SignTrigger.consumeSuccess(at: file) == (value == "0\n"))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(!SignTrigger.consumeSuccess(at: file))
        }
    }
}
