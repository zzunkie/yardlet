import Foundation
import Observation

@MainActor
@Observable
final class WorkUnderWay {
    private(set) var isUnderWay = false
    @ObservationIgnored private var works: Set<Int> = []
    @ObservationIgnored private var last = 0
    @ObservationIgnored private var hasFailed = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Bool, Never>] = []

    func begin() -> Int {
        last += 1
        works.insert(last)
        if !isUnderWay { isUnderWay = true }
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
        guard isUnderWay else { return true }
        return await withCheckedContinuation { waiting.append($0) }
    }

    private func settle() {
        let succeeded = !hasFailed, waited = waiting
        hasFailed = false
        waiting = []
        isUnderWay = false
        for wait in waited { wait.resume(returning: succeeded) }
    }
}
