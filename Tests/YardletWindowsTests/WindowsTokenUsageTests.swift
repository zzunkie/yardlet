import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTokenUsageTests: XCTestCase {
    private let root = TokenUsageLedger.Roots.canonical(FileManager.default.temporaryDirectory)
        .appending(path: "yardlet-usage-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let fileName = "rollout-2026-12-20T10-00-00-0194f0aa-0000-7000-8000-000000000001.jsonl"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sessions(_ account: String) -> URL { root.appending(path: "\(account)/sessions", directoryHint: .isDirectory) }

    private func rollout(_ account: String) -> URL { sessions(account).appending(path: "2026/12/20/\(fileName)") }

    private func lines(_ steps: ClosedRange<Int>, daysAgo: Double = 1) -> String {
        let start = Date().addingTimeInterval(-daysAgo * 86_400)
        let stamp = { (step: Int) in
            start.addingTimeInterval(Double(step)).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        let head = #"{"timestamp":"\#(stamp(0))","type":"session_meta","payload":{"id":"대화","cwd":"C:\\work"}}"# + "\n"
        return (steps.lowerBound == 1 ? head : "") + steps.map { step in
            #"{"timestamp":"\#(stamp(step))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":"#
                + #"{"input_tokens":\#(step * 100),"cached_input_tokens":0,"output_tokens":\#(step * 10)}}}}"# + "\n"
        }.joined()
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let handle = try? FileHandle(forWritingTo: file) else { return try Data(text.utf8).write(to: file) }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func ledger(_ accounts: String...) -> TokenUsageLedger {
        TokenUsageLedger(directory: root.appending(path: "usage", directoryHint: .isDirectory),
                         roots: TokenUsageLedger.Roots(codex: accounts.map(sessions)))
    }

    private func requests(in ledger: TokenUsageLedger) async throws -> Int {
        let rows = try TokenUsageStore(url: await ledger.databaseURL).rows(since: 0)
        return Int(rows.reduce(0) { $0 + $1.amount.requests })
    }

    private func start(_ ledger: TokenUsageLedger) async {
        await ledger.start { _ in }
    }

    func testALongTableIsMadeAFewRowsAtATime() {
        var steps = TokenUsageRowSteps(), made: Set<String> = [], passes: [Int] = []
        let ids = (0..<300).map(String.init)
        func fill(_ ids: [String]) {
            passes = []
            repeat {
                let shown = steps.shown(of: ids, made: made)
                made.formUnion(ids.prefix(shown))
                passes.append(shown)
            } while passes.last ?? 0 < min(steps.limit, ids.count)
            made.formIntersection(ids.prefix(steps.limit))
        }
        fill(ids)
        XCTAssertEqual(passes, [6])
        XCTAssertFalse(steps.isLong)
        XCTAssertEqual(steps.next(of: 300), 60)
        XCTAssertEqual(steps.next(of: 20), 14)
        steps.showMore()
        fill(ids)
        XCTAssertEqual(passes, [16, 26, 36, 46, 56, 66])
        fill(ids)
        XCTAssertEqual(passes, [66])
        fill(["new"] + ids)
        XCTAssertEqual(passes, [66])
        fill(ids.reversed())
        XCTAssertEqual(passes, [10, 20, 30, 40, 50, 60, 66])
        XCTAssertEqual(steps.next(of: 66), 0)
        steps.showLess()
        fill(ids)
        XCTAssertEqual(passes, [6])
    }

    func testAFileTheWatcherNamesWithBackslashesIsTheOneFoundAtTheStart() async throws {
        let file = rollout("one"), first = ledger("one")
        try write(lines(1...3), to: file)
        await start(first)
        try write(lines(4...5), to: file)
        await first.changed([file.nativePath])
        let counted = try await requests(in: first)
        XCTAssertTrue(file.nativePath.contains("\\"))
        XCTAssertEqual(counted, 5)
        await first.stop()

        let second = ledger("one")
        await start(second)
        let again = try await requests(in: second), read = await second.bytesRead
        XCTAssertEqual(again, 5)
        XCTAssertEqual(read, 0)
        await second.stop()
    }

    func testAFileKeptUnderTwoNamesIsReadOnFromTheFartherPlace() async throws {
        let file = rollout("one"), old = ledger("one")
        try write(lines(1...4), to: file)
        await start(old)
        await old.stop()
        let store = try TokenUsageStore(url: await old.databaseURL)
        let (path, state) = try XCTUnwrap(store.fileStates().first)
        var behind = state
        behind.offset = 0
        behind.carry = nil
        try store.replaceFiles(with: [path: behind, file.nativePath: state])

        let ledger = ledger("one")
        await start(ledger)
        let counted = try await requests(in: ledger), states = try store.fileStates()
        XCTAssertEqual(counted, 4)
        XCTAssertEqual(states, [path: state])
        await ledger.stop()
    }

    func testAConversationMovedToAnotherAccountIsCountedOnce() async throws {
        for days in [1.0, 30] {
            let from = rollout("from \(days)"), to = rollout("to \(days)")
            try write(lines(1...3, daysAgo: days), to: from)
            let before = ledger("from \(days)", "to \(days)")
            await start(before)
            await before.stop()
            try write(String(contentsOf: from, encoding: .utf8) + lines(4...4, daysAgo: days), to: to)
            let after = ledger("from \(days)", "to \(days)")
            await start(after)
            let counted = try await requests(in: after)
            XCTAssertEqual(counted, 4)
            await after.stop()
            try FileManager.default.removeItem(at: root.appending(path: "usage"))
        }
    }

    @MainActor
    func testTurningCountingOffDeletesTheCountsAndOnReadsAgain() async throws {
        let folder = root.appending(path: "usage", directoryHint: .isDirectory)
        let database = folder.appending(path: "usage.sqlite3"), roots = TokenUsageLedger.Roots(codex: [sessions("one")])
        let center = TokenUsageCenter(directory: folder)
        func counted() -> Int { center.summary?.days.reduce(0) { $0 + $1.amount.requests } ?? 0 }
        func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.nativePath) }
        try write(lines(1...3), to: rollout("one"))
        center.setEnabled(true, roots: roots)
        try await waitUntil { counted() == 3 }
        XCTAssertTrue(isThere(database))
        center.setEnabled(false, roots: roots)
        XCTAssertNil(center.summary)
        try await waitUntil { !isThere(folder) }

        for isOn in [true, false, true] { center.setEnabled(isOn, roots: roots) }
        try await waitUntil { counted() == 3 }
        try write(lines(4...5), to: rollout("one"))
        await center.ledger?.changed([rollout("one").nativePath])
        try await waitUntil { counted() == 5 }
        center.removeCounts()
        XCTAssertTrue(isThere(database), "Counts were deleted while counting is on")
        center.setEnabled(false, roots: roots)
        try await waitUntil { !isThere(folder) }

        try write("left by an earlier version", to: database)
        center.removeCounts()
        XCTAssertFalse(isThere(folder))
    }

    @MainActor
    private func waitUntil(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<1000 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }

    func testAnAccountAddedLaterIsCounted() async throws {
        let ledger = ledger("one")
        await start(ledger)
        try write(lines(1...2), to: rollout("two"))
        await ledger.follow(TokenUsageLedger.Roots(codex: [sessions("one"), sessions("two")]))
        let counted = try await requests(in: ledger)
        XCTAssertEqual(counted, 2)
        await ledger.stop()
    }
}
