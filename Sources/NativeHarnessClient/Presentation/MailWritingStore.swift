import Foundation

struct MailWriting: Codable, Equatable, Sendable {
    var composition: MailComposition
    var failure: String?
    var wasLeaving = false
}

@MainActor
final class MailWritingStore {
    private enum Hold { case open, closing }

    static let fileName = "mail.json"
    private(set) var kept: [MailWriting] = []
    private var holds: [UUID: Hold] = [:]
    private var file: URL?
    private var isUnread = false

    func restore(from folder: URL?) {
        guard file == nil, let folder else { return }
        let file = folder.appending(path: Self.fileName)
        self.file = file
        takeSaved()
        guard isUnread else { return }
        Task { [weak self] in
            while let self, self.isUnread, self.file != nil {
                await StateFile.waitUntilReadable(file)
                self.save()
            }
        }
    }

    private func takeSaved() {
        guard let file else { return }
        do {
            let read = try StateFile.readUnlessHeld(file) {
                StateFile.entries(try JSONDecoder().decode(SavedEntries<MailWriting>.self, from: $0), of: file)
            } ?? []
            isUnread = false
            let known = Set(kept.map(\.composition.id))
            kept = read.filter { !known.contains($0.composition.id) } + kept
        } catch {
            isUnread = true
        }
    }

    func stopSaving() {
        file = nil
    }

    func keep(_ composition: MailComposition, failure: String? = nil, wasLeaving: Bool = false, isClosing: Bool = false,
              isOpen: Bool = false) {
        kept.removeAll { $0.composition.id == composition.id }
        kept.append(MailWriting(composition: composition, failure: failure, wasLeaving: wasLeaving))
        holds[composition.id] = isClosing ? .closing : isOpen ? .open : nil
        save()
    }

    func waits(for accounts: Set<UUID>) -> Bool {
        kept.contains { isFree($0, for: accounts) }
    }

    func take(for accounts: Set<UUID>, draft: MailComposition? = nil) -> MailWriting? {
        guard let writing = kept.first(where: { writing in
            isFree(writing, for: accounts) && draft.map { Self.isSame(writing.composition, $0) } ?? true
        }) else { return nil }
        holds[writing.composition.id] = .open
        return writing
    }

    func holds(draft: MailComposition) -> Bool {
        kept.contains { Self.isSame($0.composition, draft) }
    }

    func isOpen(draft: MailComposition) -> Bool {
        kept.contains { Self.isSame($0.composition, draft) && holds[$0.composition.id] == .open }
    }

    static func isSame(_ writing: MailComposition, _ draft: MailComposition) -> Bool {
        writing.draftID == draft.draftID && writing.accountID == draft.accountID
    }

    func letGo(_ id: UUID) {
        holds[id] = nil
    }

    func saved(_ composition: MailComposition) {
        guard let index = kept.firstIndex(where: { $0.composition.id == composition.id }) else { return }
        guard holds[composition.id] != .open, kept[index].composition.content != composition.content else {
            return forget(composition.id)
        }
        guard kept[index].composition.accountID == composition.accountID else { return }
        kept[index].composition.draftID = composition.draftID
        kept[index].composition.savedFiles = composition.savedFiles
        save()
    }

    func forget(_ id: UUID) {
        holds[id] = nil
        forget { $0.composition.id == id }
    }

    func forgetAccounts(except known: Set<UUID>) {
        forget { !known.contains($0.composition.accountID) }
    }

    private func forget(_ isGone: (MailWriting) -> Bool) {
        let left = kept.filter { !isGone($0) }
        guard left.count != kept.count else { return }
        kept = left
        save()
    }

    private func isFree(_ writing: MailWriting, for accounts: Set<UUID>) -> Bool {
        accounts.contains(writing.composition.accountID) && holds[writing.composition.id] == nil
    }

    private func save() {
        guard let file else { return }
        if isUnread, !StateFile.isHeld(file) { takeSaved() }
        guard !isUnread else { return StateFile.report(file, saved: false) }
        let kept = kept
        StateFile.save(file, isPrivate: true) { kept.isEmpty ? nil : try JSONEncoder().encode(kept) }
    }
}
