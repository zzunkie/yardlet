import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ChatPlacementTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appending(path: "home", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "chat-placement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testANewChatsFolderIsNamedForTheDayAndNeverReusesOne() throws {
        let chats = ChatWorkspaces.yardletRoot(home: home)
        let day = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(
            timeZone: .current, year: 2026, month: 10, day: 12, hour: 23, minute: 30)))
        XCTAssertEqual(ChatWorkspaces.dayName(for: day), "2026-10-12")

        let first = try ChatWorkspaces.makeFolder(in: chats, on: day)
        XCTAssertEqual(first.path(percentEncoded: false),
                       chats.appending(path: "2026-10-12/new-chat").path(percentEncoded: false))
        let second = try ChatWorkspaces.makeFolder(in: chats, on: day)
        XCTAssertEqual(second.lastPathComponent, "new-chat-2")
        try FileManager.default.createDirectory(at: chats.appending(path: "2026-10-12/new-chat-3"),
                                                withIntermediateDirectories: false)
        try Data("kept".utf8).write(to: chats.appending(path: "2026-10-12/new-chat-3/notes.txt"))
        XCTAssertEqual(try ChatWorkspaces.makeFolder(in: chats, on: day).lastPathComponent, "new-chat-4")
        XCTAssertEqual(try String(contentsOf: chats.appending(path: "2026-10-12/new-chat-3/notes.txt"), encoding: .utf8),
                       "kept")
        let nextDay = day.addingTimeInterval(3_600)
        XCTAssertEqual(try ChatWorkspaces.makeFolder(in: chats, on: nextDay).path(percentEncoded: false),
                       chats.appending(path: "2026-10-13/new-chat").path(percentEncoded: false))
        XCTAssertTrue(ChatWorkspaces.isChat(first, home: home))
    }

    func testTheDraftStartsAChatWithoutAFolder() throws {
        let project = URL(filePath: "/tmp/chat-placement-project")
        let draft = NewTaskDraft()
        draft.prepare(defaultWorkspaceURL: project, availableHarnesses: [.claudeCode])
        draft.text = "Plan the weekend trip"
        draft.setStartsInNewWorktree(true, projectID: UUID())
        draft.chooseChat()
        XCTAssertTrue(draft.startsChat)
        XCTAssertNil(draft.workspaceURL)
        XCTAssertNil(draft.projectID)
        XCTAssertTrue(draft.canCreate(runtimeURL: URL(filePath: "/usr/bin/true")))

        draft.prepare(defaultWorkspaceURL: project, availableHarnesses: [.claudeCode])
        XCTAssertTrue(draft.startsChat)
        let restored = NewTaskDraft()
        restored.apply(draft.snapshot)
        XCTAssertTrue(restored.startsChat)
        XCTAssertNil(restored.workspaceURL)
        let old = try JSONDecoder().decode(HomeDraftSnapshot.self, from: Data(#"{"text":"x","hasPreparedWorkspace":true}"#.utf8))
        XCTAssertNil(old.startsChat, "A draft saved before chats starts in its folder")

        let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: URL(filePath: "/usr/bin/true"),
                                                             startsInNewWorktree: true))
        XCTAssertNil(submission.workspaceURL)
        XCTAssertTrue(submission.startsChat)
        XCTAssertNil(submission.projectID)
        XCTAssertFalse(submission.startsInNewWorktree, "A chat's folder has no repository to branch")
        draft.complete(submission, succeeded: true)
        XCTAssertEqual(draft.text, "", "A started chat clears the draft")
        XCTAssertTrue(draft.startsChat, "The next task starts as a chat again")

        draft.workspaceURL = project
        XCTAssertFalse(draft.startsChat)
        XCTAssertFalse(NewTaskDraft().startsChat)

        draft.workspaceURL = nil
        XCTAssertTrue(draft.startsChat)
        let empty = NewTaskDraft()
        empty.prepare(defaultWorkspaceURL: nil, availableHarnesses: [.claudeCode])
        empty.text = "Plan the weekend trip"
        XCTAssertTrue(empty.startsChat)
        XCTAssertNil(try XCTUnwrap(empty.beginSubmission(runtimeURL: URL(filePath: "/usr/bin/true"))).workspaceURL)
    }

    func testANewChatGetsItsOwnFolderAndNoProject() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        let draft = NewTaskDraft()
        draft.prepare(defaultWorkspaceURL: nil, availableHarnesses: [.claudeCode])
        draft.chooseChat()
        draft.text = "Plan the weekend trip"
        let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let result = try await model.createTask(submission)
        let created = try XCTUnwrap(result)

        let today = ChatWorkspaces.dayName(for: Date())
        let folder = ChatWorkspaces.yardletRoot(home: home).appending(path: "\(today)/new-chat")
        XCTAssertEqual(created.workspaceURL.path(percentEncoded: false), Project.canonical(folder).path(percentEncoded: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        XCTAssertNil(created.projectID)
        XCTAssertTrue(created.additionalRoots.isEmpty)
        XCTAssertTrue(model.projects.projects.isEmpty, "A chat makes no project")
        XCTAssertNil(model.project(for: created))
        XCTAssertEqual(model.projects.chats(sessions: model.store.sessions).map(\.id), [created.id])
        XCTAssertTrue(model.projects.visibleGroups(sessions: model.store.sessions).isEmpty)
        let started = await fixture.adapter.createdWorkspaces
        XCTAssertEqual(started.map { $0.path(percentEncoded: false) }, [created.workspaceURL.path(percentEncoded: false)])

        draft.complete(submission, succeeded: true)
        draft.text = "Another question"
        let next = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let nextResult = try await model.createTask(next)
        let second = try XCTUnwrap(nextResult)
        XCTAssertEqual(second.workspaceURL.lastPathComponent, "new-chat-2")
        XCTAssertTrue(model.projects.projects.isEmpty)
    }

    func testATaskInAFolderGetsNoProjectUnlessThePersonAddedIt() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        let codexChat = home.appending(path: "Documents/Codex/2026-10-09/new-chat", directoryHint: .isDirectory)
        let explicit = home.appending(path: "Documents/Yardlet/2026-10-01/notes", directoryHint: .isDirectory)
        let plain = root.appending(path: "plain-project", directoryHint: .isDirectory)
        for folder in [codexChat, explicit, plain] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let forNewTask = await model.projectForNewTask(workspaceURL: codexChat, projectID: nil)
        XCTAssertNil(forNewTask)
        let added = model.projects.ensureProject(forRoot: explicit, name: "Notes")

        let chatResult = await model.createSession(
            harness: .claudeCode, workspaceURL: codexChat, runtimeExecutableURL: fixture.cli, title: "Chat")
        let inProjectResult = await model.createSession(
            harness: .claudeCode, workspaceURL: explicit, runtimeExecutableURL: fixture.cli, title: "Notes task")
        let ordinaryResult = await model.createSession(
            harness: .claudeCode, workspaceURL: plain, runtimeExecutableURL: fixture.cli, title: "Project task")
        let chat = try XCTUnwrap(chatResult)
        let inProject = try XCTUnwrap(inProjectResult)
        let ordinary = try XCTUnwrap(ordinaryResult)
        XCTAssertNil(chat.projectID)
        XCTAssertEqual(inProject.projectID, added.id, "A chat's folder the person added stays a project")
        XCTAssertNil(ordinary.projectID, "Any other folder is no project until the person adds it")
        XCTAssertFalse(ordinary.isMovedToChats)
        XCTAssertEqual(model.projects.projects.map(\.name), ["Notes"])
        XCTAssertEqual(Set(model.projects.chats(sessions: model.store.sessions).map(\.id)), [chat.id, ordinary.id])

        model.projects.hide(added.id)
        let besideHiddenResult = await model.createSession(
            harness: .claudeCode, workspaceURL: explicit, runtimeExecutableURL: fixture.cli, title: "After hiding")
        let besideHidden = try XCTUnwrap(besideHiddenResult)
        XCTAssertNil(besideHidden.projectID)
        XCTAssertTrue(besideHidden.isMovedToChats)
        XCTAssertEqual(model.projects.project(id: added.id)?.isHidden, true)
        XCTAssertEqual(Set(model.projects.chats(sessions: model.store.sessions).map(\.id)),
                       [chat.id, ordinary.id, besideHidden.id])
        XCTAssertFalse(model.projects.visibleGroups(sessions: model.store.sessions).flatMap(\.sessions)
            .contains { $0.id == inProject.id }, "Its earlier task stays hidden with it")
        let forChosenProject = await model.projectForNewTask(workspaceURL: explicit, projectID: added.id)
        XCTAssertNil(forChosenProject)
        let namedResult = await model.createSession(
            harness: .claudeCode, workspaceURL: explicit, runtimeExecutableURL: fixture.cli, title: "Named",
            projectID: added.id)
        let named = try XCTUnwrap(namedResult)
        XCTAssertNil(named.projectID)
        XCTAssertTrue(named.isMovedToChats)
        let caller = try XCTUnwrap(model.sessionToolCaller(chat.id))
        XCTAssertNil(try model.sessionToolPlace(explicit.path(percentEncoded: false), caller: caller).get().project)

        let conversation = ImportableConversation(
            harness: .claudeCode, providerSessionID: "55555555-2222-4333-8444-666666666666", title: "From the app",
            workspaceURL: explicit, updatedAt: Date(), isOpenElsewhere: false)
        XCTAssertEqual(model.importDestination(for: conversation), .chats)
        let importedResult = await model.importConversation(conversation, connection: nil)
        let imported = try XCTUnwrap(importedResult)
        XCTAssertNil(imported.projectID)
        XCTAssertTrue(imported.isMovedToChats)
        XCTAssertEqual(model.projects.project(id: added.id)?.isHidden, true)
    }

    func testStartingATaskInAChosenRealFolderRegistersAProjectWithoutTouchingChatsOrHiddenProjects() async throws {
        let realFolder = root.appending(path: "chosen-repo", directoryHint: .isDirectory)
        let mainRepo = root.appending(path: "main-repo", directoryHint: .isDirectory)
        let worktree = root.appending(path: "main-repo-wt", directoryHint: .isDirectory)
        let hiddenRepo = root.appending(path: "hidden-repo", directoryHint: .isDirectory)
        let hiddenWorktree = root.appending(path: "hidden-repo-wt", directoryHint: .isDirectory)
        let codexChat = home.appending(path: "Documents/Codex/2026-10-09/new-chat", directoryHint: .isDirectory)
        for folder in [realFolder, mainRepo, worktree, hiddenRepo, hiddenWorktree, codexChat] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let fixture = try makeModel { url in
            if Project.isSamePath(url, worktree) {
                return WorkspaceGitOrigin(originWorkspacePath: mainRepo.path(percentEncoded: false),
                                          worktreeName: "main-repo-wt", branch: "feat")
            }
            if Project.isSamePath(url, hiddenWorktree) {
                return WorkspaceGitOrigin(originWorkspacePath: hiddenRepo.path(percentEncoded: false),
                                          worktreeName: "hidden-repo-wt", branch: "secret")
            }
            return .none
        }
        let model = fixture.model

        let draft = NewTaskDraft()
        draft.prepare(defaultWorkspaceURL: nil, availableHarnesses: [.claudeCode])
        draft.workspaceURL = realFolder
        draft.projectID = nil
        XCTAssertTrue(model.projects.projects.isEmpty, "Merely selecting a folder in the draft registers nothing")

        draft.text = "Inspect the repo"
        let firstSubmission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let firstResult = try await model.createTask(firstSubmission)
        let firstTask = try XCTUnwrap(firstResult)
        let registered = try XCTUnwrap(model.projects.project(containingRoot: realFolder))
        XCTAssertEqual(firstTask.projectID, registered.id)
        XCTAssertEqual(model.projects.projects.count, 1)
        draft.complete(firstSubmission, succeeded: true)

        draft.text = "Follow up"
        let secondSubmission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let secondResult = try await model.createTask(secondSubmission)
        let secondTask = try XCTUnwrap(secondResult)
        XCTAssertEqual(secondTask.projectID, registered.id)
        XCTAssertEqual(model.projects.projects.count, 1)
        draft.complete(secondSubmission, succeeded: true)

        draft.workspaceURL = worktree
        draft.projectID = nil
        draft.text = "Work in a worktree"
        let wtSubmission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let wtResult = try await model.createTask(wtSubmission)
        let wtTask = try XCTUnwrap(wtResult)
        let mainProject = try XCTUnwrap(model.projects.project(containingRoot: mainRepo))
        XCTAssertEqual(wtTask.projectID, mainProject.id)
        XCTAssertTrue(Project.isSamePath(wtTask.workspaceURL, worktree), "The worktree stays the task's cwd")
        XCTAssertNil(model.projects.project(containingRoot: worktree), "No duplicate project for the worktree")
        draft.complete(wtSubmission, succeeded: true)

        draft.workspaceURL = codexChat
        draft.projectID = nil
        draft.text = "Scratch question"
        let chatSubmission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
        let chatResult = try await model.createTask(chatSubmission)
        let chatTask = try XCTUnwrap(chatResult)
        XCTAssertNil(chatTask.projectID)
        XCTAssertNil(model.projects.project(containingRoot: codexChat))
        XCTAssertTrue(model.projects.chats(sessions: model.store.sessions).contains { $0.id == chatTask.id })
        draft.complete(chatSubmission, succeeded: true)

        let hidden = model.projects.ensureProject(forRoot: hiddenRepo, name: "Hidden")
        model.projects.hide(hidden.id)
        let projectCount = model.projects.projects.count
        for folder in [hiddenRepo, hiddenWorktree] {
            draft.workspaceURL = folder
            draft.projectID = nil
            draft.text = "Hidden folder task"
            let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: fixture.cli))
            let taskResult = try await model.createTask(submission)
            let task = try XCTUnwrap(taskResult)
            XCTAssertNil(task.projectID)
            XCTAssertTrue(task.isMovedToChats)
            XCTAssertEqual(model.projects.project(id: hidden.id)?.isHidden, true)
            XCTAssertEqual(model.projects.projects.count, projectCount, "No duplicate project for a hidden repo")
            XCTAssertTrue(model.projects.chats(sessions: model.store.sessions).contains { $0.id == task.id })
            draft.complete(submission, succeeded: true)
        }

        let wtImport = ImportableConversation(
            harness: .claudeCode, providerSessionID: "66666666-2222-4333-8444-777777777777", title: "WT import",
            workspaceURL: worktree, updatedAt: Date(), isOpenElsewhere: false)
        XCTAssertEqual(model.importDestination(for: wtImport),
                       ConversationImportDestination(id: mainProject.id.uuidString, name: mainProject.name))
        let importedWTResult = await model.importConversation(wtImport, connection: nil)
        let importedWT = try XCTUnwrap(importedWTResult)
        XCTAssertEqual(importedWT.projectID, mainProject.id)
        XCTAssertNil(model.projects.project(containingRoot: worktree))

        let hiddenWTImport = ImportableConversation(
            harness: .claudeCode, providerSessionID: "77777777-2222-4333-8444-888888888888", title: "Hidden WT import",
            workspaceURL: hiddenWorktree, updatedAt: Date(), isOpenElsewhere: false)
        XCTAssertEqual(model.importDestination(for: hiddenWTImport), .chats)
        let importedHiddenWTResult = await model.importConversation(hiddenWTImport, connection: nil)
        let importedHiddenWT = try XCTUnwrap(importedHiddenWTResult)
        XCTAssertNil(importedHiddenWT.projectID)
        XCTAssertTrue(importedHiddenWT.isMovedToChats)
        XCTAssertEqual(model.projects.project(id: hidden.id)?.isHidden, true)
    }

    func testAConversationImportedFromAChatFolderStaysAChat() async throws {
        let fixture = try makeModel()
        let model = fixture.model
        let scratch = home.appending(path: "Library/Application Support/Claude/scratch-workspaces/a/b/scratch-1",
                                     directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let config = root.appending(path: "claude-config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let account = ProviderConnection(id: "work", name: "work@example.test", harness: .claudeCode, providerID: nil,
                                         homePath: config.path(percentEncoded: false), credentialSelector: nil)
        let conversation = ImportableConversation(
            harness: .claudeCode, providerSessionID: "44444444-2222-4333-8444-555555555555", title: "Plan the trip",
            workspaceURL: scratch, updatedAt: Date(), isOpenElsewhere: false)

        let importResult = await model.importConversation(conversation, connection: account)
        let imported = try XCTUnwrap(importResult)
        XCTAssertNil(imported.projectID)
        XCTAssertTrue(imported.additionalRoots.isEmpty)
        XCTAssertTrue(model.projects.projects.isEmpty, "Importing a chat makes no project")
        XCTAssertEqual(model.projects.chats(sessions: model.store.sessions).map(\.id), [imported.id])
        let resumed = await fixture.adapter.resumed
        XCTAssertEqual(resumed, [])
        XCTAssertEqual(imported.providerSessionID, conversation.providerSessionID)
    }

    func testTheNewTaskScreenOffersAChatAsItsDestination() throws {
        let suite = testDefaultsSuite("ChatPlacement")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        runtimes.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        let project = Project(name: "yardlet-sandbox", primaryRoot: URL(filePath: "/tmp/chat-placement-sandbox"))
        let draft = NewTaskDraft()
        draft.harness = .claudeCode
        draft.text = "Plan the weekend trip"
        draft.chooseChat()

        let directory = try WindowlessRender.directory("sidebar-qa")
        var lightElements: [WindowlessRender.AccessibilityElement] = []
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(
                NewTaskHome(recentSessions: [], projects: [project], draft: draft, runtimeSelections: runtimes,
                            onSelectSession: { _ in }, onShowHarnesses: {},
                            onCreate: { _ in nil })
                    .environment(\.colorScheme, appearance.colorScheme)
                    .frame(width: 860, height: 300, alignment: .top)
                    .background(ParityTheme.canvas),
                size: NSSize(width: 860, height: 300), appearance: appearance)
            host.settle()
            try WindowlessRender.writePNG(try host.capture().bitmap,
                                          to: directory.appending(path: "new-task-chat-\(appearance.suffix).png"))
            if appearance == .light { lightElements = host.accessibilityElements() }
            host.close()
        }
        XCTAssertTrue(lightElements.contains { $0.role == "AXMenuButton" && $0.value == L10n.string("Chat (no project)") },
                      "\(lightElements)")
        XCTAssertFalse(lightElements.contains { $0.label == L10n.string("Where to run") }, "No worktree for a chat")
    }

    func testCreatingATaskResolvesItsGitOriginOffTheMainThread() async throws {
        let gate = OriginGate()
        defer { gate.open() }
        let repository = root.appending(path: "repository", directoryHint: .isDirectory)
        let worktree = root.appending(path: "worktrees/fix", directoryHint: .isDirectory)
        for folder in [repository, worktree] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let repositoryPath = (repository.path(percentEncoded: false) as NSString).standardizingPath
        let worktreePath = worktree.path(percentEncoded: false)
        let fixture = try makeModel { url in
            gate.pass()
            guard url.path(percentEncoded: false) == worktreePath else { return .none }
            return WorkspaceGitOrigin(originWorkspacePath: repositoryPath, worktreeName: "fix", branch: "fix")
        }
        let project = fixture.model.projects.ensureProject(forRoot: repository, name: "Repository")
        let creation = Task {
            await fixture.model.createSession(harness: .claudeCode, workspaceURL: worktree,
                                              runtimeExecutableURL: fixture.cli, title: "Fix")
        }
        try await waitUntil(message: "The main actor keeps running while the Git origin is read") { gate.calls > 0 }
        gate.open()
        let result = await creation.value
        let created = try XCTUnwrap(result)
        XCTAssertFalse(gate.calledOnMainThread)
        XCTAssertEqual(created.projectID, project.id)
        XCTAssertEqual(created.originWorkspacePath, repositoryPath)
        XCTAssertEqual(created.worktreeName, "fix")
        XCTAssertEqual(created.branch, "fix")
    }

    private struct Fixture {
        let model: AppModel
        let adapter: ChatRecorder
        let cli: URL
    }

    private func makeModel(
        workspaceOrigin: @escaping @Sendable (URL) -> WorkspaceGitOrigin = { GitWorktreeOriginResolver.resolve(workspaceURL: $0) }
    ) throws -> Fixture {
        let cli = root.appending(path: "claude")
        try Data("#!/bin/sh\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path(percentEncoded: false))
        let adapter = ChatRecorder()
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository(), workspaceOrigin: workspaceOrigin),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
                             registry: HarnessRegistry { _, _ in adapter }, chatWorkspaceHome: home,
                             restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        model.runtimeSelections.select(cli, for: .claudeCode)
        return Fixture(model: model, adapter: adapter, cli: cli)
    }

    private actor ChatRecorder: HarnessAdapter {
        nonisolated let kind = HarnessKind.claudeCode
        private(set) var createdWorkspaces: [URL] = []
        private(set) var resumed: [String] = []
        func probeRuntime() async throws -> HarnessRuntimeDescriptor {
            HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                     capabilities: .unavailable, fingerprint: "stub")
        }
        func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
            createdWorkspaces.append(request.workspaceURL)
            return HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                        providerSessionID: UUID().uuidString, workspaceURL: request.workspaceURL)
        }
        func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws
            -> HarnessSessionHandle {
            resumed.append(providerSessionID)
            return HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                                        workspaceURL: workspaceURL)
        }
        func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
        func interrupt(_ session: HarnessSessionHandle) async throws {}
        func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle)
            async throws {}
        func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
            AsyncStream { $0.finish() }
        }
        func close(_ session: HarnessSessionHandle) async {}
    }
}

private final class OriginGate: @unchecked Sendable {
    private let lock = NSLock()
    private let opened = DispatchSemaphore(value: 0)
    private var callCount = 0
    private var sawMainThread = false

    var calls: Int { lock.withLock { callCount } }
    var calledOnMainThread: Bool { lock.withLock { sawMainThread } }

    func pass() {
        let onMain = Thread.isMainThread
        lock.withLock {
            callCount += 1
            sawMainThread = sawMainThread || onMain
        }
        guard !onMain else { return }
        opened.wait()
        opened.signal()
    }

    func open() { opened.signal() }
}
