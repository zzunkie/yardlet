import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class CodexAccountSwitchTests: XCTestCase {
    private let thread = UUID().uuidString.lowercased()
    private var rolloutName: String { "rollout-2026-01-02T03-04-05-\(thread).jsonl" }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func file(in home: URL, archived: Bool = false, compressed: Bool = false) throws -> URL {
        let folder = home.appending(path: archived ? "archived_sessions" : "sessions/2026/01/02")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: rolloutName + (compressed ? ".zst" : ""))
    }

    func testRoundTripReplacesTheOldFileAndRemovesOnlyStaleCopiesOfThatID() throws {
        let a = try folder(), b = try folder()
        let original = try file(in: a, archived: true, compressed: true)
        let packed = Data([0x28, 0xb5, 0x2f, 0xfd, 0, 1])
        try packed.write(to: original)
        let copy = try file(in: b, compressed: true)
        let other = copy.deletingLastPathComponent().appending(path: rolloutName.replacingOccurrences(of: thread, with: UUID().uuidString))
        try Data("unrelated".utf8).write(to: other)
        try CodexAccountRollout.copy(threadID: thread, from: a, to: b)
        XCTAssertEqual(try Data(contentsOf: copy), packed)
        XCTAssertEqual(try Data(contentsOf: original), packed)
        try FileManager.default.removeItem(at: copy)
        let latest = Data("{\"encrypted_content\":\"unchanged\"}\n".utf8)
        let plain = try file(in: b)
        try latest.write(to: plain)
        let old = try file(in: a)
        try Data("earlier".utf8).write(to: old)
        let reader = try FileHandle(forReadingFrom: old)
        defer { try? reader.close() }
        try CodexAccountRollout.copy(threadID: thread, from: b, to: a)
        XCTAssertEqual(try reader.readToEnd(), Data("earlier".utf8))
        XCTAssertEqual(try Data(contentsOf: old), latest)
        XCTAssertEqual(try Data(contentsOf: plain), latest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertEqual(try Data(contentsOf: other), Data("unrelated".utf8))
    }

    func testForeignWriterLinksAndAmbiguousSourcesDoNotReplaceTheDestination() throws {
        let a = try folder(), b = try folder()
        let original = try file(in: a), target = try file(in: b)
        let held = Data("keep".utf8)
        try held.write(to: target)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: target)
        XCTAssertThrowsError(try CodexAccountRollout.copy(threadID: thread, from: a, to: b))
        try FileManager.default.removeItem(at: original)
        try Data("new".utf8).write(to: original)
        let duplicate = try file(in: a, compressed: true)
        try held.write(to: duplicate)
        XCTAssertThrowsError(try CodexAccountRollout.copy(threadID: thread, from: a, to: b))
        try FileManager.default.removeItem(at: duplicate)
        let locks = b.appending(path: "thread-writer-locks")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let lock = locks.appending(path: "\(thread).lock")
        try Data().write(to: lock)
        let writer = try FileHandle(forWritingTo: lock)
        defer { try? writer.close() }
        XCTAssertEqual(flock(writer.fileDescriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try CodexAccountRollout.copy(threadID: thread, from: a, to: b))
        XCTAssertEqual(try Data(contentsOf: target), held)
        let linked = try folder()
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "sessions"),
            withDestinationURL: b.appending(path: "sessions"))
        XCTAssertThrowsError(try CodexAccountRollout.copy(threadID: thread, from: a, to: linked))
        XCTAssertEqual(try Data(contentsOf: target), held)
    }

    private struct Fixture {
        let model: AppModel
        let session: SessionRecord
        let target: ProviderConnection
        let a: URL
        let b: URL
        let transport: FakeCodexTransport
    }

    private func fixture(resumeID: String? = nil, exhaustedSavedLogin: Bool = false) throws -> Fixture {
        let a = try folder(), b = try folder(), root = try folder()
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\necho 'codex-cli 0.177.1'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let accounts = ProviderConnectionStore()
        accounts.usesFixtureSnapshots = true
        let target = try accounts.add(name: "Work", harness: .codex, home: b)
        let session = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Review the migration", status: .completed, providerSessionID: thread,
            connection: exhaustedSavedLogin ? target : nil, additionalRoots: [try folder().nativePath])
        func snapshot(_ label: String, used: Double) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex", state: .signedIn,
                accountLabel: label, accountPlan: "Pro", detail: "", credentialOwner: "Codex", checkedAt: Date(),
                usage: [.init(id: "session", label: "5 hours", usedFraction: used, detail: "",
                              resetsAt: Date().addingTimeInterval(3600), evidence: .exactQuota)],
                canLogin: false, canLogout: true)
        }
        accounts.publishDefaults([snapshot("personal@example.test", used: exhaustedSavedLogin ? 0.15 : 1)])
        accounts.publish(snapshot("work@example.test", used: exhaustedSavedLogin ? 1 : 0.15), for: target)
        let manager = CodexEnvironmentManager(paths: .init(nativeHomeURL: a, yardletRootURL: root))
        let initReply = JSONValue.object(["platformOs": .string("macos")])
        let resume = JSONValue.object(["thread": .object(["id": .string(resumeID ?? thread), "turns": .array([])])])
        let transport = FakeCodexTransport(responses: [
            "initialize": [initReply, initReply], "thread/resume": [resume, resume],
            "thread/unsubscribe": [.object(["status": .string("unsubscribed")])],
            "turn/start": [.object(["turn": .object(["id": .string("continued")])])]
        ])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("CodexSwitch")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in CodexAdapter(executableURL: executable, transport: transport) },
            connections: accounts, codexEnvironmentManager: manager,
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults, transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            restoresIndexOnLaunch: false)
        model.runtimeSelections.select(executable, for: .codex)
        addTeardownBlock { await model.shutdown() }
        return Fixture(model: model, session: session, target: target, a: a, b: b, transport: transport)
    }

    func testExistingThreadResumesUnderEachLoginWithoutStartingANewConversation() async throws {
        let f = try fixture()
        let source = try file(in: f.a)
        try Data("first".utf8).write(to: source)
        let model = f.model
        let draft = model.composerDrafts.tasks.draft(for: f.session.id)
        draft.text = "Keep this"
        XCTAssertTrue(TaskAccountSwitch.supports(.codex))
        XCTAssertTrue(TaskAccountSwitch.allows(f.target, for: f.session, defaultHome: f.a))
        XCTAssertFalse(TaskAccountSwitch.allows(f.target, for: f.session, defaultHome: f.b))
        XCTAssertFalse(TaskAccountSwitch.sharesConversations(f.target, nil, harness: .codex))
        XCTAssertFalse(model.canMoveAutomatically(f.session))
        await model.chooseAccount(f.target, for: f.session)
        let current = try XCTUnwrap(model.store.sessions.first)
        XCTAssertEqual(current.connection, f.target, model.errorBySessionID[current.id] ?? "")
        XCTAssertEqual(current.providerSessionID, thread)
        XCTAssertEqual(current.id, f.session.id)
        let choices = AccountListProjection.choices(.switchTask(current), store: model.connections)
        let native = try XCTUnwrap(choices.first { $0.connection == nil })
        XCTAssertTrue(AccountListProjection.canChoose(native, mode: .switchTask(current)))
        let latest = Data("second".utf8)
        try latest.write(to: file(in: f.b))
        await model.chooseAccount(try XCTUnwrap(native.switchTarget), for: current)
        XCTAssertEqual(model.store.sessions.count, 1)
        XCTAssertNil(model.store.sessions.first?.connection, model.errorBySessionID[current.id] ?? "")
        XCTAssertEqual(model.attachedRuntime(for: current.id)?.handle.providerSessionID, thread)
        XCTAssertEqual(try Data(contentsOf: source), latest)
        XCTAssertEqual(draft.text, "Keep this")
        let requests = await f.transport.requests
        let resumes = requests.filter { $0.method == "thread/resume" }
        XCTAssertEqual(resumes.count, 2)
        for request in resumes {
            XCTAssertEqual(request.params["threadId"]?.stringValue, thread)
            XCTAssertNil(request.params["path"])
            XCTAssertNil(request.params["history"])
            XCTAssertEqual(request.params["initialTurnsPage"]?["limit"], .integer(3))
            XCTAssertEqual(request.params["excludeTurns"], .bool(true))
            XCTAssertEqual(request.params["permissions"], .string(":workspace"))
            XCTAssertEqual(request.params["approvalPolicy"], .string("on-request"))
            let cwd = try XCTUnwrap(request.params["cwd"]?.stringValue)
            XCTAssertTrue(Project.isSamePath(URL(filePath: cwd), f.session.workspaceURL))
            let roots = try XCTUnwrap(request.params["runtimeWorkspaceRoots"]?.arrayValue)
            XCTAssertEqual(roots.compactMap { $0.stringValue.map { URL(filePath: $0).nativePath } },
                           [f.session.workspaceURL.nativePath] + f.session.additionalRoots)
        }
        XCTAssertFalse(requests.contains { ["thread/start", "turn/start"].contains($0.method) })
        XCTAssertTrue(requests.contains { $0.method == "thread/unsubscribe" })
    }

    func testExhaustedSavedLoginOffersTheDefaultAndKeepsTheDraftUntilReviewed() async throws {
        let f = try fixture(exhaustedSavedLogin: true)
        try Data("first".utf8).write(to: file(in: f.b))
        let draft = f.model.composerDrafts.tasks.draft(for: f.session.id)
        draft.text = "Review before sending"
        XCTAssertNil(f.model.sendDraft(of: f.session))
        XCTAssertEqual(draft.blockedAction, .automatic)
        let limit = try XCTUnwrap(f.model.planLimit(for: f.session, action: draft.blockedAction))
        XCTAssertEqual(limit.accountID, f.target.id)
        let alternative = try XCTUnwrap(f.model.alternativeAccount(for: f.session))
        XCTAssertEqual(alternative, TaskAccountSwitch.defaultCodex)
        var actions = ComposerActions()
        actions.planLimit = { f.model.planLimit(for: f.session, action: $0) }
        actions.switchAccount = {
            guard let choice = f.model.alternativeAccount(for: f.session) else { return nil }
            return { Task { await f.model.chooseAccount(choice, for: f.session) } }
        }
        actions.sendOnce = { _, _ in XCTFail("Switching must keep the draft") }
        let directory = try WindowlessRender.directory("codex-account-qa")
        for appearance in WindowlessRender.Appearance.allCases {
            let view = PromptComposer(harness: .codex, composerDraft: draft, isRunning: false, actions: actions)
                .padding(12).frame(width: 660).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
            let host = WindowlessRender.Host(view, size: NSSize(width: 660, height: 270), appearance: appearance)
            defer { host.close() }
            host.settle()
            let label = L10n.string("Switch account")
            XCTAssertTrue(host.accessibilityElements().contains { $0.label == label })
            try WindowlessRender.writePNG(host.capture().bitmap,
                to: directory.appending(path: "limit-\(appearance.suffix).png"))
            if appearance == WindowlessRender.Appearance.allCases.last {
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: label))
                try await waitUntil { f.model.isAttached(f.session.id) }
            }
        }
        let current = try XCTUnwrap(f.model.store.sessions.first)
        XCTAssertNil(current.connection)
        XCTAssertNil(f.model.planLimit(for: current))
        XCTAssertEqual(draft.text, "Review before sending")
        let methods = await f.transport.requestMethods
        XCTAssertFalse(methods.contains("turn/start"))
    }

    func testPaymentRecoveryCanSwitchToTheSignedInDefault() async throws {
        let f = try fixture(exhaustedSavedLogin: true)
        try Data("first".utf8).write(to: file(in: f.b))
        await f.model.continuations.continueWithAccount(TaskAccountSwitch.defaultCodex, for: f.session,
                                                       afterPaymentRefusal: true)
        XCTAssertNil(f.model.store.sessions.first?.connection)
        let turns = await f.transport.requests.filter { $0.method == "turn/start" }
        XCTAssertEqual(turns.map { $0.params["threadId"]?.stringValue }, [thread])
    }

    func testFailedTransferKeepsTheOtherTasksSharedServer() async throws {
        let otherID = UUID().uuidString.lowercased()
        let f = try fixture(resumeID: otherID)
        let other = try await f.model.store.createSession(harness: .codex, workspaceURL: f.session.workspaceURL,
            runtimeExecutableURL: f.session.runtimeExecutableURL, title: "Other task",
            providerSessionID: otherID, connection: f.target)
        try await f.model.attach(other, resumesExistingSession: true)
        let before = try XCTUnwrap(f.model.attachedRuntime(for: other.id))
        try Data("original".utf8).write(to: file(in: f.a))
        await f.model.switchAccount(to: f.target, for: f.session)
        XCTAssertNotNil(f.model.matchingSession(f.session))
        XCTAssertNotNil(f.model.errorBySessionID[f.session.id])
        let after = await f.model.registryAdapter(for: other)
        XCTAssertTrue(before.adapter as AnyObject === after as AnyObject)
        XCTAssertEqual(f.model.attachedRuntime(for: other.id)?.handle.providerSessionID, otherID)
        let methods = await f.transport.requestMethods
        XCTAssertFalse(methods.contains("thread/unsubscribe"))
    }

    func testMissingSourceAndInvalidResumeKeepTheOriginalBinding() async throws {
        let f = try fixture(resumeID: UUID().uuidString)
        await f.model.switchAccount(to: f.target, for: f.session)
        XCTAssertNotNil(f.model.errorBySessionID[f.session.id])
        XCTAssertNotNil(f.model.matchingSession(f.session))
        let before = await f.transport.requestMethods
        XCTAssertTrue(before.isEmpty)
        try Data("original".utf8).write(to: file(in: f.a))
        await f.model.switchAccount(to: f.target, for: f.session)
        XCTAssertNotNil(f.model.matchingSession(f.session))
        XCTAssertNotNil(f.model.errorBySessionID[f.session.id])
        let methods = await f.transport.requestMethods
        XCTAssertTrue(methods.contains("thread/resume"))
    }

    func testSignedOutUnconfirmedAndPaymentBlockedLoginsNeverReceiveTheRollout() async throws {
        let f = try fixture()
        try Data("original".utf8).write(to: file(in: f.a))
        let target = try file(in: f.b)
        for state in [AccountAuthState.unknown, .signedOut, .paymentRequired] {
            f.model.connections.publish(HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: nil,
                state: state, accountLabel: "work@example.test", detail: "", credentialOwner: "Codex", checkedAt: Date(),
                usage: [], canLogin: false, canLogout: false), for: f.target)
            await f.model.switchAccount(to: f.target, for: f.session)
            XCTAssertNotNil(f.model.matchingSession(f.session))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
        let methods = await f.transport.requestMethods
        XCTAssertTrue(methods.isEmpty)
    }

    func testQueuedInputWaitsForTheChosenAccountsResume() async throws {
        let f = try fixture()
        try Data("first".utf8).write(to: file(in: f.a))
        try await f.model.store.updateSession(id: f.session.id, status: .running)
        await f.model.chooseAccount(f.target, for: f.session)
        XCTAssertNotNil(f.model.planLimit(for: f.session, action: .steer))
        XCTAssertNil(f.model.planLimit(for: f.session, action: .automatic))
        let draft = f.model.composerDrafts.tasks.draft(for: f.session.id)
        draft.text = "After the switch"
        let send = try XCTUnwrap(f.model.sendDraft(of: f.session))
        await send.value
        XCTAssertNil(draft.blockedAction)
        XCTAssertEqual(f.model.followUps.queue(for: f.session.id).map(\.draft.text), ["After the switch"])
        try await f.model.store.updateSession(id: f.session.id, status: .ready)
        f.model.continuations.switchAccountAfterTurn(f.session.id)
        try await waitUntil { f.model.followUps.queue(for: f.session.id).isEmpty }
        XCTAssertEqual(f.model.store.sessions.first?.connection, f.target)
        let methods = await f.transport.requestMethods
        XCTAssertEqual(methods.filter { $0.hasPrefix("turn/") || $0 == "thread/resume" }, ["thread/resume", "turn/start"])
    }

    func testPendingChoiceCanBeCancelledAndTheLimitCardContinuesOnTheSameThread() async throws {
        let f = try fixture()
        try Data("first".utf8).write(to: file(in: f.a))
        try await f.model.store.updateSession(id: f.session.id, status: .running)
        await f.model.chooseAccount(f.target, for: f.session)
        XCTAssertEqual(f.model.accountSwitchesAfterTurn[f.session.id], f.target)
        await f.model.chooseAccount(TaskAccountSwitch.defaultCodex, for: f.session)
        XCTAssertNil(f.model.accountSwitchesAfterTurn[f.session.id])
        try await f.model.store.updateSession(id: f.session.id, status: .failed)
        let notices = try XCTUnwrap(f.model.providerNotices(for: try XCTUnwrap(f.model.store.sessions.first)))
        XCTAssertEqual(notices.accounts()?.others, [f.target])
        XCTAssertNil(notices.setAutoContinue, "Codex does not continue on its own once the limit resets")
        notices.continueWithAccount(f.target)
        try await waitUntil { await f.transport.requestMethods.contains("turn/start") }
        let turns = await f.transport.requests.filter { $0.method == "turn/start" }
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns.first?.params["threadId"]?.stringValue, thread)
        XCTAssertEqual(f.model.store.sessions.first?.connection, f.target)
    }
}

