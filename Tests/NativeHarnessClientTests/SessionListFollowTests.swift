import XCTest
@testable import NativeHarnessClient

@MainActor
final class SessionListFollowTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "session-list-follow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testOpenConversationsNotInYardletComeInAndArchivedOnesDoNot() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let open = entry("c-open", in: folder, at: 100)
        let archived = entry("c-archived", in: folder, at: 200, archived: true)
        let plan = SessionListFollow.plan([open, archived, open], state: state(tasks: []))
        XCTAssertEqual(plan.imports.map(\.providerSessionID), ["c-open"])
        XCTAssertTrue(plan.archives.isEmpty && plan.activity.isEmpty && plan.titles.isEmpty)
    }

    func testConversationsInTemporaryFoldersAreLeftAlone() {
        for path in [NSTemporaryDirectory() + "Yardlet.Acceptance/workspace", "/private/var/folders/_s/x/T/run",
                     "/var/folders/_s/x/T/run", "/tmp/Yardlet.CommonUI.abc", "/private/tmp/Yardlet.CommonUI.abc"] {
            XCTAssertTrue(SessionListFollow.isTemporaryFolder(URL(filePath: path)), path)
        }
        for path in ["/Users/someone/Desktop/workspace/app", "/Users/someone/tmp/app", "/private/var/db",
                     "/Users/someone/Library/Application Support/Claude/scratch-workspaces/a/b"] {
            XCTAssertFalse(SessionListFollow.isTemporaryFolder(URL(filePath: path)), path)
        }
        let plan = SessionListFollow.plan([entry("c-temp", in: URL(filePath: "/private/var/folders/_s/x/T/run"), at: 1),
                                           entry("c-tmp", in: URL(filePath: "/tmp/qa"), at: 1)],
                                          state: state(tasks: []))
        XCTAssertTrue(plan.imports.isEmpty)
    }

    func testAConversationOnceInYardletIsNotBroughtInAgainInAnyState() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let entries = ["c-other-account", "c-archived", "c-deleted", "c-attached"].map { entry($0, in: folder, at: 10) }
        let indexed = Set(entries.map {
            SessionListFollow.IndexedSession(harness: .claudeCode, providerSessionID: $0.conversation.providerSessionID.uppercased())
        })
        let plan = SessionListFollow.plan(entries, state: state(tasks: [], indexed: indexed))
        XCTAssertTrue(plan.isEmpty, "IDs compare in lower case")
        let codex = entry("c-archived", harness: .codex, in: folder, at: 10)
        XCTAssertEqual(SessionListFollow.plan([codex], state: state(tasks: [], indexed: indexed)).imports.count, 1)
    }

    func testLastActivityOnlyMovesForward() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let behind = task("c-behind", in: folder, updatedAt: 100)
        let ahead = task("c-ahead", in: folder, updatedAt: 500)
        let same = task("c-same", in: folder, updatedAt: 300)
        let plan = SessionListFollow.plan(
            [entry("c-behind", in: folder, at: 200), entry("c-ahead", in: folder, at: 400),
             entry("c-same", in: folder, at: 300)],
            state: state(tasks: [behind, ahead, same]))
        XCTAssertEqual(plan.activity, [behind.id: Date(timeIntervalSince1970: 200)])
        XCTAssertTrue(plan.imports.isEmpty, "A conversation with a task is followed, not imported")
    }

    func testOnlyAProviderTitleFollowsTheSource() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let provider = task("c-provider", in: folder, title: "Old", origin: .provider)
        let manual = task("c-manual", in: folder, title: "Mine", origin: .manual)
        let automatic = task("c-automatic", in: folder, title: "Fallback", origin: .automatic)
        let unchanged = task("c-unchanged", in: folder, title: "Same", origin: .provider)
        let untitled = task("c-untitled", in: folder, title: "Kept", origin: .provider)
        let plan = SessionListFollow.plan(
            [entry("c-provider", in: folder, at: 0, title: "  New   title "), entry("c-manual", in: folder, at: 0, title: "New"),
             entry("c-automatic", in: folder, at: 0, title: "New"), entry("c-unchanged", in: folder, at: 0, title: "Same"),
             entry("c-untitled", in: folder, at: 0, title: nil)],
            state: state(tasks: [provider, manual, automatic, unchanged, untitled]))
        XCTAssertEqual(plan.titles, [provider.id: "New title"])
    }

    func testArchiveSkipsWorkInputNewerActivityPinsAndTasksKeptListed() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let idle = task("c-idle", in: folder, updatedAt: 100)
        let equal = task("c-equal", in: folder, updatedAt: 200)
        let busy = task("c-busy", in: folder, updatedAt: 100)
        let newer = task("c-newer", in: folder, updatedAt: 300)
        var pinned = task("c-pinned", in: folder, updatedAt: 100)
        pinned.isPinned = true
        let kept = task("c-kept", in: folder, updatedAt: 100)
        let tasks = [idle, equal, busy, newer, pinned, kept]
        let plan = SessionListFollow.plan(
            tasks.map { entry($0.providerSessionID!, in: folder, at: 200, archived: true, title: "Changed") },
            state: state(tasks: tasks, busy: [busy.id], keptListed: [kept.id]))
        XCTAssertEqual(plan.archives, [idle.id: Date(timeIntervalSince1970: 200), equal.id: Date(timeIntervalSince1970: 200)])
        XCTAssertTrue(plan.activity.isEmpty, "An archived source moves nothing")
        XCTAssertTrue(plan.titles.isEmpty)
    }

    func testATaskArchivedInYardletIsNeverUnarchivedByAnOpenSource() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let kept = task("c-kept", in: folder, updatedAt: 100)
        let plan = SessionListFollow.plan(
            [entry("c-archived-here", in: folder, at: 900), entry("c-kept", in: folder, at: 50)],
            state: state(tasks: [kept], indexed: [.init(harness: .claudeCode, providerSessionID: "c-archived-here")],
                         keptListed: [kept.id]))
        XCTAssertTrue(plan.imports.isEmpty)
        XCTAssertTrue(plan.archives.isEmpty)
        XCTAssertEqual(plan.keptListedReleased, [kept.id])
    }

    func testAThreadOfANewTaskThatHasNoIDYetWaitsForTheNextPass() {
        let folder = URL(filePath: "/Users/someone/work/app")
        let now = Date(timeIntervalSince1970: 10_000)
        let starting = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/bin/codex"),
                                     title: "New task", createdAt: now.addingTimeInterval(-30), updatedAt: now)
        let thread = entry("t-new", harness: .codex, in: folder, at: 10_000)
        XCTAssertTrue(SessionListFollow.plan([thread], state: state(tasks: [starting], now: now)).imports.isEmpty)
        XCTAssertEqual(SessionListFollow.plan([entry("t-new", harness: .codex, in: URL(filePath: "/elsewhere"), at: 10_000)],
                                              state: state(tasks: [starting], now: now)).imports.count, 1)
        XCTAssertEqual(SessionListFollow.plan([entry("t-new", in: folder, at: 10_000)],
                                              state: state(tasks: [starting], now: now)).imports.count, 1)
        XCTAssertEqual(SessionListFollow.plan([entry("t-old", harness: .codex, in: folder, at: 9_000)],
                                              state: state(tasks: [starting], now: now)).imports.count, 1)
        XCTAssertEqual(SessionListFollow.plan([thread], state: state(tasks: [starting], now: now.addingTimeInterval(700)))
            .imports.count, 1)
    }

    func testAPassRunsAtMostEveryTenMinutesAndOneAtATime() {
        var schedule = SessionListFollow.Schedule()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(schedule.begin(at: start))
        XCTAssertFalse(schedule.begin(at: start.addingTimeInterval(700)), "One at a time")
        schedule.end()
        XCTAssertFalse(schedule.begin(at: start.addingTimeInterval(60)))
        XCTAssertFalse(schedule.begin(at: start.addingTimeInterval(599)))
        XCTAssertTrue(schedule.begin(at: start.addingTimeInterval(600)))
        schedule.end()
        XCTAssertFalse(schedule.begin(at: start.addingTimeInterval(900)))
        XCTAssertTrue(schedule.begin(at: start.addingTimeInterval(-3_600)), "The clock was set back")
    }

    func testTheClaudeAppsListIsReadOpenAndArchivedEachOnce() throws {
        let desktop = root.appending(path: "claude-code-sessions")
        let config = root.appending(path: "config")
        let project = root.appending(path: "project")
        try writeSession(desktop, sessionFile(id: Self.ids[0], cwd: project, title: "Open", activity: 3_000))
        try writeSession(desktop, sessionFile(id: Self.ids[1], cwd: project, title: "Archived", archived: true,
                                              activity: 2_000))
        try writeSession(desktop, sessionFile(id: Self.ids[2], cwd: project, title: "Both", archived: true,
                                              activity: 5_000))
        try writeSession(desktop, sessionFile(id: Self.ids[2], cwd: project, title: "Both", activity: 1_000),
                         account: "account-2")
        try writeSession(desktop, sessionFile(id: Self.ids[3], cwd: project, title: nil, activity: 4_000))
        try writeSession(desktop, sessionFile(id: Self.ids[4], cwd: project, title: "No transcript", activity: 6_000))
        for id in Self.ids[0...3] { try transcript(config, project, id) }

        let followed = ClaudeDesktopSessionCatalog.followedConversations(root: desktop, configDirectory: config)
        let byID = Dictionary(uniqueKeysWithValues: followed.map { ($0.conversation.providerSessionID, $0) })
        XCTAssertEqual(Set(byID.keys), Set(Self.ids[0...3]))
        XCTAssertEqual(followed.count, 4)
        XCTAssertEqual(byID[Self.ids[0]]?.isArchived, false)
        XCTAssertEqual(byID[Self.ids[1]]?.isArchived, true)
        XCTAssertEqual(byID[Self.ids[2]]?.isArchived, false)
        XCTAssertEqual(byID[Self.ids[2]]?.lastActivity, Date(timeIntervalSince1970: 1), "From the open file")
        XCTAssertEqual(byID[Self.ids[0]]?.sourceTitle, "Open")
        XCTAssertNil(byID[Self.ids[3]]?.sourceTitle, "No title of the app's to follow")
        XCTAssertEqual(byID[Self.ids[3]]?.conversation.title, "Hello", "The import names it from the transcript")
        XCTAssertEqual(Set(ClaudeDesktopSessionCatalog.conversations(root: desktop, configDirectory: config)
            .map(\.providerSessionID)), [Self.ids[0], Self.ids[2], Self.ids[3]])
    }

    func testAConversationASessionLeftFollowsItAsArchived() throws {
        let desktop = root.appending(path: "claude-code-sessions")
        let config = root.appending(path: "config")
        let project = root.appending(path: "project")
        try writeSession(desktop, sessionFile(id: Self.ids[0], cwd: project, title: "Planner", activity: 9_000, earlier: [
            (Self.ids[1], 4_000), (Self.ids[2], nil), (Self.ids[3], 5_000)]))
        try writeSession(desktop, sessionFile(id: Self.ids[3], cwd: project, title: "Other", activity: 8_000))
        try writeSession(desktop, sessionFile(id: Self.ids[4], cwd: project, title: "Gone", earlier: [(Self.ids[5], 1_000)]))
        for id in Self.ids[0...3] + [Self.ids[5]] { try transcript(config, project, id) }

        let followed = ClaudeDesktopSessionCatalog.followedConversations(root: desktop, configDirectory: config)
        let byID = Dictionary(uniqueKeysWithValues: followed.map { ($0.conversation.providerSessionID, $0) })
        XCTAssertEqual(Set(byID.keys), Set(Self.ids[0...3]),
                       "A session whose current conversation cannot be read keeps the one it left")
        XCTAssertEqual(byID.filter { $0.value.isArchived }.keys.sorted(), [Self.ids[1], Self.ids[2]],
                       "One another session is on now is that session's")
        XCTAssertEqual(byID[Self.ids[1]]?.lastActivity, Date(timeIntervalSince1970: 4), "When the session left it")
        XCTAssertEqual(byID[Self.ids[2]]?.lastActivity, Date(timeIntervalSince1970: 9), "Else the session's own")

        func task(_ id: String, _ updated: TimeInterval, pinned: Bool = false) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: project, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                          title: "Planner", updatedAt: Date(timeIntervalSince1970: updated), providerSessionID: id,
                          isPinned: pinned)
        }
        func archives(_ tasks: [SessionRecord]) -> Set<UUID> {
            Set(SessionListFollow.plan(followed, state: SessionListFollow.State(
                tasks: tasks, indexed: [], task: { conversation in
                    tasks.first { $0.providerSessionID == conversation.providerSessionID }
                }, isBusy: { _ in false })).archives.keys)
        }
        let now = task(Self.ids[0], 9), left = task(Self.ids[1], 3)
        XCTAssertEqual(archives([now, left]), [left.id])
        XCTAssertEqual(archives([now, task(Self.ids[1], 6)]), [], "One continued in Yardlet since stays")
        XCTAssertEqual(archives([now, task(Self.ids[1], 3, pinned: true)]), [], "So does one the person pinned")
    }

    func testTheIndexKnowsListedArchivedAndDeletedSessions() async throws {
        let repository = try SQLiteSessionRepository(databaseURL: root.appending(path: "index.sqlite3"))
        func record(_ id: String?, _ harness: HarnessKind = .claudeCode) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                          title: "Task", providerSessionID: id)
        }
        let listed = record("AAAA-listed"), archived = record("aaaa-archived"), deleted = record("aaaa-deleted")
        let codex = record("t-1", .codex), none = record(nil)
        for session in [listed, archived, deleted, codex, none] { try await repository.upsert(session) }
        try await repository.archive(id: archived.id, providerArchived: false)
        try await repository.discard(id: deleted.id)
        let indexed = try await repository.indexedProviderSessions()
        XCTAssertEqual(indexed, [
            .init(harness: .claudeCode, providerSessionID: "aaaa-listed"),
            .init(harness: .claudeCode, providerSessionID: "aaaa-archived"),
            .init(harness: .claudeCode, providerSessionID: "aaaa-deleted"),
            .init(harness: .codex, providerSessionID: "t-1")])
        let loaded = try await repository.loadSessions()
        XCTAssertEqual(Set(loaded.map(\.id)), [listed.id, codex.id, none.id], "Reading it changes no row's state")
    }

    func testLiveDryRunOverTheClaudeAppsSessions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["NHC_SESSION_LIST_FOLLOW_LIVE"] == "1", let index = environment["NHC_SESSION_LIST_FOLLOW_INDEX"],
              let home = environment["NHC_SESSION_LIST_FOLLOW_CLAUDE_HOME"] else {
            throw XCTSkip("Set NHC_SESSION_LIST_FOLLOW_LIVE=1, NHC_SESSION_LIST_FOLLOW_INDEX and NHC_SESSION_LIST_FOLLOW_CLAUDE_HOME")
        }
        let repository = try SQLiteSessionRepository(databaseURL: URL(filePath: index))
        let tasks = try await repository.loadSessions()
        let indexed = try await repository.indexedProviderSessions()
        let entries = ClaudeDesktopSessionCatalog.followedConversations(
            root: ClaudeDesktopSessionCatalog.defaultRoot(), configDirectory: URL(filePath: home, directoryHint: .isDirectory))
        let plan = SessionListFollow.plan(entries, state: SessionListFollow.State(
            tasks: tasks, indexed: indexed,
            task: { conversation in
                tasks.first { $0.harness == conversation.harness && $0.environmentScope == .native
                    && $0.providerSessionID?.lowercased() == conversation.providerSessionID.lowercased() }
            },
            isBusy: { _ in false }))
        let places = plan.imports.map { conversation -> String in
            switch ConversationImportPlacement.of(conversation) {
            case .chat: "chat"
            case .project: "project"
            }
        }
        let archivedListed = entries.filter { entry in
            entry.isArchived && tasks.contains { $0.providerSessionID?.lowercased() == entry.conversation.providerSessionID }
        }.count
        print("follow dry run: entries", entries.count, "open", entries.filter { !$0.isArchived }.count,
              "imports", plan.imports.count, Dictionary(grouping: places, by: { $0 }).mapValues(\.count),
              "activity", plan.activity.count, "titles", plan.titles.count,
              "folders", plan.folders.count,
              "archived in the app and listed", archivedListed, "archives", plan.archives.count,
              "kept by newer Yardlet activity", archivedListed - plan.archives.count)
    }

    func testAPassImportsThroughTheImportPathAndWritesNothingToTheSources() async throws {
        let fixture = try makeFixture()
        let chat = Self.chatFolder()
        let scratch = root.appending(path: "scratch/run")
        let lone = root.appending(path: "lone")
        let hiddenRepo = root.appending(path: "hidden-follow")
        try FileManager.default.createDirectory(at: hiddenRepo, withIntermediateDirectories: true)
        let hiddenProject = fixture.model.projects.ensureProject(forRoot: hiddenRepo, name: "Hidden follow")
        fixture.model.projects.hide(hiddenProject.id)
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[0], cwd: fixture.project, title: "Plain project",
                                                      activity: 1_791_000_000_000))
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[1], cwd: fixture.project, title: "Archived there",
                                                      archived: true, activity: 1_791_000_100_000))
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[2], cwd: scratch, title: "A test run",
                                                      activity: 1_791_000_200_000))
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[3], cwd: chat, title: "Claude chat",
                                                      activity: 1_791_000_300_000))
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[4], cwd: fixture.project, title: "No transcript",
                                                      activity: 1_791_000_400_000))
        var transcripts: [URL] = []
        for (id, folder) in [(Self.ids[0], fixture.project), (Self.ids[1], fixture.project), (Self.ids[2], scratch),
                             (Self.ids[3], chat)] {
            transcripts.append(try transcript(fixture.config, folder, id))
        }
        await fixture.codex.enqueue(method: "thread/list", result: .object([
            "data": .array([
                thread("t-new", "Codex in a folder", in: lone, updatedAt: 1_791_000_900, recencyAt: 1_791_000_500),
                thread("t-hidden", "Codex in hidden folder", in: hiddenRepo, updatedAt: 1_791_000_800,
                       recencyAt: 1_791_000_450),
                thread("t-exec", "An automation run", in: lone, source: .string("exec")),
                thread("t-temp", "A test thread", in: scratch)]),
            "nextCursor": .null]))
        await fixture.codex.enqueue(method: "thread/list", result: .object([
            "data": .array([thread("t-gone", "Archived in Codex", in: lone)]), "nextCursor": .null]))
        let filesBefore = try desktopFiles(fixture.desktop)
        let transcriptsBefore = try transcripts.map { try Data(contentsOf: $0) }

        await fixture.model.followSessionLists()

        let sessions = fixture.model.store.sessions
        XCTAssertEqual(Set(sessions.compactMap(\.providerSessionID)), [Self.ids[0], Self.ids[3], "t-new", "t-hidden"])
        func task(_ id: String) throws -> SessionRecord { try XCTUnwrap(sessions.first { $0.providerSessionID == id }) }
        let plain = try task(Self.ids[0])
        XCTAssertEqual(plain.connection, fixture.claudeAccount, "The account the import sheet starts on")
        XCTAssertEqual(plain.environmentScope, .native)
        XCTAssertEqual(plain.titleOrigin, .provider)
        XCTAssertEqual(plain.title, "Plain project")
        XCTAssertEqual(plain.updatedAt, Date(timeIntervalSince1970: 1_791_000_000))
        let plainProject = try XCTUnwrap(fixture.model.projects.project(containingRoot: fixture.project),
                                         "Following a real folder registers it as a project")
        XCTAssertEqual(plain.projectID, plainProject.id)
        XCTAssertNil(try task(Self.ids[3]).projectID, "A Claude app scratch workspace is a chat: no project")
        XCTAssertNil(fixture.model.projects.project(containingRoot: chat))
        let codex = try task("t-new")
        let loneProject = try XCTUnwrap(fixture.model.projects.project(containingRoot: lone),
                                        "Following a real Codex folder registers it as a project")
        XCTAssertEqual(codex.projectID, loneProject.id)
        XCTAssertNil(codex.connection, "Codex's default login")
        XCTAssertEqual(codex.updatedAt, Date(timeIntervalSince1970: 1_791_000_500), "When a person last worked in it")
        let hiddenTask = try task("t-hidden")
        XCTAssertNil(hiddenTask.projectID)
        XCTAssertTrue(hiddenTask.isMovedToChats)
        XCTAssertEqual(fixture.model.projects.project(id: hiddenProject.id)?.isHidden, true,
                       "Following a hidden project's folder keeps it hidden")
        XCTAssertNil(fixture.model.store.selectedSessionID, "Nothing opens")
        XCTAssertTrue(sessions.allSatisfy { !fixture.model.isAttached($0.id) })

        let claudeCalls = await fixture.claude.calls
        XCTAssertEqual(claudeCalls, [], "No Claude process")
        let methods = await fixture.codex.requestMethods
        XCTAssertEqual(methods, ["initialize", "thread/list", "thread/list"])
        let lists = await fixture.codex.requests.filter { $0.method == "thread/list" }
        XCTAssertEqual(lists.map { $0.params["archived"] }, [.bool(false), .bool(true)])
        XCTAssertEqual(lists[1].params["sourceKinds"], .array([.string("cli"), .string("vscode"), .string("appServer")]))
        XCTAssertEqual(lists.map { $0.params["useStateDbOnly"] }, [.bool(true), .bool(true)],
                       "Read from Codex's state database, as the Codex app lists threads, not from every rollout")
        XCTAssertEqual(try desktopFiles(fixture.desktop), filesBefore, "The Claude app's files are only read")
        XCTAssertEqual(try transcripts.map { try Data(contentsOf: $0) }, transcriptsBefore)

        await fixture.codex.enqueue(method: "thread/list", result: .object([
            "data": .array([thread("t-new", "Codex in a folder", in: lone, updatedAt: 1_791_000_900,
                                   recencyAt: 1_791_000_500)]), "nextCursor": .null]))
        await fixture.model.followSessionLists()
        XCTAssertEqual(fixture.model.store.sessions.count, 4)
    }

    func testAPassFollowsActivityTitlesAndArchivesWithoutLosingADraft() async throws {
        let fixture = try makeFixture()
        let model = fixture.model
        func make(_ id: String, _ harness: HarnessKind = .claudeCode, title: String = "Imported",
                  origin: SessionTitleOrigin = .provider, at seconds: TimeInterval) async throws -> SessionRecord {
            try await model.store.createSession(
                harness: harness, workspaceURL: fixture.project, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                title: title, titleOrigin: origin, providerSessionID: id, selectsSession: false,
                connection: harness == .claudeCode ? fixture.claudeAccount : nil,
                lastActivityAt: Date(timeIntervalSince1970: seconds))
        }
        let moved = try await make(Self.ids[0], at: 1_000)
        let named = try await make(Self.ids[1], title: "My own name", origin: .manual, at: 3_000)
        let idle = try await make(Self.ids[2], at: 1_000)
        let drafted = try await make(Self.ids[3], at: 1_000)
        let continued = try await make(Self.ids[4], at: 5_000)
        let pinned = try await make(Self.ids[5], at: 1_000)
        let running = try await make(Self.ids[6], at: 1_000)
        let codexIdle = try await make("t-idle", .codex, at: 1_000)
        let codexRunning = try await make("t-running", .codex, at: 1_000)
        try await model.store.togglePinned(id: pinned.id)
        try await model.store.updateSession(id: running.id, status: .running, updatesRecency: false)
        try await model.store.updateSession(id: codexRunning.id, status: .running, updatesRecency: false)
        try await model.store.markUnread(id: moved.id)
        model.composerDrafts.tasks.draft(for: drafted.id).text = "Words not sent yet"

        try writeSession(fixture.desktop, sessionFile(id: Self.ids[0], cwd: fixture.project, title: "Renamed in the app",
                                                      activity: 2_000_000))
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[1], cwd: fixture.project, title: "The app's title",
                                                      activity: 2_500_000))
        for (index, id) in Self.ids[2...6].enumerated() {
            try writeSession(fixture.desktop, sessionFile(id: id, cwd: fixture.project, title: "Archived \(index)",
                                                          archived: true, activity: 1_000_000))
        }
        for id in Self.ids[0...6] { try transcript(fixture.config, fixture.project, id) }
        await fixture.codex.enqueue(method: "thread/list", result: .object(["data": .array([]), "nextCursor": .null]))
        await fixture.codex.enqueue(method: "thread/list", result: .object([
            "data": .array([thread("t-idle", "Idle", in: fixture.project, updatedAt: 1_000),
                            thread("t-running", "Running", in: fixture.project, updatedAt: 1_000)]),
            "nextCursor": .null]))

        await model.followSessionLists()

        func current(_ task: SessionRecord) -> SessionRecord? { model.store.sessions.first { $0.id == task.id } }
        let after = try XCTUnwrap(current(moved))
        XCTAssertEqual(after.updatedAt, Date(timeIntervalSince1970: 2_000), "Forward to the app's last activity")
        XCTAssertEqual(after.title, "Renamed in the app")
        XCTAssertEqual(after.titleOrigin, .provider)
        XCTAssertEqual(after.providerSessionID, moved.providerSessionID)
        XCTAssertEqual(after.environmentScope, moved.environmentScope)
        XCTAssertEqual(after.connection, moved.connection)
        XCTAssertEqual(after.projectID, moved.projectID)
        XCTAssertTrue(after.hasUnreadUpdate, "Reading state stays")
        XCTAssertFalse(after.isPinned)
        let kept = try XCTUnwrap(current(named))
        XCTAssertEqual(kept.title, "My own name", "The person's title stays")
        XCTAssertEqual(kept.updatedAt, Date(timeIntervalSince1970: 3_000), "Never moved back")

        XCTAssertNil(current(idle), "Archived in the app and idle here: archived")
        XCTAssertNil(current(codexIdle), "Archived in Codex and idle here: archived")
        for task in [drafted, continued, pinned, running, codexRunning] {
            XCTAssertNotNil(current(task), "\(task.providerSessionID ?? "") stays listed")
        }
        XCTAssertEqual(model.composerDrafts.tasks.existingDraft(for: drafted.id)?.text, "Words not sent yet")
        XCTAssertTrue(try XCTUnwrap(current(pinned)).isPinned)
        await model.loadArchivedTasks()
        let archived = try XCTUnwrap(model.store.archivedSessions)
        XCTAssertEqual(Set(archived.map(\.id)), [idle.id, codexIdle.id])
        XCTAssertTrue(archived.allSatisfy(\.isProviderArchived), "Archived in the source")
        XCTAssertEqual(archived.first { $0.id == idle.id }?.session.providerSessionID, Self.ids[2])
        let methods = await fixture.codex.requestMethods
        XCTAssertEqual(methods, ["initialize", "thread/list", "thread/list"], "No thread/archive, no write to Codex")

        await fixture.codex.enqueue(method: "thread/unarchive",
                                    result: .object(["thread": .object(["id": .string("t-idle")])]))
        for record in archived { await model.unarchive(record) }
        XCTAssertNil(model.archivedTaskError)
        XCTAssertNotNil(current(idle))
        XCTAssertNotNil(current(codexIdle))
        let restoreRequests = await fixture.codex.requests.dropFirst(methods.count)
        XCTAssertEqual(restoreRequests.map { "\($0.method) \($0.params["threadId"]?.stringValue ?? "")" },
                       ["thread/unarchive t-idle"], "The Codex thread comes back open too")
        let claudeCalls = await fixture.claude.calls
        XCTAssertEqual(claudeCalls, [], "Nothing is written for the Claude session")
    }

    func testAClaudeTaskFollowsItsSessionOutOfAFolderThatIsGone() async throws {
        let fixture = try makeFixture(checksTaskFolders: true)
        let model = fixture.model
        let left = Project.canonical(root.appending(path: "left"))
        let elsewhere = Project.canonical(root.appending(path: "elsewhere"))
        for folder in [left, elsewhere] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let named = model.projects.ensureProject(forRoot: left, name: "Acme")
        func make(_ id: String, in folder: URL, project: UUID? = nil) async throws -> SessionRecord {
            try await model.store.createSession(
                harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                title: "Imported", titleOrigin: .provider, providerSessionID: id, selectsSession: false,
                connection: fixture.claudeAccount, projectID: project, lastActivityAt: Date(timeIntervalSince1970: 1_000))
        }
        let opened = try await make(Self.ids[0], in: left, project: named.id)
        let stays = try await make(Self.ids[1], in: elsewhere)
        let unsent = try await make(Self.ids[2], in: root.appending(path: "gone"))
        let lost = try await make(Self.ids[3], in: root.appending(path: "gone"))
        model.store.selectedSessionID = opened.id
        model.composerDrafts.tasks.draft(for: opened.id).text = "Words not sent yet"
        model.composerDrafts.tasks.draft(for: unsent.id).diffComments = [
            DiffComment(path: "a.swift", workspaceRoot: nil, start: .init(side: .right, line: 1),
                        end: .init(side: .right, line: 1), diffHunk: nil, body: "Look here")]
        for id in Self.ids[0...2] {
            try writeSession(fixture.desktop, sessionFile(id: id, cwd: fixture.project, title: "Imported", activity: 900_000))
            try transcript(fixture.config, fixture.project, id)
        }
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[3], cwd: root.appending(path: "nowhere"),
                                                      title: "Imported", activity: 900_000))
        try transcript(fixture.config, root.appending(path: "nowhere"), Self.ids[3])
        let filesBefore = try desktopFiles(fixture.desktop)
        func current(_ task: SessionRecord) throws -> SessionRecord {
            try XCTUnwrap(model.store.sessions.first { $0.id == task.id })
        }

        await model.refreshTaskFolder(opened.id)
        XCTAssertEqual(try current(opened).workspaceURL, opened.workspaceURL, "A folder that is there is never left")

        try FileManager.default.removeItem(at: left)
        await model.refreshTaskFolder(opened.id)
        let moved = try current(opened)
        XCTAssertTrue(Project.isSamePath(moved.workspaceURL, fixture.project), "Opening it follows at once")
        XCTAssertNil(model.missingTaskFolders[opened.id])
        XCTAssertEqual(moved.providerSessionID, opened.providerSessionID)
        XCTAssertEqual(moved.connection, opened.connection)
        XCTAssertEqual(moved.updatedAt, opened.updatedAt)
        XCTAssertEqual(moved.projectID, named.id, "It stays in its project")
        XCTAssertEqual(moved.additionalRoots, [])
        let project = try XCTUnwrap(model.projects.project(id: named.id))
        XCTAssertEqual(project.name, "Acme")
        XCTAssertEqual(project.roots, [fixture.project], "The project's folder was the one that moved")
        XCTAssertEqual(project.primaryRoot, fixture.project)
        XCTAssertEqual(model.composerDrafts.tasks.existingDraft(for: opened.id)?.text, "Words not sent yet")

        await model.followSessionLists()
        XCTAssertEqual(try current(stays).workspaceURL, stays.workspaceURL)
        XCTAssertEqual(try current(unsent).workspaceURL, unsent.workspaceURL, "Comments on the old folder's changes hold it")
        XCTAssertEqual(try current(lost).workspaceURL, lost.workspaceURL, "Nowhere to go")
        model.composerDrafts.tasks.draft(for: unsent.id).diffComments = []
        await model.followSessionLists()
        XCTAssertTrue(Project.isSamePath(try current(unsent).workspaceURL, fixture.project), "The list's pass follows too")
        XCTAssertEqual(try desktopFiles(fixture.desktop), filesBefore)
        let claudeCalls = await fixture.claude.calls
        XCTAssertEqual(claudeCalls, [])
    }

    func testAProjectKeepsItsFolderWhenItsTaskMovesToOneItCannotTake() async throws {
        let home = root.appending(path: "home")
        let fixture = try makeFixture(checksTaskFolders: true, chatWorkspaceHome: home)
        let model = fixture.model
        func folder(_ path: String) throws -> URL {
            let folder = root.appending(path: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return Project.canonical(folder)
        }
        func write(_ text: String, to path: String) throws {
            try Data(text.utf8).write(to: root.appending(path: path))
        }
        let shared = try folder("shared")
        let kept = try folder("kept")
        let taken = try folder("taken")
        model.projects.ensureProject(forRoot: taken, name: "Other")
        let metadata = try folder("repository/.git/worktrees/branch")
        let worktree = try folder("repository/.claude/worktrees/branch")
        try write("gitdir: \(metadata.path(percentEncoded: false))\n", to: "repository/.claude/worktrees/branch/.git")
        try write("ref: refs/heads/branch\n", to: "repository/.git/worktrees/branch/HEAD")
        try write("../..\n", to: "repository/.git/worktrees/branch/commondir")
        let chat = try folder("home/Documents/Yardlet/chat")
        let temporary = try folder("scratch/session")
        let besideHidden = try folder("beside-hidden")
        let besideWorktree = try folder("beside-worktree")

        for (index, destination) in [shared, taken, worktree, chat, temporary, besideHidden, besideWorktree].enumerated() {
            let left = try folder("left-\(index)")
            let own = model.projects.ensureProject(forRoot: left, name: "Acme \(index)")
            if destination == shared {
                model.projects.addRoot(shared, to: own.id)
                model.projects.addRoot(kept, to: own.id)
            }
            if destination == besideHidden { model.projects.hide(own.id) }
            var sibling: SessionRecord?
            if destination == besideWorktree {
                sibling = try await model.store.createSession(
                    harness: .claudeCode, workspaceURL: folder("sibling"), runtimeExecutableURL: URL(filePath: "/bin/echo"),
                    title: "Sibling", selectsSession: false,
                    workspaceOrigin: WorkspaceGitOrigin(originWorkspacePath: left.path(percentEncoded: false)))
            }
            let before = try XCTUnwrap(model.projects.project(id: own.id))
            let task = try await model.store.createSession(
                harness: .claudeCode, workspaceURL: left, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                title: "Imported", titleOrigin: .provider, providerSessionID: Self.ids[index], selectsSession: false,
                connection: fixture.claudeAccount, projectID: own.id, lastActivityAt: Date(timeIntervalSince1970: 1_000))
            try FileManager.default.removeItem(at: left)

            let moved = await model.moveClaudeTask(task, to: destination)
            XCTAssertTrue(moved, destination.path)
            let current = try XCTUnwrap(model.store.sessions.first { $0.id == task.id })
            XCTAssertTrue(Project.isSamePath(current.workspaceURL, destination))
            XCTAssertEqual(current.projectID, own.id)
            XCTAssertEqual(current.additionalRoots.map { URL(filePath: $0).lastPathComponent },
                           destination == shared ? ["kept"] : [], "The folder that is gone is not given to the agent")
            let after = try XCTUnwrap(model.projects.project(id: own.id))
            XCTAssertEqual(after.roots, before.roots, destination.path)
            XCTAssertEqual(after.primaryRoot, before.primaryRoot, destination.path)
            XCTAssertEqual(after.isHidden, before.isHidden, destination.path)
            if let sibling {
                XCTAssertEqual(model.projects.project(for: sibling)?.id, own.id, "Its worktree task stays in the project")
            }
        }
        XCTAssertEqual(model.store.sessions.first { Project.isSamePath($0.workspaceURL, worktree) }?.worktreeName, "branch")
    }

    func testAMoveToChatsWhileATaskFollowsItsFolderIsKept() async throws {
        let left = Project.canonical(root.appending(path: "left"))
        let destination = Project.canonical(root.appending(path: "destination"))
        for folder in [left, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let started = expectation(description: "The folder's origin is being read")
        started.assertForOverFulfill = false
        let release = DispatchSemaphore(value: 0)
        let fixture = try makeFixture(checksTaskFolders: true, workspaceOrigin: { folder in
            if Project.isSamePath(folder, destination) {
                started.fulfill()
                release.wait()
                release.signal()
            }
            return .none
        })
        defer { release.signal() }
        let model = fixture.model
        let own = model.projects.ensureProject(forRoot: left, name: "Acme")
        let task = try await model.store.createSession(
            harness: .claudeCode, workspaceURL: left, runtimeExecutableURL: URL(filePath: "/bin/echo"),
            title: "Imported", titleOrigin: .provider, providerSessionID: Self.ids[0], selectsSession: false,
            connection: fixture.claudeAccount, projectID: own.id)
        try FileManager.default.removeItem(at: left)

        let move = Task { await model.moveClaudeTask(task, to: destination) }
        await fulfillment(of: [started], timeout: testWaitLimitSeconds)
        let inChats = await model.moveTask(task, to: nil)
        XCTAssertEqual(inChats?.isMovedToChats, true)
        release.signal()
        let moved = await move.value

        XCTAssertTrue(moved)
        let current = try XCTUnwrap(model.store.sessions.first { $0.id == task.id })
        XCTAssertTrue(Project.isSamePath(current.workspaceURL, destination))
        XCTAssertTrue(current.isMovedToChats)
        XCTAssertNil(current.projectID)
        XCTAssertEqual(model.projects.project(id: own.id)?.roots, [left])
    }

    func testAYardletCreatedClaudeSessionIsNotImportedASecondTime() async throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let sharedHome = root.appending(path: "shared-home")
        try FileManager.default.createDirectory(at: sharedHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.config.appending(path: "projects"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sharedHome.appending(path: "projects"),
                                                   withDestinationURL: fixture.config.appending(path: "projects"))
        let otherHome = root.appending(path: "other-home")
        try FileManager.default.createDirectory(at: otherHome.appending(path: "projects"), withIntermediateDirectories: true)
        let shared = ProviderConnection(id: "claude-shared", name: "shared@example.test", harness: .claudeCode,
                                        providerID: nil, homePath: sharedHome.path, credentialSelector: nil)
        let other = ProviderConnection(id: "claude-other", name: "other@example.test", harness: .claudeCode,
                                       providerID: nil, homePath: otherHome.path, credentialSelector: nil)
        func make(_ id: String, connection: ProviderConnection, parent: UUID? = nil) async throws -> SessionRecord {
            try await model.store.createSession(
                harness: .claudeCode, workspaceURL: fixture.project, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                title: "Made in Yardlet", titleOrigin: .provisional, providerSessionID: id, selectsSession: false,
                connection: connection, lastActivityAt: Date(timeIntervalSince1970: 1_000), parentTaskID: parent)
        }
        let parent = try await make(Self.ids[5], connection: fixture.claudeAccount)
        let child = try await make(Self.ids[0], connection: shared, parent: parent.id)
        _ = try await make(Self.ids[1], connection: other)
        let deleted = try await make(Self.ids[2], connection: fixture.claudeAccount)
        let archived = try await make(Self.ids[3], connection: fixture.claudeAccount)
        try await model.store.discardSession(id: deleted.id)
        try await model.store.archiveSession(id: archived.id)
        for id in Self.ids[0...3] {
            try writeSession(fixture.desktop, sessionFile(id: id, cwd: fixture.project, title: "Listed by a source",
                                                          activity: 2_000_000))
            try transcript(fixture.config, fixture.project, id)
        }
        let before = model.store.sessions.map(\.id)

        await model.followSessionLists()

        XCTAssertEqual(model.store.sessions.map(\.id), before, "No second task")
        XCTAssertEqual(model.store.sessions.first { $0.id == child.id }?.parentTaskID, parent.id)
        XCTAssertEqual(model.store.sessions.first { $0.id == child.id }?.connection, shared,
                       "Matched across accounts sharing the history, and its account stays")
        await model.loadArchivedTasks()
        XCTAssertEqual(model.store.archivedSessions?.map(\.id), [archived.id], "Not unarchived")
    }

    func testUnarchivingInYardletIsNotUndoneUntilTheSourceOpensItAgain() async throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let task = try await model.store.createSession(
            harness: .claudeCode, workspaceURL: fixture.project, runtimeExecutableURL: URL(filePath: "/bin/echo"),
            title: "Imported", titleOrigin: .provider, providerSessionID: Self.ids[0], selectsSession: false,
            connection: fixture.claudeAccount, lastActivityAt: Date(timeIntervalSince1970: 1_000))
        try transcript(fixture.config, fixture.project, Self.ids[0])
        let file = try writeSession(fixture.desktop, sessionFile(id: Self.ids[0], cwd: fixture.project, title: "Imported",
                                                                 archived: true, activity: 1_000_000))
        await model.followSessionLists()
        XCTAssertTrue(model.store.sessions.isEmpty, "Archived with its source")

        await model.loadArchivedTasks()
        await model.unarchive(try XCTUnwrap(model.store.archivedSessions?.first))
        XCTAssertEqual(model.store.sessions.map(\.id), [task.id])
        XCTAssertEqual(model.sessionListFollowKeptListed(), [task.id])
        await model.followSessionLists()
        XCTAssertEqual(model.store.sessions.map(\.id), [task.id], "Kept listed while the source has it archived")

        try sessionFile(id: Self.ids[0], cwd: fixture.project, title: "Imported", activity: 1_000_000).write(to: file)
        await model.followSessionLists()
        XCTAssertEqual(model.sessionListFollowKeptListed(), [], "Let go once the source lists it open")
        XCTAssertEqual(model.store.sessions.map(\.id), [task.id])

        try sessionFile(id: Self.ids[0], cwd: fixture.project, title: "Imported", archived: true,
                        activity: 1_000_000).write(to: file)
        await model.followSessionLists()
        XCTAssertTrue(model.store.sessions.isEmpty, "A later archive in the source counts again")
    }

    func testLaunchRunsAPassAndTheRefreshRunsOneWhenAsked() async throws {
        let fixture = try makeFixture()
        let model = fixture.model
        try writeSession(fixture.desktop, sessionFile(id: Self.ids[0], cwd: fixture.project, title: "First"))
        try transcript(fixture.config, fixture.project, Self.ids[0])
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        model.sessionListFollowIsReady = false
        await model.followSessionListsIfDue(now: start)
        await model.followSessionListsNow(now: start)
        XCTAssertTrue(model.store.sessions.isEmpty, "Not before the index is restored")

        model.sessionListFollowIsReady = true
        await model.followSessionListsIfDue(now: start)
        XCTAssertEqual(model.store.sessions.count, 1)
        XCTAssertFalse(model.isFollowingSessionLists)

        try writeSession(fixture.desktop, sessionFile(id: Self.ids[1], cwd: fixture.project, title: "Second"))
        try transcript(fixture.config, fixture.project, Self.ids[1])
        await model.followSessionListsIfDue(now: start.addingTimeInterval(60))
        XCTAssertEqual(model.store.sessions.count, 1, "Launch's pass does not repeat by itself")
        await model.followSessionListsNow(now: start.addingTimeInterval(61))
        XCTAssertEqual(model.store.sessions.count, 2, "Asked, it runs at once")
        XCTAssertFalse(model.isFollowingSessionLists)
    }

    func testTheAccountMenuOffersTheRefreshAndSaysWhileItRuns() {
        let idle = SidebarAccountMenu.make(settingsSections: [.accounts])
        let item = idle.items.first { $0.destination == .refreshFromOtherApps }
        XCTAssertEqual(item?.title, L10n.string("Refresh from the Claude App and Codex"))
        XCTAssertEqual(item?.isEnabled, true)
        let running = SidebarAccountMenu.make(settingsSections: [.accounts], refreshing: true)
        let busy = running.items.first { $0.destination == .refreshFromOtherApps }
        XCTAssertEqual(busy?.title, L10n.string("Refreshing from the Claude App and Codex…"))
        XCTAssertEqual(busy?.isEnabled, false)
    }

    private func entry(_ id: String, harness: HarnessKind = .claudeCode, in folder: URL, at seconds: TimeInterval,
                       archived: Bool = false, title: String? = "Title") -> SessionListFollow.Entry {
        SessionListFollow.Entry(
            conversation: ImportableConversation(harness: harness, providerSessionID: id, title: title ?? "Listed",
                                                 workspaceURL: folder, updatedAt: Date(timeIntervalSince1970: seconds),
                                                 isOpenElsewhere: false),
            isArchived: archived, sourceTitle: title)
    }

    private func task(_ id: String, harness: HarnessKind = .claudeCode, in folder: URL, updatedAt seconds: TimeInterval = 0,
                      title: String = "Title", origin: SessionTitleOrigin = .provider) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/bin/echo"),
                      title: title, titleOrigin: origin, createdAt: Date(timeIntervalSince1970: 0),
                      updatedAt: Date(timeIntervalSince1970: seconds), providerSessionID: id)
    }

    private func state(tasks: [SessionRecord], indexed: Set<SessionListFollow.IndexedSession> = [],
                       busy: Set<UUID> = [], keptListed: Set<UUID> = [],
                       now: Date = Date(timeIntervalSince1970: 1_000_000)) -> SessionListFollow.State {
        let all = indexed.union(tasks.compactMap { task in
            task.providerSessionID.map { SessionListFollow.IndexedSession(harness: task.harness, providerSessionID: $0) }
        })
        return SessionListFollow.State(
            tasks: tasks, indexed: all,
            task: { conversation in
                tasks.first { $0.harness == conversation.harness && $0.providerSessionID == conversation.providerSessionID }
            },
            isBusy: { busy.contains($0.id) }, keptListed: keptListed, now: now)
    }

    private static let ids = (1...8).map { String(format: "%08d-3333-4444-8555-666666666666", $0) }

    private static func chatFolder() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Claude/scratch-workspaces/yardlet-follow-test-\(UUID().uuidString.prefix(8))",
                       directoryHint: .isDirectory).standardizedFileURL
    }

    private struct Fixture {
        let model: AppModel
        let claude: FollowClaudeRecorder
        let codex: FakeCodexTransport
        let claudeAccount: ProviderConnection
        let config: URL
        let desktop: URL
        let project: URL
    }

    private func makeFixture(checksTaskFolders: Bool = false, chatWorkspaceHome: URL? = nil,
                             workspaceOrigin: @escaping @Sendable (URL) -> WorkspaceGitOrigin = {
                                 GitWorktreeOriginResolver.resolve(workspaceURL: $0)
                             }) throws -> Fixture {
        let project = Project.canonical(root.appending(path: "project"))
        let config = root.appending(path: "config")
        let desktop = root.appending(path: "claude-code-sessions")
        for folder in [project, config, desktop] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let claudeCLI = root.appending(path: "claude")
        let codexCLI = root.appending(path: "codex")
        try Data("#!/bin/sh\n".utf8).write(to: claudeCLI)
        try Data("#!/bin/sh\nprintf 'codex-cli 0.163.0\\n'\n".utf8).write(to: codexCLI)
        for file in [claudeCLI, codexCLI] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let transport = FakeCodexTransport(responses: ["initialize": [.object(["platformOs": .string("macos")])]])
        let codex = YHPCodexCompatibilityAdapter(adapter: CodexAdapter(executableURL: codexCLI, transport: transport),
                                                 manifest: HarnessProtocolCompatibilityManifest.codex())
        let claude = FollowClaudeRecorder()
        let suite = testDefaultsSuite("NativeHarnessClientTests.SessionListFollow")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository(), workspaceOrigin: workspaceOrigin),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry(factory: { harness, _ in harness == .codex ? codex as any HarnessAdapter : claude },
                                      startsHarnessesInTaskFolders: checksTaskFolders),
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: config, codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            chatWorkspaceHome: chatWorkspaceHome,
            sessionTitleResolver: { _ in nil },
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        model.runtimeSelections.select(claudeCLI, for: .claudeCode)
        model.runtimeSelections.select(codexCLI, for: .codex)
        model.claudeDesktopSessionsRoot = desktop
        let scratch = ProjectSidebarPresentation.normalizedPath(for: root.appending(path: "scratch")) + "/"
        model.sessionListFollowSkipsFolder = { ProjectSidebarPresentation.normalizedPath(for: $0).hasPrefix(scratch) }
        let account = ProviderConnection(id: "claude-work", name: "work@example.test", harness: .claudeCode,
                                         providerID: nil, homePath: config.path, credentialSelector: nil)
        try model.connections.save(account)
        model.connections.selection[.claudeCode] = account.id
        return Fixture(model: model, claude: claude, codex: transport, claudeAccount: account, config: config,
                       desktop: desktop, project: project)
    }

    private func sessionFile(id: String, cwd: URL, title: String?, archived: Bool = false,
                             activity: Int64 = 1_791_000_000_000, earlier: [(id: String, leftAt: Int64?)] = []) -> Data {
        var value: [String: JSONValue] = [
            "sessionId": .string("local_\(UUID().uuidString.lowercased())"), "cliSessionId": .string(id),
            "cwd": .string(cwd.path(percentEncoded: false)), "originCwd": .string(cwd.path(percentEncoded: false)),
            "isArchived": .bool(archived), "createdAt": .integer(activity - 60_000), "lastActivityAt": .integer(activity),
            "lastFocusedAt": .integer(activity), "permissionMode": .string("default")
        ]
        if let title { value["title"] = .string(title) }
        if !earlier.isEmpty {
            value["priorCliSessionIds"] = .array(earlier.map { .string($0.id) })
            value["priorCliSessionLeftAt"] = .object(Dictionary(uniqueKeysWithValues: earlier.compactMap { prior in
                prior.leftAt.map { (prior.id, JSONValue.integer($0)) }
            }))
        }
        return (try? JSONEncoder().encode(JSONValue.object(value))) ?? Data()
    }

    @discardableResult
    private func writeSession(_ desktop: URL, _ data: Data, account: String = "account-1") throws -> URL {
        let folder = desktop.appending(path: "org-1/\(account)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "local_\(UUID().uuidString.lowercased()).json")
        try data.write(to: file)
        return file
    }

    @discardableResult
    private func transcript(_ config: URL, _ workspace: URL, _ id: String) throws -> URL {
        let folder = config.appending(path: "projects/\(ClaudeConversationCatalog.projectFolderName(for: workspace))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(id).jsonl")
        let line: [String: JSONValue] = [
            "type": .string("user"), "uuid": .string(UUID().uuidString), "parentUuid": .null, "sessionId": .string(id),
            "isSidechain": .bool(false), "message": .object(["role": .string("user"), "content": .string("Hello")])]
        var data = try JSONEncoder().encode(JSONValue.object(line))
        data.append(10)
        try data.write(to: file)
        return file
    }

    private func thread(_ id: String, _ name: String, in workspace: URL, source: JSONValue = .string("vscode"),
                        updatedAt: Int64 = 1_791_000_000, recencyAt: Int64? = nil) -> JSONValue {
        var value: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "preview": .string("First request of \(id)"),
            "cwd": .string(workspace.standardizedFileURL.path(percentEncoded: false)),
            "updatedAt": .integer(updatedAt), "source": source, "parentThreadId": .null, "ephemeral": .bool(false),
            "status": .object(["type": .string("notLoaded")])]
        if let recencyAt { value["recencyAt"] = .integer(recencyAt) }
        return .object(value)
    }

    private func desktopFiles(_ desktop: URL) throws -> [String: [String]] {
        var files: [String: [String]] = [:]
        let enumerator = FileManager.default.enumerator(at: desktop, includingPropertiesForKeys: [.contentModificationDateKey])
        for case let file as URL in enumerator?.allObjects ?? [] where file.pathExtension == "json" {
            let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            files[file.path] = [try Data(contentsOf: file).base64EncodedString(), "\(modified?.timeIntervalSince1970 ?? 0)"]
        }
        return files
    }
}

private actor FollowClaudeRecorder: HarnessAdapter {
    nonisolated let kind = HarnessKind.claudeCode
    private(set) var calls: [String] = []

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                 capabilities: .unavailable, fingerprint: "stub")
    }
    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        calls.append("create")
        return HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                    providerSessionID: UUID().uuidString, workspaceURL: request.workspaceURL)
    }
    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        calls.append("resume \(providerSessionID)")
        return HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                                    workspaceURL: workspaceURL)
    }
    func send(_ prompt: String, to session: HarnessSessionHandle) async throws { calls.append("send \(prompt)") }
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        AsyncStream { _ in }
    }
    func close(_ session: HarnessSessionHandle) async {}
}
