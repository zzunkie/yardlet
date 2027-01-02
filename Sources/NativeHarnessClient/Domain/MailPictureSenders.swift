import Foundation

struct MailPictureSendersStore {
    static let baseKey = "Yardlet.mailPictureSenders"
    static let limit = 1_000

    let defaults: UserDefaults?
    var host: String? = nil

    var key: String { host.map { Self.baseKey + "." + $0 } ?? Self.baseKey }

    static func address(_ text: String) -> String? { MailFavorite.address(text)?.lowercased() }

    func load() -> [UUID: [String]] {
        guard let saved = defaults?.dictionary(forKey: key) else { return [:] }
        var senders: [UUID: [String]] = [:]
        for (id, list) in saved {
            guard let id = UUID(uuidString: id), let list = list as? [String] else { continue }
            let kept = Self.checked(list)
            if !kept.isEmpty { senders[id] = kept }
        }
        return senders
    }

    func save(_ senders: [UUID: [String]]) {
        guard let defaults else { return }
        let kept = senders.filter { !$0.value.isEmpty }
        if kept.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, $0.value) }), forKey: key)
        }
    }

    static func checked(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return Array(list.compactMap(address).filter { seen.insert($0).inserted }.suffix(limit))
    }
}
