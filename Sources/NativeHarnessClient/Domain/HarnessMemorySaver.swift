import Foundation

/// The memory saver for tasks' harness runtimes (Settings › General "Memory saver"), each harness the way its own app lets an idle
/// conversation go. A Claude Code task's CLI ends; a Codex task's thread is let go in the App
/// Server its account shares (`thread/unsubscribe`), which unloads it. Nothing is sent to the conversation: the next
/// message resumes the same provider session, as after an idle runtime ends on its own.
///
/// - Claude app 3.6556.2 (`CliGovernor`): on macOS memory pressure (warning or critical), CLIs idle for at least a
///   minute end, longest idle first, until two fewer than its cap run; one pressure sweep a minute.
/// - Codex app 26.1021 (its inactive-conversation unloader): a conversation no one has looked at for 3 hours is let go,
///   and so is the oldest beyond 10 such conversations.
/// - Yardlet keeps many more tasks open at once than the Claude app, so it holds a Claude Code task's CLI to the Codex
///   app's rules too: 3 hours unseen, and at most 10 idle off screen. Under pressure it goes further than either app,
///   since its tasks' runtimes add up: a warning leaves half the Claude app's cap running and half of those 10 Codex
///   threads loaded; critical pressure lets every idle runtime go, and a sweep for a rise from warning to critical
///   does not wait out the minute.
///
/// What keeps a runtime whatever the rules (`Runtime.keptBy`) is AppModel's to say: a turn, a question, a queued
/// message, a background shell or schedule, a terminal, running child work, an edit, the task on screen.
enum HarnessMemorySaver {
    struct Timing: Equatable, Sendable {
        /// The Codex app lets a conversation go once no one has looked at it this long (3 hours).
        var unseenBeforeRelease: TimeInterval = 3 * 3600
        /// A memory pressure warning ends a runtime only once it has been idle this long, and sweeps once a minute
        /// unless the pressure rises.
        var pressureIdleGuard: TimeInterval = 60
        var pressureSpacing: TimeInterval = 60
        /// Critical pressure ends any idle runtime but one whose turn ended just now, which may still be writing.
        var criticalIdleGuard: TimeInterval = 10
        /// How often Yardlet looks.
        var checkInterval: TimeInterval = 60
    }

    /// The most idle conversations of each harness kept loaded that no one is looking at: the Codex app's 10.
    static let idleLoadedLimit = 10

    /// The Claude app's cap on running CLIs: one for every 3 GiB of memory, at least 6 (10 on a 32 GB Mac).
    static func claudeCap(physicalMemory: UInt64) -> Int {
        max(6, Int(physicalMemory / (3 << 30)))
    }

    /// The Claude Code CLIs a memory pressure warning leaves running: half the Claude app's cap, at least 2.
    static func claudeWarningTarget(physicalMemory: UInt64) -> Int {
        max(2, claudeCap(physicalMemory: physicalMemory) / 2)
    }

    /// Whether this look sweeps for memory pressure: pressure now, and either the last sweep was at least
    /// `Timing.pressureSpacing` ago or the pressure rose since. Nil when it does not sweep.
    static func pressureSweep(_ pressure: MacLoad.MemoryPressure, now: Date,
                              last: (at: Date, pressure: MacLoad.MemoryPressure)?,
                              timing: Timing = Timing()) -> MacLoad.MemoryPressure? {
        guard pressure >= .warning else { return nil }
        guard let last else { return pressure }
        return now.timeIntervalSince(last.at) >= timing.pressureSpacing || pressure > last.pressure ? pressure : nil
    }

    enum Kind: Equatable, Sendable {
        /// A Claude Code CLI of its own.
        case claudeProcess
        /// A thread in the Codex App Server the task's account shares.
        case codexThread
    }

    struct Runtime: Equatable, Sendable {
        var task: UUID
        var kind: Kind
        /// Since when the task has been idle and off screen: the later of its last activity and the last moment it
        /// was on screen.
        var idleSince: Date
        /// What keeps the runtime whatever the rules (a turn, a question, a schedule, a background shell, the task on
        /// screen …); nil when the saver may end it.
        var keptBy: String?
    }

    /// The runtimes to end now, longest idle first. `pressureSweep`: the memory pressure this look sweeps for
    /// (`pressureSweep(_:now:last:timing:)`), nil when it does not.
    static func releases(_ runtimes: [Runtime], now: Date, pressureSweep: MacLoad.MemoryPressure?, physicalMemory: UInt64,
                         timing: Timing = Timing()) -> [UUID] {
        let free = runtimes.filter { $0.keptBy == nil }.sorted { $0.idleSince < $1.idleSince }
        var picked: [UUID] = []
        var pickedSet = Set<UUID>()
        func pick(_ runtime: Runtime) {
            if pickedSet.insert(runtime.task).inserted { picked.append(runtime.task) }
        }
        func idle(_ runtime: Runtime) -> TimeInterval { now.timeIntervalSince(runtime.idleSince) }
        for runtime in free where idle(runtime) >= timing.unseenBeforeRelease { pick(runtime) }
        for kind in [Kind.claudeProcess, .codexThread] {
            let loaded = free.filter { $0.kind == kind && !pickedSet.contains($0.task) }
            loaded.prefix(max(0, loaded.count - idleLoadedLimit))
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
            let codex = free.filter { $0.kind == .codexThread && !pickedSet.contains($0.task) }
            codex.prefix(max(0, codex.count - idleLoadedLimit / 2))
                .filter { idle($0) >= timing.pressureIdleGuard }.forEach(pick)
        case .critical?:
            free.filter { idle($0) >= timing.criticalIdleGuard }.forEach(pick)
        }
        return picked
    }
}
