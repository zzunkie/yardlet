import Foundation

public struct RemoteHarnessSwitchPermit: Sendable {
    public enum Grant: Equatable, Sendable {
        case none
        case basic
        case elevated
    }

    public let read: @Sendable () async -> Grant

    public init(read: @escaping @Sendable () async -> Grant) { self.read = read }
}

extension RemoteServer {
    func harnessSwitch(_ requestID: String, request: RemoteRequest, taskID: String, _ action: RemoteHarnessSwitchAction,
                       on id: UUID) async {
        let permit = harnessSwitchPermit(on: id)
        guard action.isCommand else {
            switch await bridge.harnessSwitch(taskID: taskID, action, permit: permit) {
            case let .success(answer):
                var response = RemoteResponse(re: requestID)
                response.switchPreview = answer.preview
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(requestID, error), to: id)
            }
            return
        }
        var answer: RemoteHarnessSwitchAnswer?
        await command(requestID, request: request, on: id) {
            switch await self.bridge.harnessSwitch(taskID: taskID, action, permit: permit) {
            case let .success(made):
                answer = made
                return nil
            case let .failure(error):
                return error
            }
        } answer: { response in
            response.composerState = answer?.state.map { self.shown($0, on: id) }
            response.returnedMessage = answer?.returnedMessage
        }
    }

    func shown(_ state: RemoteComposerState, on id: UUID) -> RemoteComposerState {
        guard state.harnessSwitch != nil, permissionError(.terminal, on: id) != nil else { return state }
        var state = state
        state.harnessSwitch?.blockWhatNeedsTerminal()
        return state
    }

    func tellHarnessSwitchPermission(of deviceID: String) {
        for (id, connection) in connections where connection.deviceID == deviceID {
            for taskID in connection.followsSettings {
                var event = RemoteEvent(.taskSettingsChanged)
                event.composerChanged = true
                event.taskId = taskID
                send(event, to: id)
            }
        }
    }

    private func harnessSwitchPermit(on id: UUID) -> RemoteHarnessSwitchPermit {
        guard let deviceID = connections[id]?.deviceID else { return RemoteHarnessSwitchPermit { .none } }
        return RemoteHarnessSwitchPermit { [weak self] in await self?.harnessSwitchGrant(of: deviceID) ?? .none }
    }
}
