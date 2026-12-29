import Foundation
import YardletRemote

@MainActor
final class RemoteHomeCommands {
    static let lifetime: TimeInterval = 30
    static let maxPlaces = 32

    private var kept: [String: (at: Date, commands: [RemoteComposerCommand])] = [:]
    private var reads: [String: Task<Void, Never>] = [:]

    func commands(for place: String, atMost limit: TimeInterval?,
                  read: @escaping @MainActor () async -> [RemoteComposerCommand]?) async -> [RemoteComposerCommand]? {
        if let known = kept[place], Date().timeIntervalSince(known.at) < Self.lifetime { return known.commands }
        let reading = reads[place] ?? Task {
            if let commands = await read() {
                if kept.count >= Self.maxPlaces { kept.removeAll() }
                kept[place] = (Date(), commands)
            }
            reads[place] = nil
        }
        reads[place] = reading
        if let limit {
            await RemoteServer.waitAtMost(limit) { await reading.value }
        } else {
            await reading.value
        }
        return kept[place]?.commands
    }
}
