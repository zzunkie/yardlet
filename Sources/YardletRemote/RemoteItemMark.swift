import Crypto
import Foundation

public enum RemoteItemMark {
    public static func mark(of item: RemoteItem) -> String? {
        guard let json = try? RemoteJSON.encoder.encode(item) else { return nil }
        return RemoteEncoding.base64url(Data(SHA256.hash(data: json).prefix(12)))
    }

    public static func lighter(_ page: [RemoteItem], have: [String: String]?) -> (items: [RemoteItem], order: [String])? {
        guard let have, !have.isEmpty, have.count <= RemoteProtocol.maxHeldItems else { return nil }
        let order = page.map(\.id)
        guard Set(order).count == order.count else { return nil }
        let items = page.filter { item in
            guard let held = have[item.id] else { return true }
            return held != mark(of: item)
        }
        return items.count < page.count ? (items, order) : nil
    }
}

public struct RemoteHeldItems: Sendable {
    private let items: [String: RemoteItem]

    public init(_ items: [RemoteItem]) {
        self.items = Dictionary(items.suffix(RemoteProtocol.maxHeldItems).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    }

    public func marks() -> [String: String]? {
        items.isEmpty ? nil : items.compactMapValues(RemoteItemMark.mark)
    }

    public func page(_ sent: [RemoteItem], order: [String]?) -> [RemoteItem]? {
        guard let order else { return sent }
        let named = Set(order), arrived = Dictionary(sent.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        guard named.count == order.count, arrived.count == sent.count, arrived.keys.allSatisfy(named.contains) else { return nil }
        let page = order.compactMap { arrived[$0] ?? items[$0] }
        return page.count == order.count ? page : nil
    }
}
