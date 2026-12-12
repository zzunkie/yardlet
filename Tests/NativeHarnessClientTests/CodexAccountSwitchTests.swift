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
