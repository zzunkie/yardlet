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
