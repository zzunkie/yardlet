import Foundation

enum TaskBlocker: CaseIterable {
    case sideChat
    case turn
    case codexTurn
    case shellCommand
    case request
    case queuedMessages
    case messageOnItsWay
    case shellOutput
    case backgroundWork
    case sessionJobs
    case processes
    case agents
    case childStartWaiting
    case childTasks
    case edit
    case conversationChange
    case accountSwitch
    case change
    case runtimeStarting
    case startingAsChild
    case cutOffTurn
    case sessionJobRelaunch
    case limitContinue

    func accountMoveWait(heldMessagesGoAfter: Bool) -> AccountMoveBlocker? {
        switch self {
        case .turn: .turn
        case .queuedMessages, .shellOutput: heldMessagesGoAfter ? nil : .messages
        case .messageOnItsWay: .messages
        case .shellCommand: .shellCommand
        case .request: .request
        case .edit: .edit
        case .conversationChange, .accountSwitch, .change, .runtimeStarting, .startingAsChild, .cutOffTurn: .otherChange
        case .agents: .agents
        case .backgroundWork: .backgroundWork
        case .sideChat, .codexTurn, .sessionJobs, .processes, .childStartWaiting, .childTasks, .sessionJobRelaunch,
             .limitContinue: nil
        }
    }

    static func accountMoveWaits(heldMessagesGoAfter: Bool) -> [TaskBlocker] {
        heldMessagesGoAfter ? accountMoveWaitsSendingHeldMessagesAfter : accountMoveWaitsHoldingMessages
    }

    private static let accountMoveWaitsHoldingMessages = ordered(byAccountMoveWait: false)
    private static let accountMoveWaitsSendingHeldMessagesAfter = ordered(byAccountMoveWait: true)

    private static func ordered(byAccountMoveWait heldMessagesGoAfter: Bool) -> [TaskBlocker] {
        AccountMoveBlocker.allCases.flatMap { wait in
            allCases.filter { $0.accountMoveWait(heldMessagesGoAfter: heldMessagesGoAfter) == wait }
        }
    }

    static let holdingOffAutomaticMoves = allCases.filter {
        [.turn, .otherChange].contains($0.accountMoveWait(heldMessagesGoAfter: true))
    }

    var holdsOffSends: Bool {
        switch self {
        case .messageOnItsWay, .edit, .conversationChange, .accountSwitch: true
        case .sideChat, .turn, .codexTurn, .shellCommand, .request, .queuedMessages, .shellOutput, .backgroundWork,
             .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .change, .runtimeStarting,
             .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let holdingOffSends = allCases.filter(\.holdsOffSends)

    var holdsOffContinuations: Bool {
        switch self {
        case .turn, .edit, .conversationChange, .accountSwitch: true
        case .sideChat, .codexTurn, .shellCommand, .request, .queuedMessages, .messageOnItsWay, .shellOutput,
             .backgroundWork, .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .change,
             .runtimeStarting, .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let holdingOffContinuations = allCases.filter(\.holdsOffContinuations)

    var keepsTaskAtWork: Bool {
        switch self {
        case .turn, .queuedMessages, .messageOnItsWay, .startingAsChild: true
        case .sideChat, .codexTurn, .shellCommand, .request, .shellOutput, .backgroundWork, .sessionJobs, .processes,
             .agents, .childStartWaiting, .childTasks, .edit, .conversationChange, .accountSwitch, .change,
             .runtimeStarting, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let keepingTaskAtWork = allCases.filter(\.keepsTaskAtWork)

    var holdsOffTurnEndReport: Bool {
        switch self {
        case .turn, .codexTurn, .shellCommand, .request, .messageOnItsWay, .shellOutput, .backgroundWork,
             .agents, .childStartWaiting, .childTasks, .conversationChange, .accountSwitch,
             .runtimeStarting, .startingAsChild, .cutOffTurn:
            true
        case .sideChat, .queuedMessages, .sessionJobs, .processes, .edit, .change,
             .sessionJobRelaunch, .limitContinue:
            false
        }
    }

    static let holdingOffTurnEndReport = allCases.filter(\.holdsOffTurnEndReport)

    var turnsBackTaskMessage: String? {
        switch self {
        case .edit: "the person is editing a message in that task."
        case .conversationChange, .accountSwitch: "that task is changing (an account switch or an edit); try again shortly."
        case .sideChat, .turn, .codexTurn, .shellCommand, .request, .queuedMessages, .messageOnItsWay, .shellOutput,
             .backgroundWork, .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .change,
             .runtimeStarting, .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: nil
        }
    }

    static let turningBackTaskMessages = allCases.filter { $0.turnsBackTaskMessage != nil }

    static let holdingOffSessionJobRelaunches = allCases.filter {
        $0.holdsOffContinuations || $0 == .queuedMessages || $0 == .shellOutput
    }

    var holdsOffActions: Bool {
        switch self {
        case .conversationChange, .accountSwitch: true
        case .sideChat, .turn, .codexTurn, .shellCommand, .request, .queuedMessages, .messageOnItsWay, .shellOutput,
             .backgroundWork, .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .edit, .change,
             .runtimeStarting, .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let holdingOffActions = allCases.filter(\.holdsOffActions)

    var holdsOffRuntimeUse: Bool {
        switch self {
        case .accountSwitch: true
        case .conversationChange, .sideChat, .turn, .codexTurn, .shellCommand, .request, .queuedMessages, .messageOnItsWay, .shellOutput,
             .backgroundWork, .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .edit, .change,
             .runtimeStarting, .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let holdingOffRuntimeUse = allCases.filter(\.holdsOffRuntimeUse)

    var holdsOffConversationUse: Bool {
        switch self {
        case .conversationChange: true
        case .accountSwitch, .sideChat, .turn, .codexTurn, .shellCommand, .request, .queuedMessages, .messageOnItsWay, .shellOutput,
             .backgroundWork, .sessionJobs, .processes, .agents, .childStartWaiting, .childTasks, .edit, .change,
             .runtimeStarting, .startingAsChild, .cutOffTurn, .sessionJobRelaunch, .limitContinue: false
        }
    }

    static let holdingOffConversationUse = allCases.filter(\.holdsOffConversationUse)

    var memorySaverWord: String? {
        switch self {
        case .sideChat: "side chat"
        case .turn, .codexTurn, .shellCommand: "turn"
        case .request: "question"
        case .queuedMessages, .messageOnItsWay, .shellOutput: "queued"
        case .backgroundWork: "background"
        case .sessionJobs: "schedule"
        case .processes: "processes"
        case .agents, .childStartWaiting, .childTasks: "children"
        case .edit, .conversationChange, .accountSwitch, .change, .runtimeStarting: "changing"
        case .cutOffTurn, .sessionJobRelaunch, .limitContinue: "continuing"
        case .startingAsChild: nil
        }
    }

    static let keepingRuntime = allCases.filter { $0.memorySaverWord != nil }
}
