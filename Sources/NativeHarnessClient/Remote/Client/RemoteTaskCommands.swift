import Foundation
import YardletRemote

@MainActor
final class RemoteTaskCommands {
    typealias Load = @MainActor (_ taskID: String) async -> [RemoteComposerCommand]?

    private(set) var listed: [RemoteComposerCommand]?
    var onChange: () -> Void = {}
    private let load: Load
    private var taskID: String?
    private var generation = 0
    private var isReading = false
    private var asksAgain = false

    init(load: @escaping Load) {
        self.load = load
    }

    var rows: [ProviderComposerCommand] {
        (listed ?? []).map { command in
            ProviderComposerCommand(name: command.name, description: command.description ?? "",
                                    argumentHint: command.argumentHint ?? "", builtin: true, title: command.title,
                                    group: command.group)
        }
    }

    func show(_ taskID: String?) {
        guard taskID != self.taskID else { return }
        self.taskID = taskID
        generation += 1
        isReading = false
        asksAgain = false
        listed = nil
    }

    func read() async {
        guard let taskID else { return }
        guard !isReading else {
            asksAgain = true
            return
        }
        let current = generation
        isReading = true
        var answer: [RemoteComposerCommand]?
        repeat {
            asksAgain = false
            answer = await load(taskID)
            guard current == generation else { return }
        } while answer == nil && asksAgain
        isReading = false
        guard let answer, answer != listed else { return }
        listed = answer
        onChange()
    }
}
