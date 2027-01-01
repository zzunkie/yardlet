import Foundation

enum YardletUpdateWaitPolicy {
    static let quietPeriod: TimeInterval = 5
    static let checkInterval: Duration = .seconds(1)

    enum Step: Equatable {
        case wait(quietSince: Date?)
        case install
    }

    static func step(activeTasks: Int, quietSince: Date?, now: Date,
                     quietPeriod: TimeInterval = quietPeriod) -> Step {
        guard activeTasks == 0 else { return .wait(quietSince: nil) }
        let since = quietSince ?? now
        return now.timeIntervalSince(since) >= quietPeriod ? .install : .wait(quietSince: since)
    }
}

enum YardletUpdateOffer: Equatable {
    case waitForTasks
    case installNow
    case cancel

    static func choices(hasRunningTasks: Bool) -> [Self] {
        hasRunningTasks ? [.waitForTasks, .installNow, .cancel] : [.installNow, .cancel]
    }

    var title: String {
        switch self {
        case .waitForTasks: L10n.string("Restart When Tasks Finish")
        case .installNow: L10n.string("Install and Restart")
        case .cancel: L10n.string("Cancel")
        }
    }

    static func question(version: String?) -> String {
        version.map { L10n.format("Install Yardlet %@?", $0) } ?? L10n.string("Install the Yardlet update?")
    }

    static var canWait: String {
        L10n.string("Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.")
    }

    static func explanation(active: [SessionRecord], continuing: Set<UUID>, background: [QuitBackgroundWork] = []) -> String {
        guard !active.isEmpty || !background.isEmpty else { return "" }
        let ending = QuitConfirmation(active: active, continuing: continuing, background: background).message
        return active.isEmpty ? ending : canWait + "\n\n" + ending
    }
}
