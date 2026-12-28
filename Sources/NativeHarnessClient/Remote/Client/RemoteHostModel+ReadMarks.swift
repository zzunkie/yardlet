import Foundation
import YardletRemote

extension RemoteHostModel {
    func markRead(_ taskIDs: [String]) {
        guard isConnected else {
            commandError = Self.message(for: Self.notConnected, host: name)
            return
        }
        for taskID in taskIDs {
            if let task = self.task(taskID) { readMarks.ask(task) }
        }
        sendReadMarks()
    }

    func readShown() {
        guard isConnected, isListCurrent, !readMarks.unseen.isEmpty else { return }
        let seen = readMarks.unseen.filter { currentConversations.contains($0) && isShowingTaskInFront($0) }
        guard !seen.isEmpty else { return }
        for taskID in seen {
            if let task = self.task(taskID) { readMarks.ask(task) }
        }
        sendReadMarks()
    }

    func sendReadMarks() {
        guard readMarking == nil, isConnected, isListCurrent else { return }
        readMarking = Task { [weak self] in
            while let pause = await self?.sendNextReadMark() {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    private func sendNextReadMark() async -> TimeInterval? {
        guard isConnected, isListCurrent else {
            readMarking = nil
            return nil
        }
        switch readMarks.next(in: tasks) {
        case .done:
            readMarking = nil
            return nil
        case let .wait(seconds):
            return seconds
        case let .send(mark):
            let response = await response(to: .markRead(taskID: mark.taskID))
            readMarks.answered(response.error == Self.notConnected ? .lost
                : response.error?.code == .rateLimited ? .refusedForNow : .settled)
            return 0
        }
    }
}
