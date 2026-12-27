import Foundation
import XCTest
import YardletRemote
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

    func testReadingOnForASearchEndsWhenNothingMoreCanBeRead() async {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var asked = 0
        await model.loadArchivedTasks(upTo: 5) {
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 0)
        model.archiveCursor = "40"
        await model.loadArchivedTasks(upTo: 5) {
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.archiveCursor, "40")
    }

    func testARowNamesItsProjectAndTheShortNameOfTheHarness() {
        let row = ArchivedTaskList.Row(title: "Notes", harness: .claudeCode, project: "Office", folder: nil)
        let short = HarnessCatalog.descriptor(for: .claudeCode)?.shortName
        XCTAssertEqual(row.place, "Office · \(short ?? "")")
    }
}
