import Foundation

struct MailFolderIndex: Equatable {
    let byID: [String: MailFolder]
    let byRole: [MailFolderRole: MailFolder]

    init(_ folders: [MailFolder]) {
        byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        byRole = Dictionary(folders.map { ($0.role, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

struct MailChangedPlaces {
    private var folders: Set<String> = []
    private var others: [(change: MailThreadChange, bothEnds: Bool)] = []

    mutating func add(_ changes: Set<MailThreadChange>, bothEnds: Bool) {
        for change in changes {
            if case let .moved(from, to) = change {
                folders.insert(to)
                if bothEnds { folders.insert(from) }
            } else {
                others.append((change, bothEnds))
            }
        }
    }

    func contains(_ folder: MailFolder) -> Bool {
        folders.contains(folder.id) || others.contains { change, bothEnds in
            change.arrives(at: folder.role, folder.id) || bothEnds && change.leaves(folder.role, folder.id)
        }
    }
}
