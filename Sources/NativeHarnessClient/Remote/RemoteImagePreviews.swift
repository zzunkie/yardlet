import Foundation
import YardletRemote

enum RemotePicture: Hashable, Sendable {
    case address(URL)
    case inline(Data, mimeType: String)

    var canBeMade: Bool {
        switch self {
        case let .address(url): url.isFileURL || url.scheme == "data"
        case .inline: true
        }
    }

    func url() async -> URL? {
        switch self {
        case let .address(url): url
        case let .inline(data, mimeType):
            await Task.detached(priority: .utility) {
                URL(string: "data:\(mimeType);base64,\(data.base64EncodedString())")
            }.value
        }
    }
}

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
    private var made: [RemotePicture: Data] = [:]
    private var unreadable: Set<RemotePicture> = []
    private var waiting: [RemotePicture: Set<Asker>] = [:]
    var onReady: (Set<Asker>) -> Void = { _ in }

    init(make: @escaping Make) {
        self.make = make
    }

    func preview(_ picture: RemotePicture, for asker: Asker) -> Data? {
        guard picture.canBeMade, !unreadable.contains(picture) else { return nil }
        if let data = made[picture] { return data }
        let isNew = waiting[picture] == nil
        waiting[picture, default: []].insert(asker)
        if isNew {
            let make = self.make
            Task { [weak self] in
                var data: Data?
                if let url = await picture.url() { data = await make(url, Self.maximumSide) }
                self?.finish(picture, data)
            }
        }
        return nil
    }

    func removeAll() {
        made = [:]
        unreadable = []
    }

    private func finish(_ picture: RemotePicture, _ data: Data?) {
        if made.count >= Self.keptCount { made = [:] }
        if let data { made[picture] = data } else { unreadable.insert(picture) }
        let askers = waiting.removeValue(forKey: picture) ?? []
        if data != nil, !askers.isEmpty { onReady(askers) }
    }
}
