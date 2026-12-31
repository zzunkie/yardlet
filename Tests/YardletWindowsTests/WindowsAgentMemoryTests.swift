import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAgentMemoryTests: XCTestCase {
    private var root = URL(filePath: "/")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "hermes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/alpha"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var files: HermesMemoryFiles { HermesMemoryFiles(folders: HermesProfileFolders(root: root)) }

    func testAnEditNeverReplacesWhatTheAgentWroteMeanwhile() throws {
        let first = try files.write(.soul, text: "One", replacing: HermesMemoryFiles.absent, profile: "alpha")
        let draft = PersonalAgentMemoryDraft(text: "One, edited", base: first)
        XCTAssertNil(draft.problem(beside: first))
        let second = try files.write(.soul, text: "Two", replacing: first.revision, profile: "alpha")
        XCTAssertEqual(draft.problem(beside: second), .memoryChanged)
        XCTAssertThrowsError(try files.write(draft.base.kind, text: draft.text, replacing: draft.base.revision, profile: "alpha")) {
            XCTAssertEqual($0 as? PersonalAgentFailure, .memoryChanged)
        }
        XCTAssertEqual(try files.read(.soul, profile: "alpha").text, "Two")
        var unreadable = PersonalAgentMemoryFile(kind: .soul, text: "", revision: "")
        unreadable.failure = .memoryRefused
        XCTAssertNil(draft.problem(beside: unreadable))
    }

    func testAFileSavedByNotepadHasNoMarkInItsTextAndKeepsItOnDisk() throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        let url = root.appending(path: "profiles/alpha/SOUL.md")
        try (mark + Data("차분하게\r\n".utf8)).write(to: url)
        let read = try files.read(.soul, profile: "alpha")
        XCTAssertEqual(Array(read.text.unicodeScalars), Array("차분하게\r\n".unicodeScalars))
        let saved = try files.write(.soul, text: "짧게\r\n", replacing: read.revision, profile: "alpha")
        XCTAssertEqual(try Data(contentsOf: url), mark + Data("짧게\r\n".utf8))
        XCTAssertEqual(try files.read(.soul, profile: "alpha"), saved)
    }

    private actor MemoryAgent: PersonalAgentClient {
        static let agent = PersonalAgent(id: PersonalAgentIdentity(accountID: "a", userID: "local", agentID: "alpha",
                                                                   roomID: "alpha", provider: .hermes),
                                         name: "Alpha", rootThreadID: nil, isPaused: false, isPrimary: true)
        private(set) var file = PersonalAgentMemoryFile(kind: .soul, text: "One", revision: "r1")
        private(set) var sent: [String] = []
        private var isAway = false

        func leave(_ isAway: Bool) { self.isAway = isAway }

        func agents() async throws -> [PersonalAgent] { [Self.agent] }
        func memoryFiles(for agent: PersonalAgent) async throws -> [PersonalAgentMemoryFile] {
            guard !isAway else { throw PersonalAgentFailure.unavailable }
            return [file]
        }
        func saveMemoryFile(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
                            for agent: PersonalAgent) async throws -> PersonalAgentMemoryFile {
            guard revision == file.revision else { throw PersonalAgentFailure.memoryChanged }
            file = PersonalAgentMemoryFile(kind: kind, text: text, revision: revision + "+")
            return file
        }

        func messages(for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
            throw PersonalAgentFailure.unavailable
        }
        func updates(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentUpdate> { AsyncStream { $0.finish() } }
        func send(_ submission: PersonalAgentSubmission, to agent: PersonalAgent) async throws -> PersonalAgentMessage {
            sent.append(submission.text)
            throw PersonalAgentFailure.unavailable
        }
        func upload(_ file: PersonalAgentPreparedFile, to agent: PersonalAgent) async throws -> PersonalAgentUploadedFile {
            throw PersonalAgentFailure.unavailable
        }
        func download(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
            throw PersonalAgentFailure.unavailable
        }
        func avatar(for agent: PersonalAgent) async throws -> Data { throw PersonalAgentFailure.unavailable }
        func pet(_ id: String, for agent: PersonalAgent) async throws -> PersonalAgentPet? { nil }
        func spriteSheet(_ pet: PersonalAgentPet, for agent: PersonalAgent) async throws -> Data {
            throw PersonalAgentFailure.unavailable
        }
        func activity(for agent: PersonalAgent, cursor: String?) async throws -> PersonalAgentActivityPage {
            throw PersonalAgentFailure.unavailable
        }
        func schedules(for agent: PersonalAgent) async throws -> [PersonalAgentSchedule] { [] }
        func computers(for agent: PersonalAgent) async throws -> [PersonalAgentComputer] { [] }
        func activityThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
            throw PersonalAgentFailure.unavailable
        }
        func activityTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
            throw PersonalAgentFailure.unavailable
        }
        func activityItems(_ threadID: String, turnID: String, cursor: String?,
                           for agent: PersonalAgent) async throws -> CodexItemPage { throw PersonalAgentFailure.unavailable }
        func stop() async {}
    }

    @MainActor
    func testAMessageGoesWithTheWordsOfItsPress() async throws {
        let agents = MemoryAgent(), center = PersonalAgentCenter()
        await center.connect(sourceKey: "pc", providers: [.hermes { agents }])
        await center.select(MemoryAgent.agent.id)
        let draft = try XCTUnwrap(center.conversation?.draft)
        draft.editor.text = "Here is the plan. And ano"
        await center.send(saying: "Here is the plan.")
        let sent = await agents.sent
        XCTAssertEqual(sent, ["Here is the plan."])
        XCTAssertEqual(draft.editor.text, "Here is the plan. And ano")
        XCTAssertNotNil(draft.failure)
        let pending = try XCTUnwrap(draft.pending)
        draft.editor.text = "Here is the plan. And another"
        draft.accepted(pending.requestID)
        XCTAssertEqual(draft.editor.text, "And another", "only what was sent leaves the box")
    }

    @MainActor
    func testAMessagePendingOverARestartLeavesTheBoxWhenItArrives() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "agent-\(Foundation.UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let before = PersonalAgentDraft(file: file)
        before.editor.text = "Here is the plan."
        let sent = try XCTUnwrap(before.prepare())
        before.editor.text = "Here is the plan. And another"
        let after = PersonalAgentDraft(file: file)
        XCTAssertEqual(after.pending, sent)
        after.accepted(sent.requestID)
        XCTAssertEqual(after.editor.text, "And another")
    }

    @MainActor
    func testAFileSavedWhileTheMemoryCouldNotBeReadIsShownAsSaved() async throws {
        let agents = MemoryAgent(), center = PersonalAgentCenter()
        func waits(_ isThere: @MainActor () -> Bool) async throws {
            for _ in 0..<3_000 where !isThere() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(isThere())
        }
        await center.connect(sourceKey: "pc", providers: [.hermes { agents }])
        await center.select(MemoryAgent.agent.id)
        try await waits { center.details?.memory.value != nil }
        let base = try XCTUnwrap(center.details?.memory.value?.first)
        await agents.leave(true)
        center.refreshDetails()
        try await waits { if case .failed? = center.details?.memory { true } else { false } }
        await agents.leave(false)
        let isSaved = await center.saveMemoryFile(base, text: "Two")
        XCTAssertTrue(isSaved)
        XCTAssertEqual(center.details?.memory.value?.map(\.text), ["Two"])
        XCTAssertEqual(center.details?.memoryFailures, [:])

        await agents.leave(true)
        center.refreshDetails()
        try await waits { if case .failed? = center.details?.memory { true } else { false } }
        let next = await agents.file
        let isSavedAgain = await center.saveMemoryFile(next, text: "Three")
        XCTAssertTrue(isSavedAgain, "the words are with the agent, though they can't be shown")
        let kept = await agents.file.text
        XCTAssertEqual(kept, "Three")
    }

    @MainActor
    func testEachWindowKeepsItsOwnDraftAndAClosedOneLeavesItsDraftBehind() {
        final class Window {}
        let drafts = AgentMemoryDrafts()
        let key = AgentMemoryDrafts.Key(agent: PersonalAgentIdentity(accountID: "a", userID: "local", agentID: "alpha",
                                                                     roomID: "alpha", provider: .hermes), kind: .soul)
        let base = PersonalAgentMemoryFile(kind: .soul, text: "One", revision: "r1")
        let here = PersonalAgentMemoryDraft(text: "Here", base: base), there = PersonalAgentMemoryDraft(text: "There", base: base)
        let left = Window()
        var right: Window? = Window()
        drafts.keep(here, insteadOf: nil, at: key, for: left)
        if let right { drafts.keep(there, insteadOf: nil, at: key, for: right) }
        XCTAssertEqual(drafts.take(key, for: left), here)
        XCTAssertEqual(right.flatMap { drafts.take(key, for: $0) }, there)
        drafts.keep(nil, insteadOf: there, at: key, for: left)
        XCTAssertEqual(drafts.take(key, for: left), here)
        drafts.keep(nil, insteadOf: here, at: key, for: left)
        XCTAssertNil(drafts.take(key, for: left))
        right = nil
        XCTAssertEqual(drafts.take(key, for: left), there)
    }
}
