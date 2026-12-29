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
            var search = ArchivedTaskSearch()
            return search.matches([codex, claude], query: query) { $0.id == codex.id ? "Compiler" : "Office" }
        }
        XCTAssertEqual(found(""), [codex, claude])
        XCTAssertEqual(found("PARSER"), [codex])
        XCTAssertEqual(found("office"), [claude])
        XCTAssertEqual(found("nothing"), [])
    }

    func testAnEarlierTitleFindsItsTaskAmongTasksOfOneProject() {
        let renamed = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Now",
                                    previousTitles: ["Before"])
        let task = ArchivedSessionRecord(session: renamed, archivedAt: .now, isProviderArchived: false)
        let others = (0..<50).map { record("Task \($0)", harness: .codex) }
        func found(_ query: String) -> [ArchivedSessionRecord] {
            var search = ArchivedTaskSearch()
            return search.matches(others + [task], query: query) { _ in "Office" }
        }
        XCTAssertEqual(found("before"), [task])
        XCTAssertEqual(found("task 49"), [others[49]])
        XCTAssertEqual(found("OFFICE").count, 51)
    }

    func testARedrawComparesNoWordsAgain() {
        var tasks = (0..<200).map { record("Task \($0)", harness: .codex) }
        var search = ArchivedTaskSearch()
        XCTAssertTrue(search.isEmpty(in: tasks, query: "notes") { _ in "Office" })
        let once = search.compared
        XCTAssertEqual(once, 202)
        XCTAssertEqual(search.matches(tasks, query: "notes") { _ in "Office" }, [])
        tasks.remove(at: 3)
        XCTAssertEqual(search.matches(tasks, query: "notes") { _ in "Office" }, [])
        XCTAssertEqual(search.compared, once)
        let notes = record("Weekly notes", harness: .codex)
        XCTAssertEqual(search.matches(tasks + [notes], query: "notes") { _ in "Office" }, [notes])
        XCTAssertEqual(search.compared, once + 1, "only the new title")
        XCTAssertEqual(search.matches(tasks + [notes], query: "task 7") { _ in "Office" }.count, 11)
    }

    func testAProjectIsNamedOnceForAllItsTasks() {
        let projects = [Project(name: "Office", primaryRoot: URL(filePath: "C:/work"))]
        var tasks = (0..<200).map { record("Task \($0)", harness: .codex) }
        var names = ArchivedProjectNames(), asked = 0
        func named(_ projects: [Project], as name: String) -> [UUID: String] {
            names.names(of: tasks, in: projects) { _ in
                asked += 1
                return name
            }
        }
        XCTAssertEqual(named(projects, as: "Office").count, 200)
        XCTAssertEqual(asked, 1)
        let gone = tasks.removeFirst()
        XCTAssertNil(named(projects, as: "Wrong")[gone.id])
        XCTAssertEqual(asked, 1, "a task that left asks for no name")
        let renamed = [Project(name: "Home", primaryRoot: URL(filePath: "C:/work"))]
        XCTAssertEqual(Set(named(renamed, as: "Home").values), ["Home"])
        XCTAssertEqual(asked, 2)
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
