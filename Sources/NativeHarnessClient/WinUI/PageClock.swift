import Foundation
import Observation

@MainActor
final class PageClock {
    private var task: Task<Void, Never>?

    func start(every pause: Duration = .seconds(30), _ tick: @escaping @MainActor () -> Void) {
        stop()
        task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

@MainActor
@Observable
final class CurrentDay {
    static let shared = CurrentDay()
    private(set) var start: Date
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let wait: @MainActor (Date) async -> Void
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(now: @escaping @MainActor () -> Date = { Date() },
         wait: @escaping @MainActor (Date) async -> Void = { await UsageLimitAutoContinue.wait(until: $0) }) {
        self.now = now
        self.wait = wait
        start = Calendar.current.startOfDay(for: now())
        follow()
        _ = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.follow() }
        }
    }

    private func follow() {
        waiting?.cancel()
        read()
        waiting = Task { [weak self] in
            while !Task.isCancelled {
                guard let next = self?.next, let wait = self?.wait else { return }
                await wait(next)
                guard !Task.isCancelled else { return }
                self?.read()
            }
        }
    }

    private var next: Date {
        let calendar = Calendar.current, moment = now()
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: moment) ?? moment)
        return min(tomorrow.addingTimeInterval(1), moment.addingTimeInterval(900))
    }

    private func read() {
        let day = Calendar.current.startOfDay(for: now())
        if day != start { start = day }
    }
}
