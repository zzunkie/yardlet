import Foundation
import YardletRemote

@MainActor
final class RemoteHomeCommands {
    static let lifetime: TimeInterval = 30
    static let maxPlaces = 32
    static let patience: TimeInterval = 180

    private struct Reading {
        let id: UUID
        let began = Date()
        let task: Task<Void, Never>
        var isSlow = false
    }

    private var kept: [String: (at: Date, commands: [RemoteComposerCommand])] = [:]
    private var reads: [String: Reading] = [:]

    func offers(_ name: String, for place: String) -> Bool {
        kept[place]?.commands.contains { $0.name == name } == true
    }

    func commands(for place: String, atMost limit: TimeInterval?, patience: TimeInterval = RemoteHomeCommands.patience,
                  read: @escaping @MainActor () async -> [RemoteComposerCommand]?) async -> [RemoteComposerCommand]? {
        if let known = kept[place], Date().timeIntervalSince(known.at) < Self.lifetime { return known.commands }
        let reading = reading(for: place, patience: patience, read: read)
        if let limit {
            if reading.isSlow { return kept[place]?.commands }
            await RemoteServer.waitAtMost(limit) { await reading.task.value }
            if reads[place]?.id == reading.id { reads[place]?.isSlow = true }
        } else {
            await reading.task.value
        }
        return kept[place]?.commands
    }

    private func reading(for place: String, patience: TimeInterval,
                         read: @escaping @MainActor () async -> [RemoteComposerCommand]?) -> Reading {
        if let known = reads[place], Date().timeIntervalSince(known.began) < patience { return known }
        let id = UUID()
        let reading = Reading(id: id, task: Task {
            let commands = await read()
            guard reads[place]?.id == id else { return }
            reads[place] = nil
            guard let commands else { return }
            if kept.count >= Self.maxPlaces { kept.removeAll() }
            kept[place] = (Date(), commands)
        })
        reads[place] = reading
        return reading
    }
}
