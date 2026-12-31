import Foundation

enum HarnessMemorySaver {
    struct Timing: Equatable, Sendable {
        var unseenBeforeRelease: TimeInterval = 3 * 3600
        var acpUnseenBeforeRelease: TimeInterval = 30 * 60
        var pressureIdleGuard: TimeInterval = 60
        var pressureSpacing: TimeInterval = 60
        var criticalIdleGuard: TimeInterval = 10
        var checkInterval: TimeInterval = 60
        var acpRecycleIdleGuard: TimeInterval = 120
        var replacedRest: TimeInterval = 2
        var acpRecycleMemoryThreshold: UInt64 = 3 << 29
    }

    struct State {
        var lastPressureSweep: (at: Date, pressure: MacLoad.MemoryPressure)?
        var runtimesOfReplacedCLIs: [UUID: ObjectIdentifier] = [:]
        var seen: Set<UUID> = []
        var historiesLookedAt: [UUID: Date] = [:]
    }

    static let idleLoadedLimit = 10
    static let acpIdleLoadedLimit = 4
    static let acpWarningIdleLoadedLimit = 2

    static func claudeCap(physicalMemory: UInt64) -> Int {
        max(6, Int(physicalMemory / (3 << 30)))
    }

    static func claudeWarningTarget(physicalMemory: UInt64) -> Int {
        max(2, claudeCap(physicalMemory: physicalMemory) / 2)
    }

    static func pressureSweep(_ pressure: MacLoad.MemoryPressure, now: Date,
                              last: (at: Date, pressure: MacLoad.MemoryPressure)?,
                              timing: Timing = Timing()) -> MacLoad.MemoryPressure? {
        guard pressure >= .warning else { return nil }
        guard let last else { return pressure }
        let isTooSoon = (0..<timing.pressureSpacing).contains(now.timeIntervalSince(last.at))
        return !isTooSoon || pressure > last.pressure ? pressure : nil
    }

    enum Kind: Equatable, Sendable {
        case claudeProcess
        case codexThread
        case acpSession
    }

    struct Runtime: Equatable, Sendable {
        var task: UUID
        var kind: Kind
        var idleSince: Date
        var keptBy: String?
    }

    static func releases(_ runtimes: [Runtime], now: Date, pressureSweep: MacLoad.MemoryPressure?, physicalMemory: UInt64,
                         timing: Timing = Timing()) -> [UUID] {
        let free = runtimes.filter { $0.keptBy == nil }.sorted { $0.idleSince < $1.idleSince }
        var picked: [UUID] = []
        var pickedSet = Set<UUID>()
        func pick(_ runtime: Runtime) {
            if pickedSet.insert(runtime.task).inserted { picked.append(runtime.task) }
        }
        func idle(_ runtime: Runtime) -> TimeInterval { now.timeIntervalSince(runtime.idleSince) }
        for runtime in free {
            let threshold = runtime.kind == .acpSession ? timing.acpUnseenBeforeRelease : timing.unseenBeforeRelease
            if idle(runtime) >= threshold { pick(runtime) }
        }
        for kind in [Kind.claudeProcess, .codexThread] {
            let loaded = free.filter { $0.kind == kind && !pickedSet.contains($0.task) }
            loaded.prefix(max(0, loaded.count - idleLoadedLimit))
                .filter { idle($0) >= timing.criticalIdleGuard }.forEach(pick)
        }
        do {
            let loaded = free.filter { $0.kind == .acpSession && !pickedSet.contains($0.task) }
            loaded.prefix(max(0, loaded.count - acpIdleLoadedLimit))
                .filter { idle($0) >= timing.criticalIdleGuard }.forEach(pick)
        }
        switch pressureSweep {
        case nil, .normal?:
            break
        case .warning?:
            let running = runtimes.filter { $0.kind == .claudeProcess && !pickedSet.contains($0.task) }.count
            var excess = running - claudeWarningTarget(physicalMemory: physicalMemory)
            for runtime in free where excess > 0 && runtime.kind == .claudeProcess && !pickedSet.contains(runtime.task)
                && idle(runtime) >= timing.pressureIdleGuard {
                pick(runtime)
                excess -= 1
            }
            for kind in [Kind.codexThread] {
                let loaded = free.filter { $0.kind == kind && !pickedSet.contains($0.task) }
                loaded.prefix(max(0, loaded.count - idleLoadedLimit / 2))
                    .filter { idle($0) >= timing.pressureIdleGuard }.forEach(pick)
            }
            do {
                let loaded = free.filter { $0.kind == .acpSession && !pickedSet.contains($0.task) }
                loaded.prefix(max(0, loaded.count - acpWarningIdleLoadedLimit))
                    .filter { idle($0) >= timing.pressureIdleGuard }.forEach(pick)
            }
        case .critical?:
            free.filter { idle($0) >= timing.criticalIdleGuard }.forEach(pick)
        }
        return picked
    }

    struct SharedACPLaneStatus: Equatable, Sendable {
        var sessions: [UUID]
        var memoryBytes: UInt64?
        var latestIdleSince: Date?
        var hasOpeningSession: Bool
        var hasActiveAgentRun: Bool
    }

    static func shouldRecycleLane(_ status: SharedACPLaneStatus, now: Date,
                                  timing: Timing = Timing()) -> Bool {
        guard !status.sessions.isEmpty else { return false }
        guard let memoryBytes = status.memoryBytes,
              memoryBytes >= timing.acpRecycleMemoryThreshold else { return false }
        guard !status.hasOpeningSession, !status.hasActiveAgentRun else { return false }
        guard let latest = status.latestIdleSince else { return false }
        return now.timeIntervalSince(latest) >= timing.acpRecycleIdleGuard
    }
}
