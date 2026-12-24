import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsArchivedTaskListTests: XCTestCase {
    private func record(_ title: String, harness: HarnessKind) -> ArchivedSessionRecord {
        let session = SessionRecord(harness: harness, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: title)
        return ArchivedSessionRecord(session: session, archivedAt: .now, isProviderArchived: false)
    }

    func testTheSearchFindsTitlesProjectsAndHarnesses() {
        let codex = record("Fix the parser", harness: .codex), claude = record("Weekly notes", harness: .claudeCode)
        func found(_ query: String) -> [ArchivedSessionRecord] {
            ArchivedTaskList.matches([codex, claude], query: query) { $0.id == codex.id ? "Compiler" : "Office" }
        }
        XCTAssertEqual(found(""), [codex, claude])
        XCTAssertEqual(found("PARSER"), [codex])
        XCTAssertEqual(found("office"), [claude])
        XCTAssertEqual(found("nothing"), [])
    }

    func testARowNamesItsProjectAndTheShortNameOfTheHarness() {
        let row = ArchivedTaskList.Row(title: "Notes", harness: .claudeCode, project: "Office", folder: nil)
        let short = HarnessCatalog.descriptor(for: .claudeCode)?.shortName
        XCTAssertEqual(row.place, "Office · \(short ?? "")")
    }
}
