import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsSidebarTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/yardlet", directoryHint: .isDirectory)

    private func session(_ title: String, minutesAgo: Double, unread: Bool = false,
                         status: SessionStatus = .ready, parent: UUID? = nil) -> SessionRecord {
        var session = SessionRecord(
            harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "C:/bin/codex.exe"), title: title,
            status: status, updatedAt: Date(timeIntervalSinceReferenceDate: 800_000_000 - minutesAgo * 60),
            hasUnreadUpdate: unread)
        session.parentTaskID = parent
        return session
    }

    private func drawing(_ sessions: [SessionRecord], chats: [SessionRecord] = []) -> SidebarTaskBody.Drawing {
        let groups = [WorkspaceGroup(workspaceURL: folder, sessions: sessions)]
        let layout = SidebarProjection.layout(
            visibleGroups: groups, allGroups: groups, chats: chats, splits: [], isFiltering: false,
            state: { TaskAttentionProjection.state(of: $0) })
        return SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], groups: groups)
    }

    func testPlacesLookedUpForManyRowsAreThoseOfOneRow() throws {
        let folders = ["C:/work/yardlet", "C:/work/yardlet/../other", "C:/work/other"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
        let groups = folders.map { folder in
            var task = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "C:/bin/codex.exe"),
                                     title: "yardlet · Check")
            task.titleOrigin = .automatic
            return WorkspaceGroup(workspaceURL: folder, sessions: [task])
        }
        let place = SidebarProjection.listedPlaces(in: groups)
        let keys = folders.map(\.standardizedFileURL) + [URL(filePath: "C:/gone", directoryHint: .isDirectory)]
        for session in groups.flatMap(\.sessions) {
            let row = SidebarRow(content: .session(session))
            for listed in keys.map({ row.listed(from: .project($0)) }) + [row.listed(from: .chats), row] {
                XCTAssertEqual(place(listed), SidebarProjection.listedPlace(of: listed, in: groups))
            }
        }
        let first = try XCTUnwrap(place(SidebarRow(content: .session(groups[0].sessions[0])).listed(from: .project(keys[0]))))
        XCTAssertEqual(first.title, "Check")
        XCTAssertEqual(first.subtitle, "yardlet")
    }

    func testTasksGroupedByStateNameTheirProject() throws {
        let unread = session("Read me", minutesAgo: 5, unread: true), idle = session("Old", minutesAgo: 90)
        let chat = session("Question", minutesAgo: 3)
        let drawn = drawing([unread, idle], chats: [chat])
        let groups = try XCTUnwrap(drawn.groups)
        XCTAssertEqual(groups.map(\.key), ["state:unread", "state:idle"])
        XCTAssertTrue(drawn.projects.isEmpty && drawn.chats.isEmpty)
        guard case let .task(id, state) = try XCTUnwrap(groups[0].rows.first) else { return XCTFail("no task") }
        XCTAssertEqual(id, unread.id)
        XCTAssertEqual(state.subtitle, "yardlet")
        let subtitles = groups[1].rows.compactMap { row -> String? in
            if case let .task(_, state) = row { state.subtitle } else { nil }
        }
        XCTAssertEqual(subtitles, [L10n.string("Chats"), "yardlet"])
    }

    func testOnlyTheRowThatChangedItsPlaceMoves() {
        func steps(_ old: [String], _ new: [String]) -> SidebarListSteps {
            let steps = SidebarListSteps(from: old, to: new, by: ==)
            var rows = old
            for place in steps.removals { rows.remove(at: place) }
            for place in steps.insertions { rows.insert(new[place], at: place) }
            XCTAssertEqual(rows, new)
            return steps
        }
        let rows = (0..<40).map(String.init)
        let up = steps(rows, ["30"] + rows.filter { $0 != "30" })
        XCTAssertEqual(up.removals, [30])
        XCTAssertEqual(up.insertions, [0])
        XCTAssertEqual(steps(rows, rows + ["new"]).insertions, [40])
        XCTAssertEqual(steps(rows, rows.filter { $0 != "7" }).removals, [7])
        let same = steps(rows, rows)
        XCTAssertTrue(same.removals.isEmpty && same.insertions.isEmpty)
        XCTAssertEqual(steps(rows, []).removals.count, 40)
        XCTAssertEqual(steps(["a", "b", "c", "d"], ["d", "x", "b", "a"]).insertions.count, 3)
    }

    func testPullRequestsAreLookedForOnlyWhenARowOrItsTaskChanged() {
        typealias Drawn = SidebarPullRequestLooks.Drawn
        var task = session("Task", minutesAgo: 5)
        let hidden = session("Folded", minutesAgo: 6), key = SidebarRowKey.task(task.id)
        let before = Drawn(rows: [[key]], sessions: [task, hidden])
        task.title = "Named anew"
        task.hasUnreadUpdate = true
        task.updatedAt = .now
        var folded = hidden
        folded.status = .running
        XCTAssertEqual(Drawn(rows: [[key]], sessions: [folded, task]), before)
        XCTAssertNotEqual(Drawn(rows: [[key], ["x"]], sessions: [task]), before)
        task.status = .running
        let working = Drawn(rows: [[key]], sessions: [task])
        XCTAssertNotEqual(working, before)
        task.status = .waitingForApproval
        XCTAssertEqual(Drawn(rows: [[key]], sessions: [task]), working)
        task.providerSessionID = "conversation"
        XCTAssertNotEqual(Drawn(rows: [[key]], sessions: [task]), working)
    }

    func testAFoundTaskKeepsItsProject() {
        let group = WorkspaceGroup(workspaceURL: folder, sessions: [session("Find me", minutesAgo: 5), session("Other", minutesAgo: 6)],
                                   project: Project(name: "Site", primaryRoot: folder))
        let found = TaskNavigationProjection.filteredGroups(in: [group], query: "find")
        XCTAssertEqual(found.first?.sessions.map(\.title), ["Find me"])
        XCTAssertEqual(found.first?.project, group.project)
    }

    func testADropOnAFoundTaskKnowsTheFamilyTheSearchHides() {
        let top = session("Top", minutesAgo: 1), middle = session("Middle", minutesAgo: 2, parent: top.id)
        let low = session("Find low", minutesAgo: 3, parent: middle.id), other = session("Find other", minutesAgo: 4)
        let all = [WorkspaceGroup(workspaceURL: folder, sessions: [top, middle, low, other])]
        let found = TaskNavigationProjection.filteredGroups(in: all, query: "find")
        let shown = SidebarProjection.layout(visibleGroups: found, allGroups: all, splits: [], isFiltering: true)
        XCTAssertEqual(shown.rows.map(\.id), [.session(low.id), .session(other.id)])
        let whole = SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false)
        XCTAssertNil(TaskNesting.parent(of: other.id, dropped: .under, on: low.id, in: whole), "it is as deep as tasks go")
        XCTAssertEqual(TaskNesting.parent(of: other.id, dropped: .below, on: low.id, in: whole), .some(middle.id))
        XCTAssertEqual(TaskNesting.parent(of: low.id, dropped: .under, on: other.id, in: whole), .some(other.id))
    }

    func testASubtaskHasNoSecondLine() throws {
        let top = session("Top", minutesAgo: 5), nested = session("Nested", minutesAgo: 6, parent: top.id)
        let rows = try XCTUnwrap(drawing([top, nested]).groups?.first?.rows)
        XCTAssertEqual(rows.count, 2)
        guard case let .task(id, state) = rows[1] else { return XCTFail("no task") }
        XCTAssertEqual(id, nested.id)
        XCTAssertNil(state.subtitle)
    }

    func testATaskWithNestedOnesSaysWhetherTheyAreFolded() {
        let top = session("Top", minutesAgo: 5), nested = session("Nested", minutesAgo: 6, parent: top.id)
        let groups = [WorkspaceGroup(workspaceURL: folder, sessions: [top, nested, session("Alone", minutesAgo: 7)])]
        let folds = SidebarDisclosureStore(defaults: nil)
        func folded() -> [String: Bool?] {
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: [], splits: [],
                                                  isFiltering: false, disclosure: folds.disclosure)
            let rows = SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], folds: folds, groups: groups)
                .projects.flatMap(\.rows)
            return rows.reduce(into: [:]) { found, row in
                if case let .task(_, state) = row { found[state.title] = .some(state.isFamilyFolded) }
            }
        }
        XCTAssertEqual(folded(), ["Top": false, "Nested": nil, "Alone": nil])
        folds.toggle(SidebarProjection.familyKey(for: top.id))
        XCTAssertEqual(folded(), ["Top": true, "Alone": nil])
        XCTAssertEqual(SidebarFamilyCaret.title(isFolded: true), L10n.string("Show nested sessions"))
        XCTAssertEqual(SidebarFamilyCaret.title(isFolded: false), L10n.string("Hide nested sessions"))
    }

    func testTheSidebarGivesWayInANarrowWindow() {
        XCTAssertEqual(DesktopSidebarWidth.fitting(400, windowWidth: 1200), 400)
        XCTAssertEqual(DesktopSidebarWidth.fitting(520, windowWidth: 760), 439)
        XCTAssertEqual(DesktopSidebarWidth.fitting(400, windowWidth: 507), 240, "it is never narrower than its least width")
        XCTAssertEqual(DesktopSidebarWidth.fitting(400, windowWidth: 0), 400, "the window has no size yet")
        XCTAssertEqual(DesktopSidebarWidth.fitting(900, windowWidth: 4000), 520)
    }

    func testTheHoverCardStaysInsideANarrowWindow() {
        func check(_ rowEnd: Double, in window: Double, left: Double, width: Double, line: UInt = #line) {
            let place = SidebarHoverCard.place(besideRowEndingAt: rowEnd, windowWidth: window)
            XCTAssertEqual(place.left, left, line: line)
            XCTAssertEqual(place.width, width, line: line)
        }
        check(232, in: 1_200, left: 236, width: 340)
        check(439, in: 760, left: 443, width: 309)
        check(240, in: 507, left: 244, width: 255)
        check(240, in: 380, left: 152, width: 220)
        check(240, in: 0, left: 244, width: 340)
    }

    func testAHostSaysUnderItsNameWhyItIsNotConnected() {
        func note(_ connection: DesktopHostConnectionState, autoConnect: Bool = true) -> String? {
            MultiHostSidebarProjection.Section(
                host: .remote("studio"), name: "Studio", os: .mac, connection: connection, autoConnect: autoConnect,
                isCollapsed: true, unreadCount: 0, attentionCount: 0, canStartTasks: true, hasHostSettings: true,
                layout: .init(), sessions: []).connectionNote
        }
        XCTAssertNil(note(.connected, autoConnect: false))
        XCTAssertEqual(note(.reconnecting), L10n.string("Reconnecting…"))
        XCTAssertEqual(note(.offline), L10n.string("Offline"))
        XCTAssertEqual(note(.offline, autoConnect: false), L10n.string("Offline · Auto-connect off"))
    }

    func testAComputersOrangeCountIsWhatWaitsForThePerson() {
        func section(_ attention: [RemoteAttention]) -> MultiHostSidebarProjection.Section {
            let tasks = attention.map {
                RemoteTask(id: UUID().uuidString, title: "Task", harness: "codex", harnessName: "Codex", projectId: nil,
                           attention: $0, unread: $0 == .unread, pinned: false, lastActivityAt: 1_800_000_000_000)
            }
            return MultiHostSidebarProjection.section(for: .init(
                id: "studio", name: "Studio", connection: .connected, capabilities: DesktopHostCapabilities(canStartTasks: true),
                sidebar: RemoteSidebarMirror(hostID: "studio", projects: [], tasks: tasks)), collapsed: [:])
        }
        let unread = section([.unread, .unread, .idle])
        XCTAssertEqual([unread.attentionCount, unread.unreadCount], [0, 2])
        let both = section([.waiting, .unread, .unread])
        XCTAssertEqual([both.attentionCount, both.unreadCount], [1, 2])
    }

    private func host(_ tasks: [(id: UUID, project: String?, at: Int64)], projects: [String] = [],
                      connection: DesktopHostConnectionState = .connected) -> MultiHostSidebarProjection.RemoteHost {
        MultiHostSidebarProjection.RemoteHost(
            id: "studio", name: "Studio", connection: connection, capabilities: DesktopHostCapabilities(canStartTasks: true),
            sidebar: RemoteSidebarMirror(
                hostID: "studio", projects: projects.map { RemoteProject(id: $0, name: $0, kind: .project) },
                tasks: tasks.map { task in
                    RemoteTask(id: task.id.uuidString, title: "Task", harness: "codex", harnessName: "Codex",
                               projectId: task.project, attention: .idle, unread: false, pinned: false,
                               lastActivityAt: 1_800_000_000_000 + task.at * 1_000)
                }))
    }

    private func rows(_ host: MultiHostSidebarProjection.RemoteHost) -> [WindowItem] {
        MultiHostSidebarProjection.section(for: host, collapsed: [:]).layout.rows.map(\.id)
    }

    func testAPinnedTaskOfAnotherComputerKeepsItsSubtasksBeneathIt() throws {
        let top = UUID(), nested = UUID(), folds = SidebarDisclosureStore(defaults: nil)
        func task(_ id: UUID, _ title: String, under parent: UUID? = nil) -> RemoteTask {
            var task = RemoteTask(id: id.uuidString, title: title, harness: "codex", harnessName: "Codex", projectId: nil,
                                  attention: .idle, unread: false, pinned: true, lastActivityAt: 1_800_000_000_000)
            task.parentTaskId = parent?.uuidString
            return task
        }
        func entries(_ connection: DesktopHostConnectionState = .connected) -> [SidebarTaskBody.Entry] {
            var remote = MultiHostSidebarProjection.RemoteHost(
                id: "studio", name: "Studio", connection: connection, capabilities: DesktopHostCapabilities(canStartTasks: true),
                sidebar: RemoteSidebarMirror(hostID: "studio", projects: [], tasks: [task(top, "Top"), task(nested, "Nested", under: top)]))
            remote.disclosure = folds.disclosure
            return SidebarTaskBody.pinnedEntries(of: MultiHostSidebarProjection.section(for: remote, collapsed: [:]), details: [:],
                                                 folds: folds, place: { remote.sidebar.place(of: $0) })
        }
        func states(_ entries: [SidebarTaskBody.Entry]) -> [SidebarTaskRow.State] {
            entries.compactMap { if case let .task(_, state) = $0 { state } else { nil } }
        }
        let open = states(entries())
        XCTAssertEqual(open.map(\.title), ["Top", "Nested"])
        XCTAssertEqual(open.map(\.isFamilyFolded), [false, nil])
        XCTAssertEqual(open.map { $0.place?.depth ?? 0 }, [0, 1])
        XCTAssertEqual(open.map(\.subtitle), ["Studio · " + L10n.string("Chats"), nil])
        XCTAssertEqual(states(entries(.offline)).map(\.isOffline), [true, true])
        let key = SidebarRowKey.remoteFamily("studio", top), found = try XCTUnwrap(SidebarRowKey.remoteFamily(key))
        XCTAssertEqual(found, RemoteTaskRef(hostID: "studio", taskID: top))
        XCTAssertNil(SidebarRowKey.item(key))
        XCTAssertNil(SidebarRowKey.remoteFamily(SidebarProjection.familyKey(for: top)))
        folds.toggle(SidebarProjection.familyKey(for: found.taskID))
        XCTAssertEqual(states(entries()).map(\.isFamilyFolded), [true])
        XCTAssertEqual(entries().count, 2, "A line says what the fold holds")
    }

    func testTheTasksOfAnotherComputerStayUnderThePointer() {
        let holds = SidebarHostHolds(), a = UUID(), b = UUID(), new = UUID()
        let before = host([(a, "app", 2), (b, "web", 1)], projects: ["app", "web"])
        holds.hold([before], all: false, showing: nil)
        XCTAssertEqual(rows(holds.listing(before)), [.session(a), .session(b)])
        holds.hold([before], all: true, showing: nil)
        let after = host([(b, "web", 5), (new, "web", 6), (a, "app", 2)], projects: ["web", "app"])
        holds.hold([after], all: true, showing: nil)
        XCTAssertEqual(rows(holds.listing(after)), [.session(a), .session(b)])
        holds.hold([after], all: true, showing: RemoteTaskRef(hostID: "studio", taskID: new))
        XCTAssertEqual(Set(rows(holds.listing(after))), [.session(a), .session(b), .session(new)], "The open task is always listed")
        holds.hold([after], all: false, showing: nil)
        XCTAssertEqual(rows(holds.listing(after)), [.session(new), .session(b), .session(a)])
    }

    func testAComputerThatConnectsUnderThePointerShowsItsTasks() {
        let holds = SidebarHostHolds(), a = UUID(), b = UUID(), new = UUID()
        let empty = host([], connection: .offline)
        holds.hold([empty], all: true, showing: nil)
        XCTAssertEqual(rows(holds.listing(empty)), [])
        let saved = host([(a, nil, 2), (b, nil, 1)], connection: .offline)
        holds.hold([saved], all: true, showing: nil)
        XCTAssertEqual(rows(holds.listing(saved)), [.session(a), .session(b)])
        let live = host([(b, nil, 5), (a, nil, 2), (new, nil, 9)])
        holds.hold([live], all: true, showing: nil)
        XCTAssertEqual(rows(holds.listing(live)), [.session(new), .session(a), .session(b)])
    }

    func testTheOpenTaskOfAnotherComputerIsShownPastTheFirstRows() {
        let ids = (0..<8).map { _ in UUID() }
        let tasks = ids.enumerated().map { index, id in
            RemoteTask(id: id.uuidString, title: "Task \(index)", harness: "codex", harnessName: "Codex", projectId: nil,
                       attention: .idle, unread: false, pinned: false, lastActivityAt: 1_800_000_000_000 - Int64(index) * 1_000)
        }
        var remote = MultiHostSidebarProjection.RemoteHost(
            id: "studio", name: "Studio", connection: .connected, capabilities: DesktopHostCapabilities(canStartTasks: true),
            sidebar: RemoteSidebarMirror(hostID: "studio", projects: [], tasks: tasks))
        remote.disclosure.rowLimit = SidebarDisclosure.codexRowLimit
        func shown() -> [WindowItem] {
            MultiHostSidebarProjection.section(for: remote, collapsed: [:]).layout.chats?.rows.map(\.id) ?? []
        }
        XCTAssertFalse(shown().contains(.session(ids[7])))
        remote.selection = .session(ids[7])
        XCTAssertTrue(shown().contains(.session(ids[7])))
    }

    func testTheCardOfAnotherComputersTaskNamesTheComputerInPlaceOfAFolder() throws {
        let task = RemoteTask(id: UUID().uuidString, title: "Fix login", harness: "codex", harnessName: "Codex", projectId: "app",
                              attention: .idle, unread: false, pinned: false, lastActivityAt: 1_800_000_000_000)
        let mirror = RemoteSidebarMirror(hostID: "studio", projects: [RemoteProject(id: "app", name: "App", kind: .project)],
                                         tasks: [task])
        func card(_ session: SessionRecord, computer: String?) -> SidebarHoverCardContent {
            SidebarHoverCardContent(session: session, projectName: "App", status: nil, isScheduledRun: false, cpuPercent: nil,
                                    pullRequest: nil, computer: computer)
        }
        let session = try XCTUnwrap(mirror.sessions.first)
        XCTAssertEqual(card(session, computer: "Studio").folder, "Studio")
        XCTAssertNil(card(session, computer: nil).folder)
        let own = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work/app", directoryHint: .isDirectory),
                                runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "Own")
        XCTAssertEqual(card(own, computer: "Studio").folder,
                       ProjectSidebarPresentation.abbreviatedPath(for: own.workspaceURL))
    }

    func testASearchKeepsTheProjectsOfOtherComputersWithTheirHits() {
        func task(_ id: String, _ title: String, project: String? = nil) -> RemoteTask {
            RemoteTask(id: id, title: title, harness: "codex", harnessName: "Codex", projectId: project, attention: .idle,
                       unread: false, pinned: false, lastActivityAt: 1_800_000_000_000)
        }
        let mirror = RemoteSidebarMirror(
            hostID: "studio", projects: [RemoteProject(id: "app", name: "App", kind: .project)],
            tasks: [task("a", "Fix login", project: "app"), task("b", "Release notes", project: "app"), task("c", "Login words")])
        let remote = MultiHostSidebarProjection.RemoteHost(
            id: "studio", name: "Studio", connection: .connected, capabilities: DesktopHostCapabilities(canStartTasks: true),
            sidebar: mirror)
        func rows(_ query: String?) -> [String] {
            MultiHostSidebarProjection.section(for: remote, collapsed: [:], matching: query).layout.rows.map(\.title).sorted()
        }
        XCTAssertEqual(rows(nil), ["Fix login", "Login words", "Release notes"])
        XCTAssertEqual(rows("login"), ["Fix login", "Login words"])
        XCTAssertEqual(rows("nothing"), [])
    }

    func testASearchedProjectKeepsItsNameAndAllItsTasks() throws {
        let sessions = [session("Fix login", minutesAgo: 1), session("Release notes", minutesAgo: 2)]
        let website = Project(name: "Website", primaryRoot: folder)
        let all = [WorkspaceGroup(workspaceURL: folder, sessions: sessions, project: website)]
        let layout = SidebarProjection.layout(visibleGroups: TaskNavigationProjection.filteredGroups(in: all, query: "login"),
                                              allGroups: all, splits: [], isFiltering: true)
        for drawn in [SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], groups: all),
                      SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], hostGroups: all)] {
            let project = try XCTUnwrap(drawn.projects.first)
            XCTAssertEqual(project.rows.count, 1)
            XCTAssertEqual(project.group.displayName, "Website")
            XCTAssertEqual(project.group.sessions.map(\.id), sessions.map(\.id))
        }
    }

    func testASearchShowsItsFirstRowsAndTheOpenTask() throws {
        let sessions = (0..<130).map { session("Login \($0)", minutesAgo: Double($0)) }
        let groups = [WorkspaceGroup(workspaceURL: folder, sessions: sessions)]
        let folds = SidebarDisclosureStore(defaults: nil)
        func section(open: Int? = nil, limited: Bool = true) throws -> SidebarSection {
            var disclosure = folds.disclosure
            if limited { disclosure.searchLimit = SidebarDisclosure.foundRowLimit }
            return try XCTUnwrap(SidebarProjection.layout(
                visibleGroups: groups, allGroups: groups, splits: [], isFiltering: true, disclosure: disclosure,
                selection: open.map { .session(sessions[$0].id) }).sections.first)
        }
        let first = try section()
        XCTAssertEqual(first.rows.map(\.title), sessions.prefix(50).map(\.title))
        XCTAssertEqual(first.hiddenRowCount, 80)
        XCTAssertEqual(first.allRows.count, 130)
        XCTAssertEqual(try section(open: 120).rows.last?.title, "Login 120")
        XCTAssertEqual(try section(open: 120).rows.count, 51)
        XCTAssertEqual(try section(limited: false).rows.count, 130)

        folds.showMore(SidebarDisclosure.searchKey(first.disclosureKey))
        XCTAssertEqual(try section().rows.count, 100)
        XCTAssertEqual(folds.disclosure.limit(for: first.disclosureKey), SidebarDisclosure.codexRowLimit)
        folds.forgetSearch()
        XCTAssertEqual(try section().rows.count, 50)
    }

    func testTheProjectsTitleGivesWayToChatsAndPinnedTasks() {
        var pinned = session("Pinned", minutesAgo: 1)
        pinned.isPinned = true
        func lists(_ sessions: [SessionRecord], chats: [SessionRecord] = [], filtering: Bool = false) -> Bool {
            let groups = sessions.isEmpty ? [] : [WorkspaceGroup(workspaceURL: folder, sessions: sessions)]
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: chats, splits: [],
                                                  isFiltering: filtering)
            return SidebarTaskBody.listsProjects(SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], groups: groups),
                                                 filtering: filtering)
        }
        XCTAssertTrue(lists([]), "an empty sidebar offers to add a project")
        XCTAssertFalse(lists([], filtering: true))
        XCTAssertFalse(lists([], chats: [session("Question", minutesAgo: 1)]))
        XCTAssertFalse(lists([], chats: [pinned]))
        XCTAssertTrue(lists([session("Task", minutesAgo: 1)], chats: [pinned]))
        XCTAssertTrue(lists([session("Task", minutesAgo: 1)], filtering: true))
    }

    func testTheActivityListNamesTheTaskAndItsPlace() throws {
        let unread = session("Read me", minutesAgo: 5, unread: true), seen = session("Seen", minutesAgo: 6)
        let kept = TaskAttentionProjection.places(of: [seen, unread], details: [:], shellBusy: [], kept: [:])
        XCTAssertEqual(Set(kept.keys), [unread.id])
        let active = TaskAttentionProjection.activityList(in: [seen, unread], details: [:], shellBusy: [], kept: kept)
        let drawing = SidebarActivityList.Drawing(
            active, in: [WorkspaceGroup(workspaceURL: folder, sessions: [seen, unread])],
            places: { $0.id == unread.id ? "yardlet" : "" }, details: [:], shellBusy: [])
        XCTAssertEqual(drawing.rows.map(\.id), [unread.id])
        XCTAssertEqual(drawing.rows.first?.state.title, "Read me")
        XCTAssertEqual(drawing.rows.first?.state.subtitle, "yardlet")
        XCTAssertEqual(drawing.rows.first?.state.isUnread, true)
    }

    func testAProjectHeaderCountsAllItsTasksAndNamesItsFolders() throws {
        let running = session("Build", minutesAgo: 1, status: .running), old = session("Old", minutesAgo: 90)
        let all = [WorkspaceGroup(workspaceURL: folder, sessions: [running, old])]
        let layout = SidebarProjection.layout(
            visibleGroups: [WorkspaceGroup(workspaceURL: folder, sessions: [running])], allGroups: all, chats: [],
            splits: [], isFiltering: true)
        let project = try XCTUnwrap(SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], groups: all).projects.first)
        let summary = L10n.format("%lld tasks · %lld active", 2, 1)
        XCTAssertEqual(project.summary, summary)
        XCTAssertEqual(project.folders, [folder])
        XCTAssertNil(SidebarTaskBody.drawing(layout, details: [:], shellBusy: []).projects.first?.summary)

        let mac = URL(filePath: "/Users/you/app", directoryHint: .isDirectory)
        var state = SidebarProjectSection.State(name: "yardlet", summary: summary, folders: [folder, mac])
        XCTAssertEqual(state.help(SidebarRowFacts()).split(separator: "\n").map(String.init),
                       ["yardlet", summary, "C:\\work\\yardlet", "/Users/you/app", L10n.string("Collapse folder")])
        state.isCollapsed = true
        state.status = .running
        XCTAssertEqual(state.spoken(SidebarRowFacts()), [
            L10n.string("Collapsed"), summary, SidebarTaskStatus.running.accessibilityName,
        ].joined(separator: ", "))
    }

    func testARowIsReadOutWithItsHarnessAndWhatItsMarksSay() {
        var state = SidebarTaskRow.State(title: "Badges", subtitle: "yardlet", mark: .harness(.codex), isUnread: true,
                                         status: .running, place: SidebarFamilyPlace(depth: 1))
        XCTAssertEqual(state.spokenName, "Badges, " + HarnessKind.codex.displayName)
        XCTAssertEqual(state.spokenStatus(SidebarRowFacts(isScheduledRun: true)), [
            SidebarTaskStatus.running.accessibilityName, SidebarTaskStatus.unread.accessibilityName, "yardlet",
            L10n.string("Nested session"), L10n.string("Scheduled task"),
        ].joined(separator: ", "))
        state = SidebarTaskRow.State(title: "Badges", mark: .harness(.codex), isUnread: true, status: .unread)
        XCTAssertEqual(state.spokenStatus(SidebarRowFacts()), SidebarTaskStatus.unread.accessibilityName)
        state.idleStatus = SessionStatus.completed.displayName
        XCTAssertEqual(state.spokenStatus(SidebarRowFacts()), SidebarTaskStatus.unread.accessibilityName)
        state.status = nil
        state.isUnread = false
        XCTAssertEqual(state.spokenStatus(SidebarRowFacts()), SessionStatus.completed.displayName)
        state = SidebarTaskRow.State(title: "Two", mark: .split(isVertical: false), isUnread: false,
                                     members: [.init(id: UUID(), title: "One", help: ""), .init(id: UUID(), title: "Two", help: "")])
        XCTAssertEqual(state.spokenName, L10n.format("Split view: %@", "One, Two"))
        XCTAssertEqual(state.spokenStatus(SidebarRowFacts()), "")
    }

    func testEnterOnTheShownTaskIsNotAChoiceAndASummaryStillFolds() {
        XCTAssertTrue(SidebarList.isShown("task:a", chosen: "task:a"))
        XCTAssertFalse(SidebarList.isShown("task:b", chosen: "task:a"))
        XCTAssertFalse(SidebarList.isShown("task:a", chosen: nil))
        XCTAssertFalse(SidebarList.isShown("family:a", chosen: "family:a"))
    }

    func testTheArrowKeysGoThroughEverySectionAndSkipTheSummaries() {
        let lists = [["task:a"], [], ["task:b", "family:b", "task:c"], ["family:d", "split:e"]]
        func step(_ list: Int, _ row: Int, _ offset: Int) -> [Int]? {
            SidebarRowSteps.target(from: .init(list: list, row: row), by: offset, in: lists).map { [$0.list, $0.row] }
        }
        XCTAssertEqual(step(0, 0, 1), [2, 0])
        XCTAssertEqual(step(2, 0, 1), [2, 2])
        XCTAssertEqual(step(2, 2, 1), [3, 1])
        XCTAssertEqual(step(3, 1, 1), [0, 0])
        XCTAssertEqual(step(0, 0, -1), [3, 1])
        XCTAssertEqual(step(2, 0, -1), [0, 0])
        XCTAssertEqual(step(2, 1, 1), [2, 2])
        XCTAssertEqual(step(2, 1, -1), [2, 0])
        XCTAssertNil(SidebarRowSteps.target(from: .init(list: 0, row: 0), by: 1, in: [["family:a"]]))
    }

    func testAStepRoundTheEndIsKnownSoThatRowsNotMadeYetAreReached() {
        func wraps(_ from: Int, _ offset: Int, rows: Int) -> Bool {
            let lists = [(0..<rows).map { "task:\($0)" }], start = SidebarRowSteps.Place(list: 0, row: from)
            guard let target = SidebarRowSteps.target(from: start, by: offset, in: lists) else { return false }
            return SidebarRowSteps.wraps(from: start, to: target, by: offset)
        }
        XCTAssertTrue(wraps(59, 1, rows: 60))
        XCTAssertTrue(wraps(0, -1, rows: 60))
        XCTAssertFalse(wraps(59, 1, rows: 75))
        XCTAssertFalse(wraps(1, -1, rows: 60))
        var steps = ListRowSteps()
        steps.keep(Set(0..<60), chosen: 200, in: Array(0..<500))
        XCTAssertFalse(steps.hidesSome(of: 201), "an entry chosen elsewhere is reached")
        steps.reachEnd(of: 500)
        XCTAssertEqual(steps.pass(Array(0..<500), made: Set(0..<60), atOnce: 15).last, 499)
    }

    func testHomeAndEndLeadToTheOutermostTasksPastTheSummaries() {
        let keys = ["family:a", "a", "b", "family:b"]
        XCTAssertEqual(SidebarRowSteps.edge(of: keys, isLast: false), 1)
        XCTAssertEqual(SidebarRowSteps.edge(of: keys, isLast: true), 2)
        XCTAssertNil(SidebarRowSteps.edge(of: ["family:a"], isLast: true))
        XCTAssertNil(SidebarRowSteps.edge(of: [], isLast: false))
    }

    func testHomeAndEndCrossTheGroupsAndThePageKeysGoGroupByGroup() {
        typealias Place = SidebarRowSteps.Place
        let lists = [["family:p", "p"], [], ["a", "b", "c"], ["family:z"], ["x", "y"]]
        func far(_ list: Int, _ row: Int, isLast: Bool, isPage: Bool) -> Place? {
            SidebarRowSteps.far(from: Place(list: list, row: row), isLast: isLast, isPage: isPage, in: lists)
        }
        XCTAssertEqual(far(2, 1, isLast: true, isPage: false), Place(list: 4, row: 1))
        XCTAssertEqual(far(2, 1, isLast: false, isPage: false), Place(list: 0, row: 1))
        XCTAssertEqual(far(2, 1, isLast: true, isPage: true), Place(list: 2, row: 2))
        XCTAssertEqual(far(2, 2, isLast: true, isPage: true), Place(list: 4, row: 1))
        XCTAssertEqual(far(2, 1, isLast: false, isPage: true), Place(list: 2, row: 0))
        XCTAssertEqual(far(2, 0, isLast: false, isPage: true), Place(list: 0, row: 1))
        XCTAssertNil(far(4, 1, isLast: true, isPage: true))
        XCTAssertNil(far(0, 1, isLast: false, isPage: true))
        XCTAssertNil(SidebarRowSteps.far(from: Place(list: 0, row: 0), isLast: true, isPage: false, in: [["family:a"], []]))
    }

    func testTheListMovesOnlyAsFarAsTheShownTaskNeeds() {
        func offset(_ top: Double, from offset: Double) -> Double? {
            SidebarReveal.offset(showing: top, height: 30, in: 300, from: offset)
        }
        XCTAssertNil(offset(100, from: 0))
        XCTAssertNil(offset(270, from: 0))
        XCTAssertEqual(offset(500, from: 0), 234)
        XCTAssertEqual(offset(100, from: 400), 96)
        XCTAssertEqual(offset(2, from: 400), 0)
    }

    func testTheGroupingIsKept() throws {
        let suite = "yardlet-sidebar-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SidebarGroupingStore(defaults: defaults)
        XCTAssertEqual(store.grouping, .project)
        store.grouping = .state
        XCTAssertEqual(SidebarGroupingStore(defaults: defaults).grouping, .state)
    }
}
