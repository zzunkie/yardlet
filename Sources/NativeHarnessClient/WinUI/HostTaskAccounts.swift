import Foundation
import YardletRemote

@MainActor
final class HostTaskAccounts {
    private(set) var accounts: [RemoteAccount]?
    private(set) var isReading = false
    private(set) var isChoosing = false
    var onChange: () -> Void = {}
    private let model: RemoteHostModel
    private let taskID: String
    private var readProblem: String?
    private var choiceProblem: String?

    init(model: RemoteHostModel, taskID: String) {
        self.model = model
        self.taskID = taskID
    }

    var problem: String? { choiceProblem ?? readProblem }
    var isLoading: Bool { accounts == nil && readProblem == nil }

    func read(refresh: Bool) async {
        guard !isReading else { return }
        isReading = true
        if refresh {
            readProblem = nil
            choiceProblem = nil
        }
        onChange()
        do {
            accounts = try await model.readTaskAccounts(taskID, refresh: refresh)
            readProblem = nil
        } catch {
            readProblem = RemoteHostModel.message(for: error, host: model.name)
        }
        isReading = false
        onChange()
    }

    func choose(_ id: String) async -> Bool {
        guard !isChoosing else { return false }
        isChoosing = true
        choiceProblem = nil
        onChange()
        let isTaken = await model.chooseTaskAccount(id, taskID: taskID)
        if !isTaken { choiceProblem = model.commandError }
        isChoosing = false
        onChange()
        if !isTaken { await read(refresh: false) }
        return isTaken
    }
}
