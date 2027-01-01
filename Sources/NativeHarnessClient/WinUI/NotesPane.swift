import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class NotesPane {
    let book: NoteBook
    var onOpen: @MainActor (String) -> Void
    var onNew: @MainActor () -> Void = {}
    private let sidebar: NotesListPane
    private let writing: NotesPage
    private let log = QAEventLog.shared
    private var isStarted = false

    init(book: NoteBook, doors: NotesPage.Doors, openInNewTab: (@MainActor (String) -> Void)? = nil) {
        self.book = book
        sidebar = NotesListPane(book: book, openInNewTab: openInNewTab)
        writing = NotesPage(book: book, doors: doors)
        onOpen = { _ in }
        onOpen = { [weak self] in self?.show($0) }
        onNew = { [weak self] in self?.create() }
        sidebar.onOpen = { [weak self] in self?.onOpen($0) }
        sidebar.onNew = { [weak self] in self?.onNew() }
        writing.onNew = { [weak self] in self?.onNew() }
    }

    var list: FrameworkElement { sidebar.view }
    var page: FrameworkElement { writing.view }
    var title: String? { book.selection == nil ? nil : book.title }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        book.start()
        sidebar.start()
        writing.start()
        log.write("showing notes")
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        book.stop()
        sidebar.stop()
        writing.stop()
    }

    func show(_ name: String?) {
        if let name { book.open(name) }
    }

    func create() {
        book.create()
        if book.selection != nil { writing.focus() }
    }

    func focusPage() { writing.focus() }

    func openFind() -> Bool { writing.openFind() }

    func findNext(backward: Bool) -> Bool { writing.findNext(backward: backward) }

    func unsaved() -> [String] {
        book.flush()
        return book.unsavedTitles
    }

    func mayClose(over root: XamlRoot?) async -> Bool {
        let titles = unsaved()
        guard !titles.isEmpty, let root else { return true }
        let question = NotesLeaving(titles, quits: false), dialog = ContentDialog()
        dialog.title = question.title
        dialog.content = ConversationStyle.prose(question.message, size: ConversationStyle.calloutSize)
        dialog.primaryButtonText = question.button
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root)
        log.write("notes: asked about edits that are not saved")
        guard (try? await dialog.showAsync()?.get()) == .primary else { return false }
        book.dropUnsaved()
        return true
    }
}

struct NotesLeaving: Equatable {
    static let namedAtMost = 8

    let title: String
    let message: String
    let button: String

    init(_ notes: [String], quits: Bool) {
        self.init(title: L10n.string("Some notes aren't saved"), message: Self.words(notes, quits: quits),
                  button: L10n.string(quits ? "Quit without saving" : "Close without saving"))
    }

    private init(title: String, message: String, button: String) {
        self.title = title
        self.message = message
        self.button = button
    }

    static func quitting(_ work: QuitConfirmation?, notes: [String]) -> NotesLeaving {
        guard let work else { return NotesLeaving(notes, quits: true) }
        return NotesLeaving(title: work.title, message: added(to: work.message, notes: notes), button: work.quitButton)
    }

    static func added(to message: String, notes: [String]) -> String {
        [message, notes.isEmpty ? "" : words(notes, quits: true)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func words(_ notes: [String], quits: Bool) -> String {
        let named = notes.prefix(namedAtMost).map { "• \($0)" } + (notes.count > namedAtMost ? ["…"] : [])
        return L10n.format(quits ? "Quitting loses the edits of these notes that couldn't be saved:\n%@"
            : "Closing loses the edits of these notes that couldn't be saved:\n%@", named.joined(separator: "\n"))
    }
}
