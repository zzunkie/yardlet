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
