import Foundation

extension RemoteServer {
    func harnessSwitch(_ requestID: String, request: RemoteRequest, taskID: String, _ action: RemoteHarnessSwitchAction,
                       on id: UUID) async {
        let mayElevate = self.mayElevate(on: id)
        guard action.isCommand else {
            switch await bridge.harnessSwitch(taskID: taskID, action, mayElevate: mayElevate) {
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
            switch await self.bridge.harnessSwitch(taskID: taskID, action, mayElevate: mayElevate) {
            case let .success(made):
                answer = made
                return nil
            case let .failure(error):
                return error
            }
        } answer: { response in
            response.composerState = answer?.state
            response.returnedMessage = answer?.returnedMessage
        }
    }
}