extension CodexAccountSwitchTests {
    func testCodexAccountSheetAndRailMenu() async throws {
        let f = try fixture()
        let store = f.model.connections
        let runtimes = f.model.runtimeSelections
        let directory = try WindowlessRender.directory("codex-account-qa")
        let size = NSSize(width: 660, height: 300)
        for capture in try WindowlessRender.hostedInBothAppearances("sheet", in: directory, size: size, content: { appearance in
            TaskAccountSelectionView(session: f.session, store: store, runtimeSelections: runtimes, onSelect: { _ in })
                .frame(width: size.width, height: size.height).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
        let picker = SessionRailAccountMenu.local(session: f.session, store: store, runtimes: runtimes, choose: { _ in }, manage: {})
        let menu = NSHostingMenu(rootView: SessionRailAccountMenuItems(menu: picker, currentName: "personal@example.test"))
        menu.update()
        XCTAssertTrue(try XCTUnwrap(menu.item(withTitle: "work@example.test")).isEnabled)
        let lines = MenuLine.lines(menu.items)
        for appearance in WindowlessRender.Appearance.allCases {
            let panel = MenuPanel(lines: lines, width: nil).fixedSize().padding(16)
                .background(ParityTheme.canvas).environment(\.colorScheme, appearance.colorScheme)
            try WindowlessRender.writePNG(try WindowlessRender.image(panel),
                to: directory.appending(path: "menu-\(appearance.suffix).png"))
        }
    }
}

extension CodexAccountSwitchTests {
    private struct MoveFixture {
        let model: AppModel
        let repository: InMemorySessionRepository
        let home: URL
        let source: ProviderConnection
        let team: ProviderConnection
        let defaults: UserDefaults
        let executable: URL
        let root: URL
    }

    private func reading(_ label: String, state: AccountAuthState = .signedIn) -> HarnessAccountSnapshot {
        HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex", state: state,
            accountLabel: label, accountPlan: "Pro", detail: "", credentialOwner: "Codex", checkedAt: Date(),
            usage: [], canLogin: false, canLogout: true)
    }

    private func accounts(_ root: URL, _ defaults: UserDefaults) -> ProviderConnectionStore {
        let store = ProviderConnectionStore(fileURL: root.appending(path: "provider-connections.json"),
            snapshotCacheURL: root.appending(path: "account-snapshots.json"), defaults: defaults)
        store.usesFixtureSnapshots = true
        return store
    }

    private func moveFixture(_ tasks: (ProviderConnection, URL, URL) -> [SessionRecord],
                             archived: (SessionRecord) -> Bool? = { _ in nil }) async throws -> MoveFixture {
        let native = try folder(), root = try folder()
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\necho 'codex-cli 0.177.1'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("CodexMove")))
        let store = accounts(root, defaults)
        let source = try store.add(name: "Spare", harness: .codex, home: try folder())
        let team = try store.add(name: "Team", harness: .codex, home: try folder())
        store.publishDefaults([reading("personal@example.test")])
        store.publish(reading("spare@example.test"), for: source)
        store.publish(reading("team@example.test"), for: team)
        let records = tasks(source, root, executable)
        let repository = InMemorySessionRepository(sessions: records)
        for record in records {
            if let providerArchived = archived(record) { try await repository.archive(id: record.id, providerArchived: providerArchived) }
        }
        let model = try await launch(store, repository: repository, native: native, root: root, executable: executable,
                                     defaults: defaults)
        return MoveFixture(model: model, repository: repository, home: native, source: source, team: team,
                           defaults: defaults, executable: executable, root: root)
    }

    private func launch(_ store: ProviderConnectionStore, repository: InMemorySessionRepository, native: URL, root: URL,
                        executable: URL, defaults: UserDefaults) async throws -> AppModel {
        let sessions = SessionStore(repository: repository)
        try await sessions.restore()
        let model = AppModel(store: sessions,
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in CodexAdapter(executableURL: executable, transport: FakeCodexTransport(responses: [:])) },
            connections: store, codexEnvironmentManager: CodexEnvironmentManager(paths: .init(nativeHomeURL: native, yardletRootURL: root)),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults, transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            restoresIndexOnLaunch: false)
        model.runtimeSelections.select(executable, for: .codex)
        addTeardownBlock { await model.shutdown() }
        return model
    }

    private func task(_ title: String, on connection: ProviderConnection?, in root: URL, _ executable: URL,
                      thread: String? = UUID().uuidString.lowercased()) -> SessionRecord {
        SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable, title: title,
                      status: .completed, providerSessionID: thread, connection: connection)
    }

    private func rollout(_ thread: String, in home: URL, archived: Bool = false) -> URL {
        let name = "rollout-2026-01-02T03-04-05-\(thread).jsonl"
        return home.appending(path: archived ? "archived_sessions/\(name)" : "sessions/2026/01/02/\(name)")
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func home(_ connection: ProviderConnection) throws -> URL { URL(filePath: try XCTUnwrap(connection.homePath)) }

    func testRemovingASavedLoginMovesEveryTaskToTheDefaultLoginWithItsConversation() async throws {
        var ids: [String: SessionRecord] = [:]
        let f = try await moveFixture({ source, root, executable in
            for (title, thread) in [("Idle", UUID().uuidString.lowercased()), ("Working", UUID().uuidString.lowercased()),
                                    ("Archived", UUID().uuidString.lowercased()), ("Empty", nil)] {
                ids[title] = self.task(title, on: source, in: root, executable, thread: thread)
            }
            return Array(ids.values)
        }, archived: { $0.title == "Archived" ? true : nil })
        let working = try XCTUnwrap(ids["Working"])
        try await f.model.store.loadArchivedSessions()
        let spare = try home(f.source)
        for (title, record) in ids where title != "Empty" {
            try write(title, to: rollout(try XCTUnwrap(record.providerSessionID), in: spare, archived: title == "Archived"))
        }
        let side = try await f.model.store.createSession(harness: .codex, workspaceURL: f.root,
            runtimeExecutableURL: f.executable, title: "Side chat",
            providerSessionID: UUID().uuidString.lowercased(), selectsSession: false, connection: f.source, isTemporary: true)
        XCTAssertEqual(f.model.accountTasks(on: f.source), AccountTaskCount(listed: 3, archived: 1, working: 0),
                       "An open side chat is not one of the account's tasks")
        let connections = f.model.connections
        XCTAssertEqual(connections.taskMoveTargets(for: f.source), [TaskAccountSwitch.defaultCodex, f.team])
        XCTAssertEqual(connections.displayName(of: TaskAccountSwitch.defaultCodex), "personal@example.test")
        connections.selection[.codex] = f.source.id
        var destination = ScheduleDestination(harness: .codex)
        destination.accountID = f.source.id
        f.model.scheduledTasks.create(ScheduledTask(name: "Nightly", prompt: "Check.",
            trigger: .daily(ScheduleTime(hour: 2, minute: 0)), destination: destination))

        f.model.taskWaitTiming.moveFallback = testWaitLimit * 2
        f.model.taskWaitTiming.moveSpacing = .zero
        try await f.model.store.updateSession(id: working.id, status: .running)
        let move = Task { await f.model.moveTasks(from: f.source, to: TaskAccountSwitch.defaultCodex) }
        try await waitUntil { connections.taskMoves[f.source.id]?.waiting == 1 }
        XCTAssertEqual(f.model.store.sessions.first { $0.id == working.id }?.connection, f.source, "A turn is not cut off")
        XCTAssertNil(connections.selection[.codex], "New tasks start on the default login")
        XCTAssertNil(connections.startConnection(f.source))
        guard case let .success(named) = f.model.requestedAccount(f.source.id, harness: .codex) else {
            return XCTFail("An agent that names the account gets the default login its tasks move to")
        }
        XCTAssertNil(named.connection)
        XCTAssertEqual(f.model.scheduledTasks.schedules.first?.destination.accountID, AccountChoice.nativeID(for: .codex))

        try await f.model.store.updateSession(id: working.id, status: .ready)
        f.model.taskMayHaveSettled(working.id)
        try await waitUntil { !connections.connections.contains(f.source) }
        await move.value
        XCTAssertNil(connections.taskMoves[f.source.id])
        XCTAssertEqual(f.model.store.sessions.first { $0.id == side.id }?.connection, f.source,
                       "The side chat keeps the folder it runs in, which the removal leaves in place")
        let moved = f.model.store.sessions + (f.model.store.archivedSessions ?? []).map(\.session)
        for record in ids.values {
            let now = try XCTUnwrap(moved.first { $0.id == record.id })
            XCTAssertNil(now.connection, record.title)
            XCTAssertEqual(now.providerSessionID, record.providerSessionID, record.title)
        }
        let saved = try await f.repository.loadArchivedSessions()
        XCTAssertEqual(saved.map(\.session.connection), [nil], "The archived task keeps its new binding")
        for (title, record) in ids where title != "Empty" {
            let copy = rollout(try XCTUnwrap(record.providerSessionID), in: f.home, archived: title == "Archived")
            XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), title)
        }
        XCTAssertEqual(f.model.scheduledTasks.schedules.first?.destination.accountID, AccountChoice.nativeID(for: .codex))
        XCTAssertNil(f.defaults.object(forKey: ProviderConnectionStore.taskMovesKey))
    }

    func testAFailedCopyKeepsTheAccountAndAnotherSavedLoginTakesTheTasksOnceItCan() async throws {
        var idle: SessionRecord?, archived: SessionRecord?
        let f = try await moveFixture({ source, root, executable in
            idle = self.task("Idle", on: source, in: root, executable)
            archived = self.task("Archived", on: source, in: root, executable)
            return [idle!, archived!]
        }, archived: { $0.title == "Archived" ? false : nil })
        let idleTask = try XCTUnwrap(idle), archivedTask = try XCTUnwrap(archived)
        try await f.model.store.loadArchivedSessions()
        let spare = try home(f.source), team = try home(f.team)
        try write("idle", to: rollout(try XCTUnwrap(idleTask.providerSessionID), in: spare))
        let connections = f.model.connections
        connections.publish(reading("team@example.test", state: .signedOut), for: f.team)
        XCTAssertFalse(connections.taskMoveTargets(for: f.source).contains(f.team))
        await f.model.moveTasks(from: f.source, to: f.team)
        XCTAssertNil(connections.taskMoves[f.source.id])
        connections.publish(reading("team@example.test"), for: f.team)
        XCTAssertTrue(connections.taskMoveTargets(for: f.source).contains(f.team))

        await f.model.moveTasks(from: f.source, to: f.team)
        XCTAssertNotNil(connections.taskMoves[f.source.id]?.failure)
        XCTAssertTrue(connections.connections.contains(f.source), "The account stays while a task could not move")
        XCTAssertEqual(f.model.store.archivedSessions?.first { $0.id == archivedTask.id }?.session.connection, f.source)
        XCTAssertEqual(f.model.store.sessions.first { $0.id == idleTask.id }?.connection, f.team)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rollout(try XCTUnwrap(idleTask.providerSessionID), in: team).path))

        let thread = try XCTUnwrap(archivedTask.providerSessionID)
        try write("archived", to: rollout(thread, in: spare))
        let open = try await f.model.store.createSession(harness: .codex, workspaceURL: f.root,
            runtimeExecutableURL: f.executable, title: "Open on Team",
            providerSessionID: thread, selectsSession: false, connection: f.team)
        try write("open", to: rollout(thread, in: team))
        await f.model.moveTasks(from: f.source, to: f.team)
        XCTAssertNotNil(connections.taskMoves[f.source.id]?.failure)
        XCTAssertEqual(try String(contentsOf: rollout(thread, in: team), encoding: .utf8), "open",
                       "A task already open on the thread there keeps its conversation")
        XCTAssertEqual(f.model.store.archivedSessions?.first { $0.id == archivedTask.id }?.session.connection, f.source)
        try await f.model.store.updateConnection(id: open.id, connection: nil)
        await f.model.moveTasks(from: f.source, to: f.team)
        XCTAssertFalse(connections.connections.contains(f.source))
        XCTAssertEqual(f.model.store.archivedSessions?.first { $0.id == archivedTask.id }?.session.connection, f.team)
        XCTAssertEqual(try String(contentsOf: rollout(thread, in: team), encoding: .utf8), "archived")
        XCTAssertEqual(try String(contentsOf: rollout(thread, in: spare), encoding: .utf8), "archived")
    }

    func testAMoveToTheDefaultLoginCutOffByAQuitGoesOnAtTheNextLaunch() async throws {
        var working: SessionRecord?
        let f = try await moveFixture({ source, root, executable in
            working = self.task("Working", on: source, in: root, executable)
            return [working!]
        })
        let task = try XCTUnwrap(working), thread = try XCTUnwrap(task.providerSessionID)
        try write("working", to: rollout(thread, in: try home(f.source)))
        f.model.taskWaitTiming.moveFallback = testWaitLimit * 2
        try await f.model.store.updateSession(id: task.id, status: .running)
        let move = Task { await f.model.moveTasks(from: f.source, to: TaskAccountSwitch.defaultCodex) }
        try await waitUntil { f.model.connections.taskMoves[f.source.id]?.waiting == 1 }
        move.cancel()
        await move.value
        await f.model.shutdown()

        let saved = try await f.repository.loadSessions()
        var ended = try XCTUnwrap(saved.first { $0.id == task.id })
        ended.status = .ready
        try await f.repository.upsert(ended)
        let relaunched = accounts(f.root, f.defaults)
        relaunched.publishDefaults([reading("personal@example.test")])
        XCTAssertTrue(relaunched.isMovingAway(f.source))
        XCTAssertEqual(relaunched.taskMoves[f.source.id]?.target, TaskAccountSwitch.defaultCodex)
        XCTAssertNil(relaunched.startConnection(f.source), "New tasks start on the default login before the move goes on")
        let second = try await launch(relaunched, repository: f.repository, native: f.home, root: f.root,
                                      executable: f.executable, defaults: f.defaults)
        second.continueAccountTaskMoves()
        try await waitUntil { !relaunched.connections.contains(f.source) }
        XCTAssertNil(second.store.sessions.first { $0.id == task.id }?.connection)
        XCTAssertEqual(try String(contentsOf: rollout(thread, in: f.home), encoding: .utf8), "working")
        XCTAssertNil(f.defaults.object(forKey: ProviderConnectionStore.taskMovesKey))
    }

    func testCodexRemovalSheetNamesTheDefaultLoginAndCopiesConversations() throws {
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        let source = try store.add(name: "Spare", harness: .codex, home: try folder())
        let team = try store.add(name: "Team", harness: .codex, home: try folder())
        store.publishDefaults([reading("personal@example.test")])
        store.publish(reading("team@example.test"), for: team)
        let request = AccountRemovalSheet.Request(connection: source,
            targets: [TaskAccountSwitch.defaultCodex, team].map { .init(connection: $0, title: store.displayName(of: $0)) },
            tasks: AccountTaskCount(listed: 3, archived: 2, working: 1), title: "spare@example.test")
        XCTAssertEqual(request.targets.map(\.title), ["personal@example.test", "Team"])
        let directory = try WindowlessRender.directory("codex-account-qa")
        let size = NSSize(width: 520, height: 330)
        for capture in try WindowlessRender.hostedInBothAppearances("removal", in: directory, size: size, content: { appearance in
            AccountRemovalSheet(request: request, onMove: { _ in }, onRemove: {}, onCancel: {})
                .frame(width: size.width, height: size.height).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }
}
