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
        XCTAssertNil(WindowsFolderWatcher(roots: [root.appending(path: "missing")]) { _, _ in })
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
    }
}
