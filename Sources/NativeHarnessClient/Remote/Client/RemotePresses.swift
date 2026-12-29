import Foundation
import Observation

struct RemotePressedAsks: Equatable {
    private struct Ask: Equatable {
        var number: Int
        var mark: String
        var isAnswered = false
        var isLate = false
    }

    private var asks: [String: Ask] = [:]
    private var count = 0

    func waits(_ key: String, mark: String = "") -> Bool {
        guard let ask = asks[key] else { return false }
        return !ask.isAnswered || ask.mark == mark
    }

    func isLate(_ key: String, mark: String = "") -> Bool {
        waits(key, mark: mark) && asks[key]?.isLate == true
    }

    func number(_ key: String) -> Int? { asks[key]?.number }

    func isUnderWay(_ key: String, _ number: Int) -> Bool { asks[key]?.number == number }

    mutating func begin(_ key: String, mark: String = "", again: Bool = false) -> Int? {
        guard again || !waits(key, mark: mark) else { return nil }
        count += 1
        asks[key] = Ask(number: count, mark: mark)
        return count
    }

    mutating func late(_ key: String, _ number: Int) {
        if isUnderWay(key, number) { asks[key]?.isLate = true }
    }

    mutating func take(_ key: String, _ number: Int) {
        if isUnderWay(key, number) { asks[key]?.isAnswered = true }
    }

    mutating func end(_ key: String, _ number: Int) {
        if isUnderWay(key, number) { asks[key] = nil }
    }
}

@MainActor
@Observable
final class RemotePresses {
    private var asks = RemotePressedAsks()
    @ObservationIgnored private let grace: Duration
    @ObservationIgnored private let linger: Duration
    @ObservationIgnored private let limit: Duration
    @ObservationIgnored private var clocks: [Int: Task<Void, Never>] = [:]

    init(grace: Duration = .milliseconds(300), linger: Duration = .seconds(2), limit: Duration = .seconds(90)) {
        self.grace = grace
        self.linger = linger
        self.limit = limit
    }

    func waits(_ key: String, mark: String = "") -> Bool { asks.waits(key, mark: mark) }

    func isLate(_ key: String, mark: String = "") -> Bool { asks.isLate(key, mark: mark) }

    func ask(_ key: String, mark: String = "", _ work: @escaping @MainActor () async -> Bool) {
        guard let number = begin(key, mark: mark) else { return }
        Task { [weak self] in
            let isTaken = await work()
            self?.answer(key, number, isTaken: isTaken)
        }
    }

    func begin(_ key: String, mark: String = "", again: Bool = false) -> Int? {
        guard let number = asks.begin(key, mark: mark, again: again) else { return nil }
        clocks[number] = Task { [weak self, grace, limit] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, self?.asks.isUnderWay(key, number) == true else { return }
            self?.asks.late(key, number)
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { self?.end(key, number) }
        }
        return number
    }

    func answer(_ key: String, _ number: Int, isTaken: Bool) {
        guard asks.isUnderWay(key, number) else { return end(key, number) }
        guard isTaken else { return end(key, number) }
        asks.take(key, number)
        Task { [weak self, linger] in
            try? await Task.sleep(for: linger)
            self?.end(key, number)
        }
    }

    func drop(_ key: String) {
        if let number = asks.number(key) { end(key, number) }
    }

    private func end(_ key: String, _ number: Int) {
        clocks.removeValue(forKey: number)?.cancel()
        if asks.isUnderWay(key, number) { asks.end(key, number) }
    }
}
