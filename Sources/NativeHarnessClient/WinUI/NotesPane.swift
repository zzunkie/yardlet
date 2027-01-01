import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class NotesPane {
    let book: NoteBook
    var onOpen: @MainActor (String) -> Void
    private let sidebar: NotesListPane
    private let writing: NotesPage
    private let log = QAEventLog.shared
    private lazy var both = makeBoth()
    private var isStarted = false

    init(book: NoteBook, doors: NotesPage.Doors) {
        self.book = book
        sidebar = NotesListPane(book: book)
        writing = NotesPage(book: book, doors: doors)
        onOpen = { _ in }
        onOpen = { [weak self] in self?.show($0) }
        sidebar.onOpen = { [weak self] in self?.onOpen($0) }
        sidebar.onNew = { [weak self] in self?.create() }
        writing.onNew = { [weak self] in self?.create() }
    }

    var list: FrameworkElement { sidebar.view }
    var page: FrameworkElement { writing.view }
    var view: FrameworkElement { both }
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
    func focusList() { sidebar.focusChosen() }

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
        return (try? await dialog.showAsync()?.get()) == .primary
    }

    private func makeBoth() -> Grid {
        let whole = Grid(), line = Border(), column = ColumnDefinition()
        line.width = 1
        line.background = WindowsTheme.separator.brush
        column.width = SidebarStyle.pixels(NotesLook.listWidth)
        whole.columnDefinitions.append(column)
        SidebarStyle.columns(whole, [SidebarStyle.auto, SidebarStyle.star])
        for (index, part) in [list, line, page].enumerated() {
            try? Grid.setColumn(part, Int32(index))
            whole.children.append(part)
        }
        whole.sizeChanged.addHandler { sender, _ in
            guard let whole = sender as? Grid, whole.actualWidth > 0 else { return }
            whole.columnDefinitions.getAt(0)?.width = SidebarStyle.pixels(NotesLook.listWidth(in: whole.actualWidth))
        }
        return whole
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
        notes.isEmpty ? message : message + "\n\n" + words(notes, quits: true)
    }

    static func words(_ notes: [String], quits: Bool) -> String {
        let named = notes.prefix(namedAtMost).map { "• \($0)" } + (notes.count > namedAtMost ? ["…"] : [])
        return L10n.format(quits ? "Quitting loses the edits of these notes that couldn't be saved:\n%@"
            : "Closing loses the edits of these notes that couldn't be saved:\n%@", named.joined(separator: "\n"))
    }
}
