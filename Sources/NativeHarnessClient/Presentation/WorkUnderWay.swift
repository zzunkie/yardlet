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
            if let outcome { return outcome }
            return await withCheckedContinuation { waiting.append($0) }
        }

        fileprivate func settle(_ succeeded: Bool) {
            outcome = succeeded
            let waited = waiting
            waiting = []
            for wait in waited { wait.resume(returning: succeeded) }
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
