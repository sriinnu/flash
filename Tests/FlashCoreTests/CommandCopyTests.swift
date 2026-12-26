import Foundation
import Testing
@testable import FlashCore

@Suite struct CommandCopyTests {
    @Test func preservesLongMultilineInput() {
        let command = "printf '%s' " + String(repeating: "abc", count: 120) + "\ngit diff --stat"
        let call = ToolCall(["tool_name": "Bash", "tool_input": ["command": command]])
        #expect(!call.summary.contains(command))
        #expect(call.copyableCommand == command)
    }

    @Test func masksRecognizedSecretsBeforeCopying() {
        let token = "ghp_" + String(repeating: "aB3x", count: 9)
        let call = ToolCall(["tool_name": "Bash", "tool_input": ["command": "echo " + token]])
        #expect(call.copyableCommand?.contains(token) == false)
    }

    @Test func refusesToInferCommandsFromOtherFields() {
        #expect(ToolCall(["tool_name": "Read", "tool_input": ["command": "pwd"]]).copyableCommand == nil)
        #expect(ToolCall(["tool_name": "Bash", "tool_input": ["command": " \n"]]).copyableCommand == nil)
        #expect(PromptOrigin.hookSource(from: -1) == nil)
    }
}
