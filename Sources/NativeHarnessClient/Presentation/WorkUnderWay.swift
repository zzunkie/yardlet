import Foundation
import Observation

@MainActor
@Observable
final class WorkUnderWay {
    @MainActor
    final class Stretch {
        private var outcome: Bool?
        private var waiting: [CheckedContinuation<Bool, Never>] = []

        var hasFailed: Bool { outcome == false }

        func settled() async -> Bool {
            if let outcome, waiting.isEmpty { return outcome }
            let succeeded = await withCheckedContinuation { waiting.append($0) }
            waiting.removeFirst()
            waiting.first?.resume(returning: succeeded)
            return succeeded
        }

        fileprivate func settle(_ succeeded: Bool) {
            outcome = succeeded
            waiting.first?.resume(returning: succeeded)
        }
    }

    private(set) var current: Stretch?
    @ObservationIgnored private var works: Set<Int> = []
    @ObservationIgnored private var last = 0
    @ObservationIgnored private var hasFailed = false

    var isUnderWay: Bool { current != nil }

    func begin() -> Int {
        last += 1
        works.insert(last)
        if current == nil { current = Stretch() }
        return last
    }

    func holds(_ work: Int) -> Bool { works.contains(work) }

    func end(_ work: Int, succeeded: Bool = true) {
        guard works.remove(work) != nil else { return }
        if !succeeded { hasFailed = true }
        if works.isEmpty { settle() }
    }

    func giveUp() {
        guard isUnderWay else { return }
        works = []
        settle()
    }

    @discardableResult
    func settled() async -> Bool {
        await current?.settled() ?? true
    }

    private func settle() {
        let succeeded = !hasFailed, ended = current
        hasFailed = false
        current = nil
        ended?.settle(succeeded)
    }
}
