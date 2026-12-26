import Foundation

enum PersonalAgentDetailWords {
    static func status(_ item: PersonalAgentActivity) -> String? {
        switch (item.status, item.outcome) {
        case (.running, _): L10n.string("Running")
        case (_, .succeeded): L10n.string("Completed")
        case (_, .failed): L10n.string("Failed")
        case (_, .interrupted): L10n.string("Interrupted")
        default: nil
        }
    }

    static func status(_ computer: PersonalAgentComputer) -> String? {
        switch computer.availability {
        case .connected: L10n.string("Connected")
        case .disconnected: L10n.string("Not connected")
        case .offline: L10n.string("Offline")
        case .unknown: computer.isAttached ? L10n.string("Allowed for this dot") : nil
        }
    }

    static func title(_ schedule: PersonalAgentSchedule) -> String {
        schedule.title ?? L10n.string(schedule.kind == .heartbeat ? "Heartbeat" : "Scheduled task")
    }

    static func timing(_ schedule: PersonalAgentSchedule) -> String? {
        switch schedule.kind {
        case .heartbeat: schedule.isEnabled == false ? L10n.string("Paused") : every(schedule.interval)
        case .scheduled: schedule.isEnabled == false ? L10n.string("Off") : schedule.timing
        }
    }

    static func note(_ schedule: PersonalAgentSchedule) -> String? {
        switch schedule.kind {
        case .heartbeat: L10n.string("Heartbeat · checks in this conversation when it's idle")
        case .scheduled: schedule.model.map { L10n.format("Runs on its own with %@", $0) }
        }
    }

    static func problem(_ schedule: PersonalAgentSchedule) -> String? {
        schedule.blockedReason.map { reason in
            reason.isEmpty ? L10n.string("Setup needed. It won't run until its setup is fixed.")
                : L10n.format("Setup needed: %@", reason)
        }
    }

    static func every(_ interval: TimeInterval?) -> String {
        guard let interval, interval.isFinite, interval > 0 else { return L10n.string("On") }
        let minutes = Int((interval / 60).rounded())
        if minutes >= 60, minutes % 60 == 0 { return L10n.format("Every %lld h", Int64(minutes / 60)) }
        return L10n.format("Every %lld min", Int64(max(1, minutes)))
    }

    static func origin(_ output: PersonalAgentOutput) -> String {
        switch output.kind {
        case .messageFile: L10n.string("Sent in the conversation")
        case let .remoteFile(file, _): L10n.format("On the dot's computer: %@", file.path)
        case let .link(url):
            if case .message = output.source { L10n.format("Sent in the conversation: %@", url.absoluteString) }
            else { L10n.format("Made by a task: %@", url.absoluteString) }
        }
    }

    @MainActor static func outputsProblem(_ outputs: PersonalAgentOutputs) -> (words: String, detail: String)? {
        if case let .failed(failure) = outputs.scope {
            return (L10n.string(failure == .accessDenied ? "The dot's tasks are not available to read."
                                : "Could not check the dot's tasks."), failure.message)
        }
        return outputs.failure.map { (L10n.string("Some outputs could not be checked."), $0.message) }
    }
}

extension PersonalAgentOutputs {
    var isLooking: Bool { isReading || scope == .loading }
}

struct PersonalAgentMemoryLength: Equatable {
    let count: Int
    let limit: Int

    init(_ text: String, limit: Int) {
        count = text.unicodeScalars.count
        self.limit = limit
    }

    var isOver: Bool { count > limit }
    var short: String { count.formatted(.number) + " / " + limit.formatted(.number) }
    var words: String {
        isOver ? L10n.format("%@ characters, over the limit Hermes keeps", short) : L10n.format("%@ characters", short)
    }
}
