import XCTest
@testable import NativeHarnessClient

final class CommandPaletteTests: XCTestCase {
    func testDownArrowStartsAtFirstAndWrapsAtEnd() {
        XCTAssertEqual(
            CommandPaletteSelection.movedIndex(currentIndex: nil, count: 3, offset: 1),
            0
        )
        XCTAssertEqual(
            CommandPaletteSelection.movedIndex(currentIndex: 2, count: 3, offset: 1),
            0
        )
    }

    func testUpArrowStartsAtLastAndWrapsAtBeginning() {
        XCTAssertEqual(
            CommandPaletteSelection.movedIndex(currentIndex: nil, count: 3, offset: -1),
            2
        )
        XCTAssertEqual(
            CommandPaletteSelection.movedIndex(currentIndex: 0, count: 3, offset: -1),
            2
        )
    }

    func testTasksComeFirstWhenSearchingAndAfterTheCommandsWithoutAQuery() {
        func item(_ title: String, _ subtitle: String, isTask: Bool = false) -> CommandPaletteItem {
            CommandPaletteItem(id: title, title: title, subtitle: subtitle, systemName: "", isTask: isTask, action: {})
        }
        let commands = [item("New task", "Choose a project"), item("Settings", "App preferences")]
        let tasks = (1...8).map { item("Fix login \($0)", "web", isTask: true) } + [item("Notes", "Settings app", isTask: true)]

        XCTAssertEqual(CommandPaletteSelection.shown(commands: commands, tasks: tasks, query: "").map(\.id),
                       ["New task", "Settings"] + (1...6).map { "Fix login \($0)" })
        XCTAssertEqual(CommandPaletteSelection.shown(commands: commands, tasks: tasks, query: " settings ").map(\.id),
                       ["Notes", "Settings"], "a task's project counts, and tasks lead")

        let settings = { (query: String) in
            (1...10).map { CommandPaletteItem(id: "setting \($0) \(query)", title: "Sound \($0)", subtitle: "Settings",
                                              systemName: "", isSetting: true, action: {}) }
        }
        XCTAssertEqual(CommandPaletteSelection.shown(commands: commands, tasks: tasks, settings: settings, query: "").map(\.id),
                       ["New task", "Settings"] + (1...6).map { "Fix login \($0)" })
        XCTAssertEqual(CommandPaletteSelection.shown(commands: commands, tasks: tasks, settings: settings, query: "set").map(\.id),
                       ["Notes", "Settings"] + (1...CommandPaletteSelection.settingLimit).map { "setting \($0) set" })
    }

    func testTaskSearchFindsEveryTaskTheSidebarSearchFoundNamesFirst() {
        let web = URL(filePath: "/tmp/palette/web-app", directoryHint: .isDirectory)
        let api = URL(filePath: "/tmp/palette/api", directoryHint: .isDirectory)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func task(_ title: String, in folder: URL, _ minutes: Double, harness: HarnessKind = .codex,
                  previous: [String] = []) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                          title: title, previousTitles: previous, updatedAt: base.addingTimeInterval(-minutes * 60))
        }
        let renamed = task("Polish", in: api, 1, previous: ["Login screen"])
        let titled = task("Fix login", in: api, 9)
        let byHarness = task("Notes", in: api, 3, harness: .claudeCode)
        let inProject = task("Deploy", in: web, 4)
        let byMessage = task("Release", in: api, 2)
        let chat = task("Ask about login", in: URL(filePath: "/tmp/palette/chat", directoryHint: .isDirectory), 5)
        let other = task("Unrelated", in: api, 6)
        let groups = [WorkspaceGroup(workspaceURL: api, sessions: [renamed, titled, byHarness, byMessage, other]),
                      WorkspaceGroup(workspaceURL: web, sessions: [inProject])]
        let names = [web: "Login site"]
        let said: (SessionRecord.ID, String) -> Bool = { id, _ in id == byMessage.id || id == titled.id }

        for query in ["login", "claude", "web-app"] {
            let sidebar = TaskNavigationProjection.filteredGroups(in: groups, query: query, projectNames: names,
                                                                  conversationMatches: said).flatMap(\.sessions)
                + TaskNavigationProjection.filteredSessions([chat], query: query, conversationMatches: said)
            let found = CommandPaletteTaskSearch.found(groups: groups, chats: [chat], query: query, projectNames: names,
                                                       conversationMatches: said)
            XCTAssertEqual(Set(found.map(\.session.id)), Set(sidebar.map(\.id)), query)
        }
        let login = CommandPaletteTaskSearch.found(groups: groups, chats: [chat], query: " login ", projectNames: names,
                                                   conversationMatches: said)
        XCTAssertEqual(login.map(\.session.id), [renamed.id, inProject.id, chat.id, titled.id, byMessage.id])
        XCTAssertEqual(login.map(\.byMessage), [false, false, false, false, true])
        let onHost = CommandPaletteTaskSearch.found(groups: groups, chats: [chat], query: "studio", hostName: "Mac Studio")
        XCTAssertEqual(onHost.map(\.session.id), [renamed.id, byMessage.id, byHarness.id, inProject.id, chat.id, other.id,
                                                  titled.id])
        XCTAssertTrue(CommandPaletteTaskSearch.found(groups: groups, chats: [chat], query: "studio").isEmpty)
    }

    func testSelectionReturnsNilForEmptyPalette() {
        XCTAssertNil(
            CommandPaletteSelection.movedIndex(currentIndex: nil, count: 0, offset: 1)
        )
    }
}
