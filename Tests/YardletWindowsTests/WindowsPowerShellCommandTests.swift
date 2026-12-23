import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPowerShellCommandTests: XCTestCase {
    func testCodexsPowerShellWrapperComesOffOnlyInItsExactShape() {
        let wrapped: [(String, String)] = [
            (#"'C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe' -Command 'Get-ChildItem $HOME'"#,
             "Get-ChildItem $HOME"),
            (#"'C:\Program Files\PowerShell\7\pwsh.exe' -NoLogo -NoProfile -Command "echo 'a b'""#, "echo 'a b'"),
            ("pwsh -c Get-Date", "Get-Date"),
            ("powershell.exe -Command 'try { [Console]::OutputEncoding=[System.Text.Encoding]::UTF8 } catch {}\nGet-Date'",
             "Get-Date"),
            ("/bin/bash -lc 'swift test'", "swift test")
        ]
        for (command, inner) in wrapped { XCTAssertEqual(CodexShellCommand.innerScript(of: command), inner, command) }
        for command in ["pwsh -File build.ps1", "pwsh -Command", "pwsh -Command 'Get-Date' extra", "pwsh", "",
                        "pwsh -Command 'Get-Date'; Remove-Item x", #"C:\tools\pwsh.exe -Command Get-Date"#, "Get-Date"] {
            XCTAssertNil(CodexShellCommand.innerScript(of: command), command)
            XCTAssertEqual(CodexShellCommand.displayed(command), command)
        }
    }

    func testClaudesPowerShellToolReadsAsACommand() throws {
        let activity = HarnessActivity(id: "t1", kind: "PowerShell", title: "PowerShell", detail: "Get-ChildItem",
                                       input: "Get-ChildItem\n\ndescription: List the files", output: "a.txt")
        let kind = ConversationActivityProjection.kind(activity, harness: .claudeCode, phase: .completed, isApproved: false)
        guard case let .command(command) = kind else { return XCTFail("\(kind)") }
        XCTAssertEqual(command.command, "Get-ChildItem")
        XCTAssertEqual(command.description, "List the files")
        XCTAssertEqual(command.output, "a.txt")
        guard case let .command(text, description)? = ClaudeProtocol.preview(toolName: "PowerShell", input: .object([
            "command": .string("Remove-Item old.txt"), "description": .string("Remove a file")
        ])) else { return XCTFail("No preview") }
        XCTAssertEqual(text.text, "Remove-Item old.txt")
        XCTAssertEqual(description, "Remove a file")
    }
}
