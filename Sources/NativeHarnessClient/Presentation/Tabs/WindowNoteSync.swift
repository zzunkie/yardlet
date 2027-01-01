import Foundation
import Observation

enum WindowNotePlace {
    static func item(for name: String?, shown: WindowItem, moved: NoteMove?) -> WindowItem? {
        guard case let .notes(current) = shown, let name, name != current,
              moved.map({ $0.from != current || $0.to != name }) ?? true else { return nil }
        return .notes(name)
    }

    static func staysOpen(from old: WindowItem?, to new: WindowItem) -> Bool {
        old?.section == .notes && new.section == .notes
    }

    static func leavesAll(closing items: [WindowItem], tabs: [WindowItem], pinned: Set<WindowItem>) -> Bool {
        let closing = Set(items).intersection(tabs).subtracting(pinned)
        return closing.contains { $0.section == .notes } && !tabs.contains { $0.section == .notes && !closing.contains($0) }
    }
}

@MainActor
final class WindowNoteSync {
    private let splits: SplitStore
    private let windows: SplitWindows
    private let others: @MainActor () -> [NoteBook]
    private let onFollow: @MainActor () -> Void
    private var book: NoteBook?
    private var chosen: String?
    private var moved: UUID?
    private var waitsForList = false
    private var reads = 0
    private var isEnded = false

    init(_ splits: SplitStore, in windows: SplitWindows, others: @escaping @MainActor () -> [NoteBook] = { [] },
         onFollow: @escaping @MainActor () -> Void) {
        self.splits = splits
        self.windows = windows
        self.others = others
        self.onFollow = onFollow
    }

    func use(_ book: NoteBook) {
        self.book = book
        chosen = book.selection
        moved = book.moved?.id
        follow()
    }

    func end() {
        save()
        isEnded = true
    }

    func save() {
        guard !isEnded, let book else { return }
        book.flush()
        takeMove(in: book)
    }

    func rescue(skipping written: inout Set<String>) -> Int {
        guard !isEnded, let book else { return 0 }
        let old = book.selection, count = book.rescue(skipping: &written)
        guard let old, let name = book.selection, name != old else { return count }
        chosen = name
        splits.replace(.notes(old), with: .notes(name))
        onFollow()
        return count
    }

    func saved(_ item: WindowItem) -> WindowItem {
        save()
        guard !splits.tabs.contains(item), case let .notes(name?) = item, let move = book?.moved, move.from == name,
              let next = move.to else { return item }
        return .notes(next)
    }

    func take(_ change: () -> Void) {
        waitsForList = false
        change()
        guard !isEnded, let book else { return }
        takeMove(in: book)
        takeChoice(in: book)
    }

    func show() {
        guard !isEnded, let book, case let .notes(name) = splits.selection else { return }
        waitsForList = false
        defer { chosen = book.selection }
        guard let name else {
            if book.selection != nil { book.putAway() }
            return
        }
        guard !Self.shows(name, in: book) else { return }
        guard book.hasListed || DiskLook.isQuick(book.library.folder) else { return waitsForList = true }
        book.open(name)
        guard !Self.shows(name, in: book) else { return }
        let isGone = book.library.look(at: name) == .missing
        book.putAway()
        guard isGone else { return }
        book.failure = nil
        splits.replace(.notes(name), with: .notes(nil))
    }

    private static func shows(_ name: String, in book: NoteBook) -> Bool {
        book.selection.map { NoteKey($0) } == NoteKey(name)
    }

    private func follow() {
        guard !isEnded, let book else { return }
        reads += 1
        let read = reads
        let hasListed = withObservationTracking {
            _ = (book.selection, book.moved)
            return book.hasListed
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == read else { return }
                self.follow()
            }
        }
        if waitsForList, hasListed {
            show()
            onFollow()
        }
        takeMove(in: book)
        takeChoice(in: book)
    }

    private func takeMove(in book: NoteBook) {
        guard let move = book.moved, move.id != moved else { return }
        moved = move.id
        let folder = book.library.folder
        for other in others() where other !== book && other.library.folder == folder { other.follow(move) }
        windows.replace(.notes(move.from), with: .notes(move.to))
        onFollow()
    }

    private func takeChoice(in book: NoteBook) {
        let name = book.selection, last = chosen
        guard name != last else { return }
        chosen = name
        if let item = WindowNotePlace.item(for: name, shown: splits.selection, moved: book.moved) {
            splits.activate(item)
        } else if name == nil, last != nil, splits.selection == .notes(last) {
            splits.replace(.notes(last), with: .notes(nil))
        }
        onFollow()
    }
}
