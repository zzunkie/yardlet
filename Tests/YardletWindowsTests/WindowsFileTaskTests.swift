import Foundation
import func WinSDK.GetShortPathNameW
import XCTest
@testable import NativeHarnessClient

final class WindowsFileTaskTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "작업 파일 \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testWhatAnArchivedOrLongUnaskedTaskTouchedIsReadAgainWhenAsked() async throws {
        let repository = FileTouchRepository(directoryURL: root.appending(path: "activity"))
        let index = FileTaskIndex(repository: repository), root = try XCTUnwrap(root)
        func ask(_ id: UUID, in folder: String, touches: Bool) async -> [UUID] {
            let folder = root.appending(path: folder), path = folder.appending(path: "a.md").nativePath
            let touch = FileTouch(path: path, kind: .edit, at: Date(timeIntervalSince1970: 1_000), callID: "call")
            return await index.matches(for: path, among: [
                FileTaskIndex.Candidate(id: id, folders: [folder.nativePath], claude: nil, liveTouches: touches ? [touch] : [])
            ], knownWorktrees: [:]).map(\.taskID)
        }
        let ids = (0..<(FileTaskIndex.mostTasks + 10)).map { _ in UUID() }
        for (place, id) in ids.enumerated() {
            let found = await ask(id, in: "f\(place)", touches: true)
            XCTAssertEqual(found, [id])
        }
        let held = await index.heldTasks
        XCTAssertEqual(held, FileTaskIndex.mostTasks)
        await index.release(ids[3])
        for place in [0, 3, 40] {
            let found = await ask(ids[place], in: "f\(place)", touches: false)
            XCTAssertEqual(found, [ids[place]])
        }
        await index.remove(ids[3])
        let gone = await ask(ids[3], in: "f3", touches: false)
        XCTAssertEqual(gone, [])
    }

    func testAFileIsTheSameHoweverItsPathIsWrittenAndInAWorktree() async throws {
        let app = root.appending(path: "App"), linked = root.appending(path: "linked")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: app)
        try "a\n".write(to: app.appending(path: "노트.md"), atomically: true, encoding: .utf8)
        try git(["add", "-A"], in: app)
        try git(["commit", "-q", "-m", "First"], in: app)
        try git(["worktree", "add", "-q", linked.nativePath], in: app)

        var resolver = FileRepositoryResolver()
        let main = resolver.key(for: app.appending(path: "노트.md").path(percentEncoded: false))
        XCTAssertNotNil(main.repository)
        let native = app.appending(path: "노트.md").nativePath
        let forms = [native, native.replacingOccurrences(of: "\\", with: "/"), native.lowercased(),
                     app.nativePath + "\\sub\\..\\노트.md", linked.appending(path: "노트.md").nativePath,
                     linked.appending(path: "노트.md").path(percentEncoded: false),
                     app.nativePath + "\\.claude\\worktrees\\gone\\노트.md"]
        for form in forms + shortNames(of: native) + shortNames(of: linked.appending(path: "노트.md").nativePath) {
            XCTAssertEqual(resolver.key(for: form), main, form)
        }
        XCTAssertNotEqual(resolver.key(for: app.nativePath + "\\다른.md"), main)
        XCTAssertNil(resolver.key(for: root.nativePath + "\\노트.md").repository)

        let made = root.appending(path: "made by a task")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        for name in [made.nativePath] + shortNames(of: made.nativePath) {
            var known = FileRepositoryResolver(knownWorktrees: [name: app.nativePath])
            XCTAssertEqual(known.key(for: made.appending(path: "노트.md").nativePath), main, name)
        }

        let editor = UUID(), reader = UUID(), stranger = UUID(), at = Date(timeIntervalSince1970: 1_000)
        func candidate(_ id: UUID, _ folder: URL, _ kind: FileTouchKind, _ path: String) -> FileTaskIndex.Candidate {
            FileTaskIndex.Candidate(id: id, folders: [folder.path(percentEncoded: false)], claude: nil,
                                    liveTouches: [FileTouch(path: path, kind: kind, at: at, callID: "call-\(kind.rawValue)")])
        }
        let index = FileTaskIndex(repository: FileTouchRepository(directoryURL: root.appending(path: "activity")))
        let matches = await index.matches(for: app.appending(path: "노트.md").path(percentEncoded: false), among: [
            candidate(editor, linked, .edit, linked.appending(path: "노트.md").nativePath),
            candidate(reader, app, .read, native.lowercased()),
            candidate(stranger, app, .edit, app.nativePath + "\\다른.md")
        ], knownWorktrees: [:])
        XCTAssertEqual(matches.map(\.taskID), [editor, reader])
        XCTAssertEqual(matches.first?.marks.edit?.callID, "call-edit")
        XCTAssertEqual(matches.last?.marks.read?.callID, "call-read")
    }

    func testATaskThatCameToClaudeKeepsTheFilesAnotherAIEdited() async throws {
        let app = root.appending(path: "moved", directoryHint: .isDirectory), file = app.appending(path: "Notes.md").nativePath
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let reader = ClaudeSubagentTranscriptReader(configDirectory: root.appending(path: "empty", directoryHint: .isDirectory))
        let candidate = FileTaskIndex.Candidate(
            id: UUID(), folders: [app.nativePath], claude: .init(reader: reader, sessionID: UUID().uuidString),
            liveTouches: [FileTouch(path: file, kind: .edit, at: Date(timeIntervalSince1970: 1_000), callID: "codex-edit")])
        let index = FileTaskIndex(repository: FileTouchRepository(directoryURL: root.appending(path: "moved-activity")))
        let matches = await index.matches(for: file, among: [candidate], knownWorktrees: [:])
        XCTAssertEqual(matches.map(\.marks.edit?.callID), ["codex-edit"])
    }

    func testWhatAnotherAIEditedStaysWhenClaudesHistoryIsReadForTheFirstTime() async throws {
        let app = root.appending(path: "kept", directoryHint: .isDirectory), claude = root.appending(path: "claude-home")
        let project = claude.appending(path: "projects/kept", directoryHint: .isDirectory)
        for folder in [app, project] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = app.appending(path: "Codex.md").nativePath, own = app.appending(path: "Own.md").nativePath
        let session = UUID().uuidString.lowercased()
        let call = try JSONSerialization.data(withJSONObject: [
            "type": "assistant", "timestamp": "2026-10-26T09:00:00.000Z",
            "message": ["content": [["type": "tool_use", "id": "own-edit", "name": "Edit", "input": ["file_path": own]]]]
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"own-edit"}]}}"#
        try (call + Data(("\n" + result + "\n").utf8)).write(to: project.appending(path: session + ".jsonl"))
        let reader = ClaudeSubagentTranscriptReader(configDirectory: claude)
        for spans in [true, false] {
            let repository = FileTouchRepository(directoryURL: root.appending(path: "kept-activity-\(spans)")), id = UUID()
            await FileTaskIndex(repository: repository).record(
                [FileTouch(path: codex, kind: .edit, at: Date(timeIntervalSince1970: 1_000), callID: "codex-edit")], of: id)
            let candidate = FileTaskIndex.Candidate(id: id, folders: [app.nativePath], claude: .init(reader: reader, sessionID: session),
                                                    liveTouches: [], spansHarnesses: spans)
            let index = FileTaskIndex(repository: repository)
            let another = await index.matches(for: codex, among: [candidate], knownWorktrees: [:])
            XCTAssertEqual(another.map(\.marks.edit?.callID), spans ? ["codex-edit"] : [])
            let mine = await index.matches(for: own, among: [candidate], knownWorktrees: [:])
            XCTAssertEqual(mine.map(\.marks.edit?.callID), ["own-edit"])
        }
    }

    func testAClaudeWorktreeBelongsToItsRepositoryOnADriveAndOnAShare() {
        for app in ["/D:/app", "//server/share/app", "//server/share"] {
            var resolver = FileRepositoryResolver()
            XCTAssertEqual(resolver.repository(of: app + "/.claude/worktrees/fix"), PathRules.current.key(app), app)
        }
    }

    func testAClaudeTranscriptsWindowsPathsAreRead() throws {
        let call = #"{"type":"assistant","timestamp":"2026-10-26T09:00:00.000Z","message":{"content":[{"type":"tool_use","#
            + #""id":"e-1","name":"Edit","input":{"file_path":"C:\\work\\앱\\plan.md"}}]}}"#
        let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"e-1"}]}}"#
        var touches = FileTouches()
        ClaudeFileTouchScanner.readLines(Data((call + "\n" + result + "\n").utf8), into: &touches)
        XCTAssertEqual(touches.files["C:\\work\\앱\\plan.md"]?.edit?.callID, "e-1")
        XCTAssertTrue(touches.openCalls.isEmpty)
    }

    func testDaysAreSaidInWords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T00:10:00+09:00"))
        func day(_ hoursAgo: Double, _ locale: String) -> String {
            RelativeTime.day(now.addingTimeInterval(-hoursAgo * 3_600), now: now, calendar: calendar,
                             locale: Locale(identifier: locale))
        }
        XCTAssertEqual([day(0.1, "en"), day(1, "en"), day(49, "en")], ["today", "yesterday", "3 days ago"])
        XCTAssertEqual([day(0.1, "ko"), day(1, "ko"), day(73, "ko")], ["오늘", "어제", "4일 전"])
        XCTAssertEqual(day(24 * 30, "en"), "Nov 24")
    }

    private func shortNames(of path: String) -> [String] {
        var buffer = [UInt16](repeating: 0, count: 1_024)
        let count = path.withCString(encodedAs: UTF16.self) { GetShortPathNameW($0, &buffer, 1_024) }
        guard count > 0, count < 1_024 else { return [] }
        let short = String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
        return [short, short.lowercased(), short.replacingOccurrences(of: "\\", with: "/")]
    }

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test"]
            + arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }
}
