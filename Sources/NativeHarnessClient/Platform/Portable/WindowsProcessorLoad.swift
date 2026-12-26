#if os(Windows)
import Foundation
import Synchronization
import WinSDK

struct ProcessorTimes: Equatable, Sendable {
    var idle: UInt64
    var total: UInt64

    static func now() -> ProcessorTimes? {
        var idle = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetSystemTimes(&idle, &kernel, &user) else { return nil }
        func ticks(_ time: FILETIME) -> UInt64 { UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime) }
        return ProcessorTimes(idle: ticks(idle), total: ticks(kernel) + ticks(user))
    }
}

struct ProcessorHistory: Sendable {
    static let span: Duration = .seconds(60)
    static let shortest: Duration = .seconds(1)
    static let longestGap: Duration = .seconds(10)
    static let full = 0.95

    private var readings: [(at: ContinuousClock.Instant, times: ProcessorTimes)] = []

    mutating func add(_ times: ProcessorTimes, at now: ContinuousClock.Instant) {
        if let last = readings.last,
           now - last.at > Self.longestGap || now < last.at || times.total <= last.times.total || times.idle < last.times.idle {
            readings = []
        }
        readings.append((at: now, times: times))
        while readings.count > 2, now - readings[1].at >= Self.span { readings.removeFirst() }
    }

    func busy(at now: ContinuousClock.Instant) -> Double? {
        guard let first = readings.first, let last = readings.last, last.at - first.at >= Self.shortest,
              now - last.at <= Self.longestGap else { return nil }
        let total = Double(last.times.total - first.times.total), idle = Double(last.times.idle - first.times.idle)
        return min(1, max(0, 1 - idle / total))
    }

    static func loadAverage(busy: Double?, cores: Int) -> Double {
        guard let busy, busy < full else { return Double(cores) }
        return busy * Double(cores)
    }
}

final class WindowsProcessorLoad: Sendable {
    static let shared = WindowsProcessorLoad()

    private struct State {
        var history = ProcessorHistory()
        var asked = ContinuousClock.now
        var isWatching = false
    }

    private static let interval: Duration = .seconds(2)
    private static let watchedAfterAsking: Duration = .seconds(120)
    private let state = Mutex(State())

    func loadAverage(cores: Int) -> Double {
        let now = ContinuousClock.now
        let (busy, starts) = state.withLock { state in
            let starts = !state.isWatching
            state.asked = now
            state.isWatching = true
            return (state.history.busy(at: now), starts)
        }
        if starts { Task.detached(priority: .utility) { await self.watch() } }
        return ProcessorHistory.loadAverage(busy: busy, cores: cores)
    }

    private func watch() async {
        while look() { try? await Task.sleep(for: Self.interval) }
    }

    private func look() -> Bool {
        let times = ProcessorTimes.now(), now = ContinuousClock.now
        return state.withLock { state in
            guard now - state.asked <= Self.watchedAfterAsking else {
                state.history = ProcessorHistory()
                state.isWatching = false
                return false
            }
            if let times { state.history.add(times, at: now) }
            return true
        }
    }
}
#endif
