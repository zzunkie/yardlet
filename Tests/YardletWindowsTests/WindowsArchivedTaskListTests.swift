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

    private func answer(_ archived: [ArchivedSessionRecord], after cursor: String?) -> RemoteResponse {
        guard let page = ArchivedTaskPage(of: archived, after: cursor, lists: { _ in true }) else {
            return RemoteResponse(re: "1", ok: false, error: RemoteError(.invalidCursor))
        }
        var response = RemoteResponse(re: "1")
        response.archivedTasks = page.records.map { record in
            RemoteArchivedTask(task: RemoteTask(id: record.id.uuidString, title: record.session.title, harness: "codex",
                                                harnessName: "Codex", projectId: nil, attention: .idle, lastActivityAt: 1),
                               archivedAt: 1)
        }
        response.cursor = page.cursor
        return response
    }

    private func archived(_ count: Int) -> [ArchivedSessionRecord] {
        (0..<count).map { record("Task \($0)", harness: .codex) }
    }

    private func ids(_ reading: RemoteArchiveReading) -> [String] { reading.rows.map(\.task.id) }

    func testReadingTheArchiveAgainKeepsThePagesHeld() async {
        var tasks = archived(350)
        var reading = RemoteArchiveReading()
        var refusal = await reading.read(upTo: 3, while: { true }) { answer(tasks, after: $0) }
        XCTAssertNil(refusal)
        XCTAssertEqual(ids(reading), tasks.prefix(300).map(\.id.uuidString))
        tasks.remove(at: 150)
        tasks.insert(contentsOf: archived(1), at: 0)
        reading = RemoteArchiveReading()
        refusal = await reading.read(upTo: 3, while: { true }) { answer(tasks, after: $0) }
        XCTAssertNil(refusal)
        XCTAssertEqual(reading.pages, 3)
        XCTAssertEqual(ids(reading), tasks.prefix(300).map(\.id.uuidString), "the one deleted is gone, the new one leads")
        XCTAssertEqual(reading.cursor, tasks[299].id.uuidString)
    }

    func testATaskThatMovesBetweenPagesStandsThereOnce() async {
        var tasks = archived(190)
        var reading = RemoteArchiveReading()
        let refusal = await reading.read(upTo: 2, while: { true }) { cursor in
            if cursor != nil { tasks.insert(tasks.remove(at: 40), at: 150) }
            return answer(tasks, after: cursor)
        }
        XCTAssertNil(refusal)
        XCTAssertEqual(ids(reading), tasks.map(\.id.uuidString))
        XCTAssertNil(reading.cursor)
    }

    func testMoreGoesOnFromTheStartOnceItsPlaceWasRestored() async {
        var tasks = archived(250)
        let place = tasks.remove(at: 99).id.uuidString
        var reading = RemoteArchiveReading(after: place, pages: 1)
        XCTAssertFalse(reading.isWhole)
        let refusal = await reading.read(upTo: 2, while: { true }) { answer(tasks, after: $0) }
        XCTAssertNil(refusal)
        XCTAssertTrue(reading.isWhole)
        XCTAssertEqual(ids(reading), tasks.prefix(200).map(\.id.uuidString))
    }

    func testALongArchiveKeepsWhatWasNotReadAgain() async {
        let tasks = archived(1_300)
        var asked = 0
        var reading = RemoteArchiveReading()
        let refusal = await reading.read(upTo: 13, while: { true }) {
            asked += 1
            return answer(tasks, after: $0)
        }
        XCTAssertNil(refusal)
        XCTAssertEqual(asked, RemoteArchiveReading.longestReread)
        let restored = tasks[1_100].id.uuidString
        XCTAssertEqual(reading.unread(of: tasks, live: [restored]).map(\.id.uuidString),
                       tasks.dropFirst(1_000).map(\.id.uuidString).filter { $0 != restored })
    }

    func testAReadLostWithTheLineSaysSoAndTakesNothing() async {
        var reading = RemoteArchiveReading()
        let refusal = await reading.read(upTo: 2, while: { true }) { _ in
            RemoteResponse(re: "1", ok: false, error: RemoteHostModel.notConnected)
        }
        XCTAssertEqual(refusal, RemoteHostModel.notConnected)
        XCTAssertEqual(reading.pages, 0)
    }

    func testARowNamesItsProjectAndTheShortNameOfTheHarness() {
        let row = ArchivedTaskList.Row(title: "Notes", harness: .claudeCode, project: "Office", folder: nil)
        let short = HarnessCatalog.descriptor(for: .claudeCode)?.shortName
        XCTAssertEqual(row.place, "Office · \(short ?? "")")
    }
}
