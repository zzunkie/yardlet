import Foundation

enum NotePins {
    static let key = "YardletNotePins"

    static func pinned(in defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func isPinned(_ name: String, in defaults: UserDefaults) -> Bool {
        pinned(in: defaults).contains(name)
    }

    static func toggle(_ name: String, in defaults: UserDefaults) {
        var names = pinned(in: defaults)
        if let index = names.firstIndex(of: name) { names.remove(at: index) } else { names.insert(name, at: 0) }
        store(names, in: defaults)
    }

    static func rename(_ name: String, to next: String, in defaults: UserDefaults) {
        let names = pinned(in: defaults)
        guard names.contains(name) else { return }
        store(names.map { $0 == name ? next : $0 }, in: defaults)
    }

    static func forget(_ name: String, in defaults: UserDefaults) {
        let names = pinned(in: defaults)
        guard names.contains(name) else { return }
        store(names.filter { $0 != name }, in: defaults)
    }

    static func ordered(_ notes: [NoteSummary], pinned: [String]) -> (pinned: [NoteSummary], recent: [NoteSummary]) {
        let byName = Dictionary(notes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let pinnedNotes = pinned.compactMap { byName[$0] }
        let pinnedNames = Set(pinnedNotes.map(\.name))
        return (pinnedNotes, notes.filter { !pinnedNames.contains($0.name) })
    }

    private static func store(_ names: [String], in defaults: UserDefaults) {
        if names.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(names, forKey: key) }
    }
}
