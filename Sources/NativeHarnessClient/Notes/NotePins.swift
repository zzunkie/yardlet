import Foundation

enum NotePins {
    static let key = "YardletNotePins"

    static func pinned(in defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func isPinned(_ name: String, in defaults: UserDefaults) -> Bool {
        index(of: name, in: pinned(in: defaults)) != nil
    }

    static func toggle(_ name: String, in defaults: UserDefaults) {
        var names = pinned(in: defaults)
        if let index = index(of: name, in: names) { names.remove(at: index) } else { names.insert(name, at: 0) }
        store(names, in: defaults)
    }

    static func rename(_ name: String, to next: String, in defaults: UserDefaults) {
        let names = pinned(in: defaults)
        guard index(of: name, in: names) != nil else { return }
        store(names.map { NoteKey($0) == NoteKey(name) ? next : $0 }, in: defaults)
    }

    static func forget(_ name: String, in defaults: UserDefaults) {
        let names = pinned(in: defaults)
        guard index(of: name, in: names) != nil else { return }
        store(names.filter { NoteKey($0) != NoteKey(name) }, in: defaults)
    }

    static func ordered(_ notes: [NoteSummary], pinned: [String]) -> (pinned: [NoteSummary], recent: [NoteSummary]) {
        let byName = Dictionary(notes.map { (NoteKey($0.name), $0) }, uniquingKeysWith: { first, _ in first })
        let pinnedNotes = pinned.compactMap { byName[NoteKey($0)] }
        let pinnedNames = Set(pinnedNotes.map { NoteKey($0.name) })
        return (pinnedNotes, notes.filter { !pinnedNames.contains(NoteKey($0.name)) })
    }

    private static func index(of name: String, in names: [String]) -> Int? {
        names.firstIndex { NoteKey($0) == NoteKey(name) }
    }

    private static func store(_ names: [String], in defaults: UserDefaults) {
        if names.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(names, forKey: key) }
    }
}
