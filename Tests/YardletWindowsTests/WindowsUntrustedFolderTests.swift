import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsUntrustedFolderTests: XCTestCase {
    private static let line = #"Ignoring 2 permissions.allow entries from .claude/settings.json: this workspace has not been trusted. Run Claude Code interactively here once and accept the trust dialog, or set projects["C:/work"].hasTrustDialogAccepted: true in C:/Users/you/.claude.json."#
    private var folder = URL(filePath: "C:/")
    private var toldNotices: ToldNotices!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "trust-\(Foundation.UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        toldNotices = ToldNotices(defaults: WindowsPreferences.open(
            in: folder, movingFrom: UserDefaults(suiteName: "empty-\(Foundation.UUID().uuidString)")!)!)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testKnowsTheLine() {
        XCTAssertTrue(ClaudeFolderTrust.skipsAllowRules(Data(Self.line.utf8)))
        for other in [
            "", "this workspace has not been trusted",
            "Ignoring 1 permissions.additionalDirectories entries from .claude/settings.json: this workspace has not been trusted.",
            "Ignoring 2 permissions.allow entries from .claude/settings.json: not valid"
        ] {
            XCTAssertFalse(ClaudeFolderTrust.skipsAllowRules(Data(other.utf8)), other)
        }
    }

    func testTheNoticeComesOnceWithTheFirstMessage() async throws {
        let task = Foundation.UUID()
        let first = try await told(task) { transport in
            await transport.printTrustLine()
            await transport.printTrustLine()
        }
        XCTAssertEqual(first, [ClaudeFolderTrust.notice()])
        let again = try await told(task) { await $0.printTrustLine() }
        XCTAssertEqual(again, [])
        let elsewhere = try await told(Foundation.UUID()) { await $0.printTrustLine() }
        XCTAssertEqual(elsewhere.count, 1)
        let trusted = try await told(Foundation.UUID()) { _ in }
        XCTAssertEqual(trusted, [])
    }

    func testAnAddedAccountIsToldWithItsOwnFolder() async throws {
        let home = #"C:\Users\you\.yardlet\accounts\work"#
        let said = try await told(Foundation.UUID(), environment: ["CLAUDE_CONFIG_DIR": home]) { await $0.printTrustLine() }
        XCTAssertEqual(said, [ClaudeFolderTrust.notice(accountFolder: home)])
        XCTAssertTrue(try XCTUnwrap(said.first?.detail).contains(home))
        XCTAssertNotEqual(said.first?.detail, ClaudeFolderTrust.notice().detail)
    }

    func testASideChatSaysNothing() async throws {
        let said = try await told(Foundation.UUID(), keepsNoHistory: true) { await $0.printTrustLine() }
        XCTAssertEqual(said, [])
    }

    func testTheConversationDrawsItAsANoticeAboveTheWork() throws {
        var builder = TranscriptBuilder()
        builder.appendUser("Build it")
        builder.apply(.activityCompleted(ClaudeFolderTrust.notice()))
        builder.apply(.assistantMessageCompleted("Done."))
        builder.apply(.turnCompleted)
        let turns = TranscriptConversationProjection.presentation(
            from: builder.entries, harness: .claudeCode, status: .ready, latestTurnIsComplete: true).turns
        let turn = try XCTUnwrap(turns.first)
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turn.work, [])
        XCTAssertEqual(turn.answers.count, 1)
        guard case let .notice(notice)? = turn.notices.first?.kind else { return XCTFail("No notice") }
        XCTAssertEqual(notice.message, ClaudeFolderTrust.notice().title)
        XCTAssertEqual(notice.details, ClaudeFolderTrust.notice().detail)
        let remote = RemoteConversationProjection.turn(turn, harness: .claudeCode, workspaceURL: nil)
        XCTAssertTrue(remote.items.contains { $0.kind == .notice && $0.text == notice.message })
    }

    func testErrorLinesAreReadWhileTheProgramRunsAndItsLastWordsStay() async throws {
        let script = folder.appending(path: "talk.cmd")
        let long = String(repeating: "x", count: 6_000)
        try Data("""
        @echo off\r
        echo first>&2\r
        echo \(long)>&2\r
        echo last>&2\r
        set /p answer=\r
        exit /b 3\r

        """.utf8).write(to: script)
        let lines = Lines()
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: URL(filePath: #"C:\Windows\System32\cmd.exe"#),
                  arguments: ["/d", "/c", PathRules.current.nativePath(of: script)]),
            stderrLimit: 64, errorLineLimit: 100, onErrorLine: { lines.add($0) })
        defer { channel.stop() }
        let deadline = ContinuousClock.now + .seconds(20)
        while lines.all.count < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(channel.isRunning)
        XCTAssertEqual(lines.all.map { $0.trimmingCharacters(in: .whitespaces) }, ["first", String(long.prefix(101)), "last"])
        try channel.write(Data("go\r\n".utf8))
        var end: LineDelimitedProcessChannel.Event?
        for await event in channel.events { end = event }
        guard case let .exited(code, words)? = end else { return XCTFail("No end") }
        XCTAssertEqual(code, 3)
        XCTAssertTrue(words.hasSuffix("last"))
        XCTAssertTrue(channel.lastWords.contains("last"))
    }

    private func told(_ task: UUID, keepsNoHistory: Bool = false, environment: [String: String] = [:],
                      _ prints: (TalkingClaude) async -> Void) async throws -> [HarnessActivity] {
        let transport = TalkingClaude()
        let adapter = ClaudeAdapter(executableURL: URL(filePath: "C:/claude.exe"), environmentOverrides: environment,
                                    transportFactory: { _ in transport }, toldNotices: toldNotices)
        if keepsNoHistory {
            let kept = await adapter.keepNoHistory(for: task)
            XCTAssertTrue(kept)
        }
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: task, workspaceURL: URL(filePath: "C:/work"), initialPrompt: nil))
        let stream = await adapter.events(for: handle)
        let activities = Task {
            var said: [HarnessActivity] = [], sent = false, early = false
            for await event in stream {
                if case .sessionStatusChanged(.running) = event.payload { sent = true }
                guard case let .activityCompleted(activity) = event.payload else { continue }
                said.append(activity)
                if !sent { early = true }
            }
            XCTAssertFalse(early, "The notice belongs to the person's turn")
            return said
        }
        await prints(transport)
        try await adapter.send("Build it", to: handle)
        await transport.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s"}"#)
        let deadline = ContinuousClock.now + .seconds(20)
        while (try? await adapter.requireReadyForRewind(in: handle)) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await adapter.close(handle)
        return await activities.value
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func add(_ line: Data) { lock.withLock { lines.append(String(decoding: line, as: UTF8.self)) } }
}

private actor TalkingClaude: ClaudeTransport {
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation

    init() { (stream, continuation) = AsyncStream.makeStream(of: ClaudeRawFrame.self) }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}
    func request(_ value: JSONValue, id: String) async throws -> JSONValue { .object([:]) }
    func send(_ value: JSONValue) async throws {}
    func messages() async -> AsyncStream<ClaudeRawFrame> { stream }
    func stop() async { continuation.finish() }

    func printTrustLine() { continuation.yield(ClaudeFolderTrust.frame(Data())) }

    func emit(_ frame: String) {
        let data = Data(frame.utf8)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        continuation.yield(ClaudeRawFrame(value: value, data: data))
    }
}
