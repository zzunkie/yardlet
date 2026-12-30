import Foundation
import Synchronization

final class RemotePictureLinks: Sendable {
    static let shared = RemotePictureLinks()

    private struct Kept {
        var links: [Picture: URL] = [:]
        var order: [Picture] = []
        var made = 0
    }

    private struct Picture: Hashable {
        let type: String
        let data: Data
    }

    private let limit: Int
    private let kept = Mutex(Kept())

    init(limit: Int = 48) {
        self.limit = limit
    }

    var made: Int { kept.withLock { $0.made } }

    func link(to data: Data, type: String) -> URL? {
        let picture = Picture(type: type, data: data)
        if let link = kept.withLock({ $0.links[picture] }) { return link }
        guard let link = URL(string: "data:\(type);base64,\(data.base64EncodedString())") else { return nil }
        kept.withLock { kept in
            kept.made += 1
            guard kept.links.updateValue(link, forKey: picture) == nil else { return }
            kept.order.append(picture)
            if kept.order.count > limit { kept.links[kept.order.removeFirst()] = nil }
        }
        return link
    }
}
