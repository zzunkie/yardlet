import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLateAnswerTests: XCTestCase {
    private struct Refusal: LocalizedError {
        var errorDescription: String? { "refused" }
    }

    @MainActor
    private final class Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var asked = 0

        func pass() async {
            asked += 1
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            for next in waiting { next.resume() }
            waiting = []
        }
    }

    private struct SlowGitHub: GitHubCLIRunning {
        let gate: Gate
        let slow: String

        func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
            let command = arguments.prefix(2).joined(separator: " ")
            if command == slow { await gate.pass() }
            let answer = switch command {
            case "pr view":
                "{\"number\":7,\"url\":\"\(arguments[2])\",\"title\":\"Tidy\",\"state\":\"OPEN\"}"
            case "repo view": #"{"mergeCommitAllowed":false,"rebaseMergeAllowed":true,"squashMergeAllowed":true}"#
            default: "error: expected 2, got 3"
            }
            return GitHubCLIOutput(status: 0, output: Data(answer.utf8), errorText: "")
        }
    }

    @MainActor
    private final class SlowFiles: WorkspaceFiles {
        let isLocal = false
        let gate = Gate()
        var refuses = false
        var isGone = false
        var isAway = false
        var picture: URL?
        var discarded: [URL] = []
        var saved: [String: String] = [:]

        func index(in workspace: URL) async throws -> WorkspaceFileIndex {
            if isAway { throw WorkspaceFileError.unreached }
            return WorkspaceFileIndex(paths: saved.keys.sorted(), isLimited: false)
        }

        func discard(_ copy: WorkspaceFileMedia) { discarded.append(copy.url) }

        func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
            if isAway { throw WorkspaceFileError.unreached }
            if let media = picture.flatMap(WorkspaceFileMedia.init) { return .media(media) }
            if isGone { throw CocoaError(.fileReadNoSuchFile) }
            let path = location.relativePath, text = saved[path] ?? "one"
            return .document(WorkspaceFileDocument(path: path, text: text, sourceDigest: text, encoding: .utf8))
        }

        func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                  in workspace: URL) async throws -> WorkspaceFileDocument {
            await gate.pass()
            if refuses || isGone { throw Refusal() }
            saved[path] = text
            return WorkspaceFileDocument(path: path, text: text, sourceDigest: text, encoding: encoding)
        }
    }

    private let folder = URL(filePath: "/work", directoryHint: .isDirectory)

    private func until(_ isTrue: () -> Bool) async {
        for _ in 0..<2_000 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue())
    }

    private func page(_ number: Int) throws -> URL {
        try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/\(number)"))
    }

    private func center(_ gate: Gate, slow: String) -> PullRequestDetailCenter {
        let center = PullRequestDetailCenter()
        center.start(GitHubPullRequestDetailClient(cli: SlowGitHub(gate: gate, slow: slow)), looking: false)
        return center
    }

    private func opened(_ host: SlowFiles) async throws -> WorkspaceFilesState {
        let state = WorkspaceFilesState(provider: host)
        state.open(.init(relativePath: "a.txt"), in: folder)
        await until { !state.isLoading }
        return state
    }

    private func readAgain(_ state: WorkspaceFilesState, settle: @escaping @MainActor () -> Void = {}) async {
        state.readAgain(in: folder, settle: settle)
        await until { !state.isLoading }
    }

    func testAFileReadAgainAfterALossStaysAsItIsUnlessItChanged() async throws {
        let host = SlowFiles(), state = try await opened(host), first = try XCTUnwrap(state.document?.id)
        state.readAgain(in: folder)
        XCTAssertEqual(state.document?.id, first, "it is shown while it is read")
        await until { !state.isLoading }
        XCTAssertEqual(state.document?.id, first)
        host.isAway = true
        await readAgain(state)
        XCTAssertEqual(state.document?.id, first, "the line went again")
        XCTAssertNil(state.fileError)

        host.isAway = false
        host.saved["a.txt"] = "two"
        await readAgain(state)
        XCTAssertEqual(state.document?.text, "two")
        XCTAssertNotEqual(state.document?.id, first)
        host.isGone = true
        await readAgain(state)
        XCTAssertNil(state.document)
        XCTAssertNotNil(state.fileError)
        host.isGone = false
        await readAgain(state)
        XCTAssertEqual(state.document?.text, "two")
        XCTAssertNil(state.fileError)
    }

    func testUnsavedEditsStayWhenAFileIsReadAgainAfterALoss() async throws {
        let host = SlowFiles(), state = try await opened(host), first = try XCTUnwrap(state.document?.id)
        host.isAway = true
        state.edit("mine")
        await readAgain(state)
        host.isAway = false
        await readAgain(state) { state.edit("mine, typed last") }
        XCTAssertEqual(state.document?.id, first)
        XCTAssertEqual(state.document?.text, "mine, typed last")
        XCTAssertNil(state.saveError)

        host.saved["a.txt"] = "theirs"
        await readAgain(state)
        XCTAssertEqual(state.document?.text, "mine, typed last")
        XCTAssertEqual(state.saveError, WorkspaceFileError.changedOnDisk.localizedDescription)
        XCTAssertEqual(state.preferences.drafts?["a.txt"]?.digest, "one", "a save still finds that the file changed")
        host.isGone = true
        await readAgain(state)
        XCTAssertEqual(state.document?.text, "mine, typed last")
        XCTAssertTrue(state.saveError?.contains(L10n.string("Your unsaved edits are kept.")) == true)
        host.isGone = false
        host.saved["a.txt"] = "one"
        await readAgain(state)
        XCTAssertTrue(state.isDirty)
        XCTAssertNil(state.saveError)

        host.saved["a.txt"] = "theirs"
        state.edit("one")
        XCTAssertFalse(state.isDirty)
        await readAgain(state) { state.edit("typed while it was read") }
        XCTAssertEqual(state.document?.text, "typed while it was read")
        XCTAssertEqual(state.saveError, WorkspaceFileError.changedOnDisk.localizedDescription)
    }

    func testASaveWhoseAnswerWasLostIsNoChangeBySomebodyElse() async throws {
        let host = SlowFiles(), state = try await opened(host)
        state.edit("mine")
        host.saved["a.txt"] = "mine"
        await readAgain(state)
        XCTAssertFalse(state.isDirty)
        XCTAssertNil(state.saveError)
        XCTAssertEqual(state.document?.text, "mine")
        XCTAssertEqual(state.document?.sourceDigest, "mine")

        state.edit("mine too")
        host.saved["a.txt"] = "mine too"
        state.open(.init(relativePath: "a.txt"), in: folder, refresh: true)
        await until { !state.isLoading }
        XCTAssertFalse(state.isDirty)
        XCTAssertNil(state.saveError)
        XCTAssertEqual(state.document?.sourceDigest, "mine too")
    }

    func testAPictureAndTheListReadAgainAfterALossStay() async throws {
        let place = FileManager.default.temporaryDirectory.appending(path: "yardlet-again-\(Foundation.UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        func copy(_ name: String, _ words: String) throws -> URL {
            let folder = place.appending(path: name, directoryHint: .isDirectory), url = folder.appending(path: "a.png")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(words.utf8).write(to: url)
            return url
        }
        let host = SlowFiles(), first = try copy("1", "picture"), second = try copy("2", "picture"), third = try copy("3", "another")
        host.picture = first
        host.saved = ["a.png": ""]
        let state = try await opened(host)
        host.picture = second
        await readAgain(state)
        XCTAssertEqual(state.media?.url, first)
        XCTAssertEqual(host.discarded, [second])
        host.picture = third
        await readAgain(state)
        XCTAssertEqual(state.media?.url, third)
        try Data(count: WorkspaceFilesState.mediaReadAgainBytes + 1).write(to: third)
        var settled = 0
        host.picture = first
        await readAgain(state) { settled += 1 }
        XCTAssertEqual(state.media?.url, third, "a film isn't fetched whole again after each loss")
        XCTAssertEqual(settled, 1)

        await state.loadIndex(in: folder)
        host.isAway = true
        await state.loadIndex(in: folder, force: true, keepsShown: true)
        XCTAssertEqual(state.index.paths, ["a.png"])
        XCTAssertNil(state.indexError)
        await state.loadIndex(in: folder, force: true)
        XCTAssertNotNil(state.indexError)
    }

    func testStopCanBePressedAgainWhenNothingEnded() async {
        let controls = TaskAgentControls(patience: .milliseconds(20)), gate = Gate()
        gate.open()
        controls.stop("a", in: "task") { await gate.pass() }
        controls.stop("a", in: "task") { await gate.pass() }
        XCTAssertEqual(controls.state(in: "task").stopping, ["a"])
        await until { controls.state(in: "task").stopping.isEmpty }
        XCTAssertEqual(gate.asked, 1)
        controls.stop("a", in: "task") { throw Refusal() }
        await until { controls.state(in: "task").errors["a"] == "refused" }
        XCTAssertTrue(controls.state(in: "task").stopping.isEmpty)
    }

    @MainActor
    private final class Merging: GitHubCLIRunning {
        let gate = Gate()
        private(set) var commands: [String] = []
        private var isMerged = false

        func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
            let command = arguments.prefix(2).joined(separator: " ")
            commands.append(command)
            if command == "pr merge" { isMerged = true }
            let state = isMerged ? "MERGED" : "OPEN"
            if command == "pr view", commands.count > 1 { await gate.pass() }
            let answer = switch command {
            case "pr view": "{\"number\":7,\"url\":\"\(arguments[2])\",\"title\":\"Tidy\",\"state\":\"\(state)\",\"headRefOid\":\"abc\"}"
            case "repo view": #"{"mergeCommitAllowed":false,"rebaseMergeAllowed":true,"squashMergeAllowed":true}"#
            default: ""
            }
            return GitHubCLIOutput(status: 0, output: Data(answer.utf8), errorText: "")
        }
    }

    func testAMergeReadsAgainAfterAReadThatIsOlder() async throws {
        let github = Merging(), center = PullRequestDetailCenter(), task = Foundation.UUID()
        center.start(GitHubPullRequestDetailClient(cli: github), looking: false)
        center.setState(.init(url: try page(7), folder: folder), for: task)
        await center.refresh(task)
        XCTAssertEqual(center.state(for: task)?.detail?.isOpen, true)
        let older = Task { await center.refresh(task) }
        await until { github.gate.asked == 1 }
        center.requestMerge(taskID: task, .merge(.squash))
        let merging = Task { await center.confirmMerge(taskID: task) }
        await until { github.commands.contains("pr merge") }
        XCTAssertEqual(center.state(for: task)?.runningAction, "merge")
        github.gate.open()
        await older.value
        await merging.value
        XCTAssertEqual(github.commands.suffix(2), ["pr merge", "pr view"])
        XCTAssertEqual(center.state(for: task)?.detail?.isOpen, false)
        XCTAssertNil(center.state(for: task)?.runningAction)
    }

    func testAForgottenPullRequestDoesNotComeBack() async throws {
        let gate = Gate(), center = center(gate, slow: "repo view"), task = Foundation.UUID()
        center.setState(.init(url: try page(7), folder: folder), for: task)
        let reading = Task { await center.refresh(task) }
        await until { gate.asked == 1 }
        center.forget(task)
        gate.open()
        await reading.value
        XCTAssertNil(center.state(for: task))
    }

    func testAnOlderPullRequestDoesNotReplaceANewerOne() async throws {
        let gate = Gate(), center = center(gate, slow: "repo view"), task = Foundation.UUID(), next = try page(8)
        center.setState(.init(url: try page(7), folder: folder), for: task)
        let reading = Task { await center.refresh(task) }
        await until { gate.asked == 1 }
        center.setState(.init(url: next, folder: folder), for: task)
        gate.open()
        await reading.value
        XCTAssertEqual(center.state(for: task)?.url, next)
        XCTAssertEqual(center.state(for: task)?.detail?.url, next)
    }

    func testAClosedLogStaysClosed() async throws {
        let gate = Gate(), center = center(gate, slow: "run view"), task = Foundation.UUID()
        let check = PullRequestDetail.Check(id: "test", name: "test", workflow: nil, bucket: .failing, state: "FAILURE",
                                            link: URL(string: "https://github.com/o/r/actions/runs/1/job/2"),
                                            startedAt: nil, completedAt: nil)
        center.setState(.init(url: try page(7), folder: folder), for: task)
        let reading = Task { await center.loadLog(taskID: task, check: check) }
        await until { gate.asked == 1 }
        center.closeLog(taskID: task, check: check)
        gate.open()
        await reading.value
        XCTAssertEqual(center.state(for: task)?.logs, [:])
    }

    private func edited(_ files: SlowFiles) async -> WorkspaceFilesState {
        let state = WorkspaceFilesState(provider: files)
        state.open(.init(relativePath: "a.txt"), in: folder)
        await until { state.document?.path == "a.txt" }
        state.edit("two")
        return state
    }

    func testAFailedSaveIsToldAtItsOwnFile() async {
        let files = SlowFiles(), state = await edited(files)
        files.refuses = true
        let saving = Task { await state.save(in: folder) }
        await until { files.gate.asked == 1 }
        XCTAssertTrue(state.isSaving)
        state.open(.init(relativePath: "b.txt"), in: folder)
        await until { state.document?.path == "b.txt" }
        XCTAssertFalse(state.isSaving)
        XCTAssertTrue(state.canEdit)
        files.gate.open()
        await saving.value
        XCTAssertNil(state.saveError)
        state.open(.init(relativePath: "a.txt"), in: folder)
        await until { state.document?.path == "a.txt" }
        XCTAssertEqual(state.saveError, "refused")
        XCTAssertEqual(state.document?.text, "two")
        XCTAssertTrue(state.isDirty)
    }

    func testUnsavedWordsStayReachableWhenTheirFileIsGone() async {
        let files = SlowFiles()
        files.gate.open()
        files.isGone = true
        let draft = WorkspaceFileDraft(text: "two", originalText: "one", digest: "one", encoding: .utf8)
        let state = WorkspaceFilesState(preferences: .init(selectedPath: "a.txt", drafts: ["a.txt": draft]), provider: files)
        state.restore(in: folder)
        await until { !state.isLoading }
        XCTAssertNil(state.fileError)
        XCTAssertEqual(state.document?.text, "two")
        XCTAssertTrue(state.isDirty)
        XCTAssertTrue(state.saveError?.contains(L10n.string("Your unsaved edits are kept.")) == true)
        state.edit("three")
        await state.save(in: folder)
        XCTAssertEqual(state.saveError, "refused")
        XCTAssertNil(files.saved["a.txt"], "a deleted file isn't made again")
        XCTAssertEqual(state.preferences.drafts?["a.txt"]?.text, "three")
        files.isGone = false
        state.open(.init(relativePath: "a.txt"), in: folder)
        await until { !state.isLoading }
        XCTAssertEqual(state.document?.text, "three")
        XCTAssertNil(state.saveError, "the file is read again and is the one the words began from")
        files.isGone = true
        state.discard(in: folder)
        await until { !state.isLoading }
        XCTAssertNil(state.document)
        XCTAssertNotNil(state.fileError)
    }

    func testAFileOpenedAgainWhileItIsSavedKeepsItsPage() async {
        let files = SlowFiles(), state = await edited(files)
        let saving = Task { await state.save(in: folder) }
        await until { files.gate.asked == 1 }
        state.open(.init(relativePath: "b.txt"), in: folder)
        state.open(.init(relativePath: "a.txt"), in: folder)
        await until { state.document?.path == "a.txt" }
        let shown = state.document?.id
        files.gate.open()
        await saving.value
        XCTAssertEqual(state.document?.id, shown)
        XCTAssertEqual(state.document?.text, "two")
        XCTAssertFalse(state.isDirty)
        XCTAssertNil(state.saveError)
    }
}
