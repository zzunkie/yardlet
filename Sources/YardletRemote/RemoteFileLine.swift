import Foundation

final class RemoteFileLine: @unchecked Sendable {
    static let maxAtOnce = 4
    static let maxInAll = 16

    private let slowAfter: TimeInterval
    private let clock = DispatchQueue(label: "yardlet.remote.files.clock", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting: [(place: String, work: @Sendable () -> Void)] = []
    private var busy: [String: Int] = [:]
    private var slow: Set<String> = []
    private var started = 0

    init(slowAfter: TimeInterval = 5) {
        self.slowAfter = slowAfter
    }

    func add(_ place: String, _ work: @escaping @Sendable () -> Void) {
        lock.withLock {
            waiting.append((place, work))
            startNext()
        }
    }

    private func startNext() {
        while busy.count - slow.count < Self.maxAtOnce, busy.count < Self.maxInAll,
              let index = waiting.firstIndex(where: { busy[$0.place] == nil }) {
            let next = waiting.remove(at: index)
            started += 1
            let turn = started
            busy[next.place] = turn
            clock.asyncAfter(deadline: .now() + slowAfter) { [self] in letOthersPass(next.place, turn) }
            DispatchQueue(label: "yardlet.remote.files", qos: .userInitiated).async { [self] in
                next.work()
                lock.withLock {
                    busy[next.place] = nil
                    slow.remove(next.place)
                    startNext()
                }
            }
        }
    }

    private func letOthersPass(_ place: String, _ turn: Int) {
        lock.withLock {
            guard busy[place] == turn else { return }
            slow.insert(place)
            startNext()
        }
    }
}
