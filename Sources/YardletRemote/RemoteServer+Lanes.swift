import Foundation

enum RemoteRequestLane: Hashable, Sendable {
    case task(String)
    case turns(String)
    case accountMoves(String)
    case controls(String)
    case history(String)
    case rail(String)
    case railAction(String)
    case review(String)
    case files(String)
    case changes(String)
    case projectFiles(String)
    case subtasks(String)
    case rewind(String)
    case newTask(String?)
    case projects
    case archive
    case options
    case accounts
    case schedules
    case mail
    case mailFiles
    case calendar
    case mailCalendar
}

struct RemoteServerLane {
    var number: Int
    var last: Task<Void, Never>
}

extension RemoteRequest {
    var lane: RemoteRequestLane? {
        switch self {
        case .ping, .snapshot, .presence, .registerPush, .unregisterPush, .forgetDevice, .answerLink, .revealLink,
             .uploadFile, .connectorSetup, .mailCalendarState, .mailCalendarV2State: nil
        case .subscribeTask, .unsubscribeTask, .markRead, .setPinned, .itemDetail, .composerState: nil
        case .watchTab, .unwatchTab, .tabFrameAck, .tabInput, .openTab, .closeTab, .answerTabPermission, .takeTabControl, .cancelTabPrint: nil
        case .setHostAccount, .setHostHarnessRuntime, .setHostConnector, .hostConnectorAction, .hostSettings, .setHostSetting,
             .saveHostInstructions, .hostCLIUpdate: nil
        case .openTerminal, .terminalInput, .terminalResize, .terminalStatus, .closeTerminal, .terminalOutputAck: nil
        case let .sendMessage(id, _, _, _, _, _), let .answerApproval(id, _, _, _), let .stopTurn(id), let .answerQuestion(id, _, _),
             let .reviewPlan(id, _, _, _), let .continueWithAccount(id, _), let .cancelAccountMove(id), let .nextStep(id, _, _, _),
             let .setAutoContinue(id, _), let .actOnQueued(id, _, _), let .answerHandoff(id, _, _), let .fillCode(id, _, _, _),
             let .chooseAnswer(id, _, _, _, _), let .actOnSuggestion(id, _, _, _), let .taskAction(id, _), let .archiveTask(id),
             let .openOriginalConversation(id), let .setTaskSetting(id, _, _, _), let .composerAction(id, _, _, _),
             let .runComposerCommand(id, _, _), let .editMessage(id, _, _), let .forkTask(id, _, _): .task(id)
        case let .harnessSwitch(id, action): action.isCommand ? .task(id) : .controls(id)
        case let .subtask(id, _, stop): stop ? .task(id) : .subtasks(id)
        case let .fileRewind(id, action, _, _, _): action == .restore ? .task(id) : .rewind(id)
        case let .taskSettings(id, _, _), let .composerCommands(id): .controls(id)
        case let .loadOlder(id, _): .history(id)
        case let .taskRail(id, _): .rail(id)
        case let .railAction(id, _, _, _): .railAction(id)
        case let .readReview(id, _), let .writeReview(id, _, _): .review(id)
        case let .taskOutputs(id), let .readFile(id, _, _), let .workspaceFiles(id), let .writeFile(id, _, _, _): .files(id)
        case let .projectWorkspaceFiles(id): .projectFiles(id)
        case let .createTask(start): .newTask(start.clientMessageID)
        case .projectAction: .projects
        case .archivedTasks: .archive
        case .newTaskOptions, .suggestionOptions, .scheduledTaskOptions: .options
        case .hostAccounts, .taskAccounts, .limitAccounts, .usageReset, .useUsageReset: .accounts
        case .scheduledTasks, .saveScheduledTask, .deleteScheduledTasks, .runScheduledTask, .setScheduledTaskEnabled: .schedules
        case .mail("attachment", _, _): .mailFiles
        case .mail: .mail
        case .calendar: .calendar
        case .mailCalendarV2: .mailCalendar
        }
    }

    var changesFiles: RemoteRequestLane? {
        switch self {
        case let .writeFile(id, _, _, _): .changes(id)
        case let .writeReview(id, change, _): change.action == .discard ? .changes(id) : nil
        case let .fileRewind(id, action, _, _, _): action == .restore ? .changes(id) : nil
        default: nil
        }
    }

    var begins: [RemoteRequestLane] {
        switch self {
        case let .sendMessage(id, _, _, _, _, _), let .answerApproval(id, _, _, _), let .answerQuestion(id, _, _),
             let .reviewPlan(id, _, _, _), let .chooseAnswer(id, _, _, _, _), let .nextStep(id, _, _, _),
             let .setAutoContinue(id, _), let .actOnQueued(id, _, _), let .actOnSuggestion(id, _, _, _),
             let .editMessage(id, _, _): [.turns(id)]
        case let .composerAction(id, action, _, _): ["resume", "retry"].contains(action) ? [.turns(id)] : []
        case let .runComposerCommand(id, name, _): ["clear", "fork", "new"].contains(name) ? [] : [.turns(id)]
        case let .continueWithAccount(id, _): [.turns(id), .accountMoves(id)]
        case let .taskAction(id, action): action.kind == .chooseAccount ? [.accountMoves(id)] : []
        default: []
        }
    }

    var follows: [RemoteRequestLane] {
        switch self {
        case let .stopTurn(id): return [.turns(id)]
        case let .cancelAccountMove(id): return [.accountMoves(id)]
        case .subtask(_, _, stop: true): return []
        default:
            if case let .task(id)? = lane { return [.task(id), .changes(id)] }
            return [lane, changesFiles].compactMap { $0 }
        }
    }
}

extension RemoteServer {
    static let maxRequestsBeside = 32

    func answer(_ envelope: RemoteRequestEnvelope, of connection: Connection, in lane: RemoteRequestLane, bytes: Int,
                on id: UUID) async {
        let request = envelope.request
        let earlier = request.follows.compactMap { connections[id]?.lanes[$0]?.last }
        guard let beside = connections[id], beside.requestsBeside < Self.maxRequestsBeside,
              beside.bytesBeside + bytes <= RemoteProtocol.maxQueuedBytes else {
            return await answer(envelope, of: connection, after: earlier, on: id)
        }
        laneNumber += 1
        let number = laneNumber, lanes = [lane] + request.begins + [request.changesFiles].compactMap { $0 }
        let overtaken = connections[id]?.lanes[lane]?.last
        connections[id]?.requestsBeside += 1
        connections[id]?.bytesBeside += bytes
        let last = Task {
            await self.answer(envelope, of: connection, after: earlier, on: id)
            await overtaken?.value
            self.left(lanes, number: number, bytes: bytes, on: id)
        }
        for lane in lanes { connections[id]?.lanes[lane] = RemoteServerLane(number: number, last: last) }
    }

    private func answer(_ envelope: RemoteRequestEnvelope, of connection: Connection, after earlier: [Task<Void, Never>],
                        on id: UUID) async {
        for request in earlier { await request.value }
        if connections[id] == nil {
            guard earlier.isEmpty else { return }
        } else if refuses(envelope, of: connection, on: id) {
            return
        }
        await answer(envelope, of: connection, on: id)
    }

    private func left(_ lanes: [RemoteRequestLane], number: Int, bytes: Int, on id: UUID) {
        guard let connection = connections[id] else { return }
        connections[id]?.requestsBeside -= 1
        connections[id]?.bytesBeside -= bytes
        for lane in lanes where connection.lanes[lane]?.number == number { connections[id]?.lanes[lane] = nil }
    }
}
