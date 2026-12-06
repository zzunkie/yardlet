import Foundation
import YardletRemote

@MainActor
final class RemoteImagePreviews {
    typealias Make = @Sendable (_ url: URL, _ maximumSide: Int) async -> Data?

    struct Asker: Hashable {
        let taskID: UUID
        let turnID: String
    }

    static let maximumSide = 480
    static let keptCount = 200

    private let make: Make
    private var made: [URL: Data] = [:]
    private var unreadable: Set<URL> = []
    private var waiting: [URL: Set<Asker>] = [:]
    var onReady: (Set<Asker>) -> Void = { _ in }

    init(make: @escaping Make) {
        self.make = make
    }

    func preview(_ url: URL, for asker: Asker) -> Data? {
        guard url.isFileURL || url.scheme == "data", !unreadable.contains(url) else { return nil }
        if let data = made[url] { return data }
        let isNew = waiting[url] == nil
        waiting[url, default: []].insert(asker)
        if isNew {
            let make = self.make
            Task { [weak self] in
                let data = await make(url, Self.maximumSide)
                self?.finish(url, data)
            }
        }
        return nil
    }

    func removeAll() {
        made = [:]
        unreadable = []
    }

    private func finish(_ url: URL, _ data: Data?) {
        if made.count >= Self.keptCount { made = [:] }
        if let data { made[url] = data } else { unreadable.insert(url) }
        let askers = waiting.removeValue(forKey: url) ?? []
        if data != nil, !askers.isEmpty { onReady(askers) }
    }
}
