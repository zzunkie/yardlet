import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsProblemReportTests: XCTestCase {
    private let redaction = ProblemReport.Redaction(homePath: "C:\\Users\\jdoe", userNames: ["jdoe"])

    private func fields(_ url: URL) throws -> [String: String] {
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    func testTheFormNamesWindowsAndTheAgents() throws {
        let facts = ProblemReport.Facts.current(agents: [.init(name: "Codex", version: "0.163.0"), .init(name: "Claude Code")])
        let report = try fields(ProblemReport.url(facts: facts, harness: nil, message: nil))
        XCTAssertEqual(Set(report.keys), ["template", "version", "macos", "agent"])
        XCTAssertTrue(report["macos"]?.hasPrefix("Windows 1") == true, report["macos"] ?? "")
        XCTAssertEqual(report["agent"], "Codex 0.163.0")
    }

    func testALongErrorIsCutToAnAddressWindowsOpens() throws {
        let facts = ProblemReport.Facts.current(agents: [.init(name: "Codex", version: "0.163.0")])
        let messages = [String(repeating: "stream error: unexpected status 502\n", count: 200),
                        String(repeating: "오류 ", count: 900)]
        for message in messages {
            let url = ProblemReport.url(facts: facts, harness: .codex, message: message)
            XCTAssertLessThan(url.absoluteString.count, 2_048)
            XCTAssertGreaterThan(url.absoluteString.count, 1_900)
            let report = try fields(url)
            XCTAssertEqual(report["agent"], "Codex 0.163.0")
            XCTAssertTrue(report["what-happened"]?.contains(message.prefix(100)) == true)
            XCTAssertTrue(report["what-happened"]?.hasSuffix("\n…\n```\n") == true)
        }
        let short = try fields(ProblemReport.url(facts: facts, harness: .codex, message: "stream error"))
        XCTAssertTrue(short["what-happened"]?.hasSuffix("\nstream error\n```\n") == true)
    }

    func testAnErrorLosesTheHomeFolderInEverySpelling() throws {
        let message = """
            Could not read C:\\Users\\jdoe\\work\\plan.md, c:/users/JDOE/notes.txt, /C:/Users/jdoe/a.txt or \
            {"path":"C:\\\\Users\\\\jdoe\\\\b.txt"}; D:\\Users\\someone\\c.txt belongs to jdoe
            """
        XCTAssertEqual(redaction.apply(message), """
            Could not read ~\\work\\plan.md, ~/notes.txt, ~/a.txt or \
            {"path":"~\\\\b.txt"}; D:\\Users\\<user>\\c.txt belongs to <user>
            """)
    }

    func testAnErrorOfAShellLosesTheHomeFolderToo() {
        let redaction = ProblemReport.Redaction(homePath: "C:\\Users\\Jane Doe", userNames: ["jdoe"])
        let message = "bash: /c/Users/Jane Doe/work/run.sh: No such file; /mnt/c/users/jane doe/a.txt; /C/Users/Jane Doe"
        XCTAssertEqual(redaction.apply(message), "bash: ~/work/run.sh: No such file; ~/a.txt; ~")
    }

    func testAHomeFolderWithAnotherNameThanTheAccountIsLeftOutOfAFoldersName() {
        let redaction = ProblemReport.Redaction(homePath: "C:\\Users\\janed", userNames: ["Jane Doe"])
        XCTAssertEqual(redaction.apply("No folder D:\\claude\\projects\\C--Users-janed-work"),
                       "No folder D:\\claude\\projects\\C--Users-<user>-work")
    }

    func testTheAccountLogNamesNeitherTheHomeFolderNorAnAddress() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).log")
        let home = FileManager.default.homeDirectoryForCurrentUser
        defer { try? FileManager.default.removeItem(at: file) }
        AccountCheckLog.fileURL = file
        defer { AccountCheckLog.fileURL = nil }
        AccountCheckLog.record(.init(event: "turn-refused", harness: "claude", account: "default",
                                     runtime: home.appending(path: "bin/claude.exe").path(percentEncoded: false),
                                     configHome: home.appending(path: "claude").nativePath,
                                     failure: "someone@example.com has no access; see \(home.nativePath)\\a.log"))
        let line = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        XCTAssertEqual([line["runtime"], line["configHome"], line["failure"]],
                       ["~/bin/claude.exe", "~\\claude", "<email> has no access; see ~\\a.log"])
    }

    func testThisComputersHomeFolderIsLeftOut() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = home.appending(path: "work").appending(path: "plan.md")
        for path in [file.nativePath, file.path, file.path(percentEncoded: false)] {
            XCTAssertFalse(ProblemReport.Redaction.current.apply("Could not read \(path)").contains(home.lastPathComponent), "one spelling")
        }
    }
}
