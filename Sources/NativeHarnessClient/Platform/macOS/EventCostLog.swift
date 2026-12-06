#if DEBUG
import Darwin

@MainActor
enum EventCostLog {
    enum Kind: String, CaseIterable {
        case codexState, transcriptPublication, agentRunState, agentRunEvent
    }

    static var isEnabled = false
    private static var durations: [Kind: [Double]] = [:]
    private static var cpuDurations: [Kind: [Double]] = [:]

    struct Start {
        fileprivate let wall: UInt64
        fileprivate let cpu: UInt64
    }

    static func start() -> Start? {
        guard isEnabled else { return nil }
        return Start(wall: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), cpu: clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
    }

    static func record(_ kind: Kind, since start: Start?) {
        guard let start else { return }
        durations[kind, default: []].append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start.wall) / 1_000_000)
        cpuDurations[kind, default: []].append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start.cpu) / 1_000_000)
    }

    static func reset() {
        durations.removeAll(keepingCapacity: true)
        cpuDurations.removeAll(keepingCapacity: true)
    }

    static func summary() -> [String: Any] {
        func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
        }
        func round(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        var result: [String: Any] = [:]
        for (kind, values) in durations where !values.isEmpty {
            let wall = values.sorted(), cpu = (cpuDurations[kind] ?? []).sorted()
            result[kind.rawValue] = [
                "events": wall.count,
                "medianMs": round(percentile(wall, 0.5)), "p95Ms": round(percentile(wall, 0.95)), "maxMs": round(wall.last ?? 0),
                "cpuMedianMs": round(percentile(cpu, 0.5)), "cpuP95Ms": round(percentile(cpu, 0.95)), "cpuMaxMs": round(cpu.last ?? 0),
                "cpuTotalMs": round(cpu.reduce(0, +))
            ] as [String: Any]
        }
        return result
    }
}
#endif
