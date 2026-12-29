import Foundation
@testable import NativeHarnessClient

final class FakeDraftSender: BotDraftSending, @unchecked Sendable {
    struct Call: Equatable {
        var content: BotDraftContent
        var sendID: String
    }

    private let lock = NSLock()
    private var results: [BotDraftSendResult] = []
    private(set) var calls: [Call] = []

    func answer(_ result: BotDraftSendResult) { lock.withLock { results.append(result) } }

    var sent: [Call] { lock.withLock { calls } }

    func send(_ content: BotDraftContent, sendID: String) async throws -> BotDraftSendResult {
        lock.withLock {
            calls.append(Call(content: content, sendID: sendID))
            return results.isEmpty ? .sent(reference: "ref-\(calls.count)") : results.removeFirst()
        }
    }
}

final class DraftTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

final class DraftNotices: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [BotDraftNotice] = []

    func add(_ notice: BotDraftNotice) { lock.withLock { items.append(notice) } }

    var all: [BotDraftNotice] { lock.withLock { items } }

    var offers: [Bool] {
        all.compactMap { if case let .shown(_, offer) = $0 { offer } else { nil } }
    }
}

final class FakeDraftFiles: BotDraftFileReading, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (size: Int, digest: String)] = ["/files/map.pdf": (1_024, "abc")]

    func put(_ location: String, size: Int, digest: String) { lock.withLock { files[location] = (size, digest) } }

    func remove(_ location: String) { lock.withLock { files[location] = nil } }

    func read(_ location: String) async throws -> (size: Int, digest: String) {
        try lock.withLock {
            guard let file = files[location] else { throw BotDraftRefusal.attachmentUnreadable(location) }
            return file
        }
    }
}
