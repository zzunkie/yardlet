import Foundation

struct SavedEntry<Entry: Decodable>: Decodable {
    let entry: Entry?

    init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }

    static func readable(in list: Data) -> [Entry] {
        ((try? JSONDecoder().decode([Self].self, from: list)) ?? []).compactMap(\.entry)
    }

    static func readable(byTask map: Data) -> [UUID: Entry] {
        let saved = (try? JSONDecoder().decode([String: Self].self, from: map)) ?? [:]
        return saved.reduce(into: [:]) { found, pair in
            guard let id = UUID(uuidString: pair.key), let entry = pair.value.entry else { return }
            found[id] = entry
        }
    }
}

struct SavedEntries<Entry: Decodable>: Decodable {
    let entries: [Entry]
    let isWhole: Bool

    init(from decoder: any Decoder) throws {
        let saved = try [SavedEntry<Entry>](from: decoder)
        entries = saved.compactMap(\.entry)
        isWhole = entries.count == saved.count
    }
}

struct SavedEntriesByID<Entry: Decodable>: Decodable {
    let entries: [UUID: Entry]
    let isWhole: Bool

    init(from decoder: any Decoder) throws {
        var list = try decoder.unkeyedContainer()
        var found: [UUID: Entry] = [:], isWhole = true
        while !list.isAtEnd {
            let id = try list.decode(SavedEntry<UUID>.self).entry
            let entry = list.isAtEnd ? nil : try list.decode(SavedEntry<Entry>.self).entry
            if let id, let entry { found[id] = entry } else { isWhole = false }
        }
        entries = found
        self.isWhole = isWhole
    }
}
