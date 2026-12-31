import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFolderWatcherTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-watcher-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "2026/12"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testReportsFilesThatChangeInsideTheFolders() async throws {
        let changes = Changes()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [root, root.appending(path: "missing")], latency: 0.1) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        let file = root.appending(path: "2026/12/대화.jsonl")
        try Data("one\n".utf8).write(to: file)
        try await waitUntil { changes.paths.contains(self.native(file)) }
        XCTAssertFalse(changes.needsRescan)
        XCTAssertNil(WindowsFolderWatcher(roots: []) { _, _ in })
    }

    func testAFolderMadeLaterOrMadeAgainIsWatched() async throws {
        let later = root.appending(path: "later"), changes = Changes()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [later], latency: 0.1, recheck: 0.2) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        for name in ["one.jsonl", "two.jsonl"] {
            try FileManager.default.createDirectory(at: later, withIntermediateDirectories: true)
            try await waitUntil { changes.needsRescan }
            changes.clear()
            let file = later.appending(path: name)
            try Data("one\n".utf8).write(to: file)
            try await waitUntil { changes.paths.contains(self.native(file)) }
            try FileManager.default.removeItem(at: later)
            try await Task.sleep(for: .milliseconds(500))
            changes.clear()
        }
    }

    func testAFolderMovedAwayAndMadeAnewIsWatched() async throws {
        let place = root.appending(path: "place"), file = place.appending(path: "new.jsonl"), changes = Changes()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [place], latency: 0.1, recheck: 0.2) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try FileManager.default.moveItem(at: place, to: root.appending(path: "aside"))
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: file)
        try await waitUntil { changes.needsRescan }
        changes.clear()
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("two\n".utf8))
        try await waitUntil { changes.paths.contains(self.native(file)) }
    }

    func testReportsAFileThatAnotherProgramKeepsOpen() async throws {
        let file = root.appending(path: "2026/12/open.jsonl")
        try Data("one\n".utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let changes = Changes()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [root], latency: 0.1, recheck: 0.3) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(200))
        try handle.write(contentsOf: Data("two\n".utf8))
        try await waitUntil { changes.paths.contains(self.native(file)) }
    }

    func testAFileMadeOrMovedInLaterIsFollowedWhileAnotherProgramKeepsItOpen() async throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "yardlet-watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("one\n".utf8).write(to: outside.appending(path: "moved.jsonl"))
        let changes = Changes()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [root], latency: 0.1, recheck: 0.3) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let made = root.appending(path: "2027/01/made.jsonl"), folder = root.appending(path: "2026/folder")
        try FileManager.default.createDirectory(at: made.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: made)
        try FileManager.default.moveItem(at: outside, to: folder)
        try await waitUntil { changes.paths.contains(self.native(made)) && changes.paths.contains(self.native(folder)) }
        for file in [made, folder.appending(path: "moved.jsonl")] {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try await Task.sleep(for: .milliseconds(500))
            changes.clear()
            try handle.write(contentsOf: Data("two\n".utf8))
            try await waitUntil { changes.paths.contains(self.native(file)) }
            XCTAssertFalse(changes.needsRescan)
        }
    }

    func testRestsWhileNothingCanGrowAndThenTellsWhatGrew() async throws {
        let file = root.appending(path: "2026/12/open.jsonl")
        try Data("one\n".utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let changes = Changes(), need = Need()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [root], latency: 0.1, recheck: 0.2, isNeeded: need.ask) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        try await waitUntil { need.asked > 0 }
        try handle.write(contentsOf: Data("two\n".utf8))
        let asked = need.asked
        try await waitUntil { need.asked > asked + 2 }
        need.isThere = true
        try await waitUntil { changes.paths.contains(self.native(file)) }
    }

    func testTranscriptsMayGrowWhileSomethingWorksOrIsSeen() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func isPossible(seen: Bool = false, working: Bool = false, ago: TimeInterval? = nil) -> Bool {
            WindowsTranscriptGrowth.isPossible(isSeen: seen, isWorking: working,
                                               lastWork: ago.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertTrue(isPossible(seen: true))
        XCTAssertTrue(isPossible(working: true, ago: 9_000))
        XCTAssertTrue(isPossible(ago: WindowsTranscriptGrowth.rest - 1))
        XCTAssertFalse(isPossible(ago: WindowsTranscriptGrowth.rest))
        XCTAssertFalse(isPossible())
    }

    func testChangesThatNeverStopAreToldWithinTheLatency() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var batch = FolderChangeBatch(latency: 2, recheck: 60, now: start)
        var sent: [TimeInterval] = [], checks: [TimeInterval] = []
        for step in 0...12_000 {
            let passed = Double(step) / 100, now = start.addingTimeInterval(passed)
            if batch.takesCheck(at: now) { checks.append(passed) }
            if let (paths, needsRescan) = batch.take(at: now) {
                XCTAssertFalse(needsRescan)
                XCTAssertLessThanOrEqual(paths.count, 202)
                sent.append(passed)
            }
            batch.add(["\(step)"], isComplete: true, at: now)
        }
        XCTAssertEqual(checks, [60, 120])
        XCTAssertGreaterThan(sent.count, 55)
        for (one, next) in zip([0] + sent, sent) { XCTAssertLessThanOrEqual(next - one, 2.02) }
    }

    func testMoreChangesThanFitAskForALookAtEverything() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var batch = FolderChangeBatch(latency: 2, recheck: 60, now: start)
        XCTAssertEqual(batch.wait(at: start), 60)
        batch.add((0...FolderChangeBatch.pathLimit).map(String.init), isComplete: true, at: start)
        batch.add(["later"], isComplete: true, at: start)
        XCTAssertEqual(batch.wait(at: start), 2)
        XCTAssertNil(batch.take(at: start.addingTimeInterval(1)))
        let sent = try XCTUnwrap(batch.take(at: start.addingTimeInterval(2)))
        XCTAssertEqual(sent.paths, [])
        XCTAssertTrue(sent.needsRescan)
        XCTAssertNil(batch.take(at: start.addingTimeInterval(9)))
        batch.add(["one"], isComplete: true, at: start.addingTimeInterval(10))
        XCTAssertEqual(batch.wait(at: start), 2)
        XCTAssertEqual(batch.take(at: start.addingTimeInterval(2))?.paths, ["one"])
    }

    func testABusyFolderDoesNotHoldBackTheNews() async throws {
        let busy = root.appending(path: "2026/12/busy.jsonl"), other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let changes = Changes()
        let watcher = try XCTUnwrap(WindowsFolderWatcher(roots: [root.appending(path: "2026"), other], latency: 0.1) {
            changes.add($0, rescan: $1)
        })
        defer { watcher.stop() }
        let writing = Task.detached {
            while !Task.isCancelled { try? Data("line\n".utf8).write(to: busy) }
        }
        defer { writing.cancel() }
        let quiet = other.appending(path: "quiet.jsonl")
        try Data("one\n".utf8).write(to: quiet)
        try await waitUntil { changes.paths.contains(self.native(busy)) && changes.paths.contains(self.native(quiet)) }
    }

    private func native(_ url: URL) -> String { ExecutableLookup.current.nativePath(url).lowercased() }

    private func waitUntil(_ isDone: () -> Bool) async throws {
        for _ in 0..<100 where !isDone() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isDone())
    }

    private final class Need: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var answer = false

        var asked: Int { lock.withLock { count } }
        var isThere: Bool {
            get { lock.withLock { answer } }
            set { lock.withLock { answer = newValue } }
        }

        @Sendable func ask() -> Bool {
            lock.withLock {
                count += 1
                return answer
            }
        }
    }

    private final class Changes: @unchecked Sendable {
        private let lock = NSLock()
        private var all: Set<String> = []
        private var rescans = false

        var paths: Set<String> { lock.withLock { all } }
        var needsRescan: Bool { lock.withLock { rescans } }

        func add(_ paths: [String], rescan: Bool) {
            lock.withLock {
                all.formUnion(paths.map { $0.lowercased() })
                rescans = rescans || rescan
            }
        }

        func clear() { lock.withLock { (all, rescans) = ([], false) } }
    }
}
