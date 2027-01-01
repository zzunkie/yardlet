import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

struct NoteStatusLine: Equatable {
    var words: String?
    var isFailure = false
    var isWaiting = false

    init(_ status: NoteBook.Status, isOpen: Bool, isFilling: Bool = false, isFaithful: Bool = true) {
        if isOpen, isFilling {
            words = L10n.string("Loading…")
            isWaiting = true
        } else if isOpen, !isFaithful {
            words = L10n.string("This note holds characters this editor can't keep, so it is only shown here.")
        } else {
            words = NoteWords.status(status, isOpen: isOpen)
            if case .failed = status { isFailure = true }
        }
    }
}

@MainActor
final class NotesPage {
    struct Doors {
        var openLink: @MainActor (URL) -> Void = { _ in }
        var startTask: @MainActor (String) -> Void = { _ in }
        var agent: @MainActor () -> (harness: HarnessKind, name: String)? = { nil }
        var reviser: @MainActor () -> NoteBook.Reviser? = { nil }
    }

    private struct Drawing: Equatable {
        var selection: NoteKey?
        var loadID: UUID
        var status: NoteBook.Status
        var conflict: NoteBook.Conflict?
        var edit: NoteBook.Edit?
        var revision: NoteRevision?
        var asking: NoteBook.Asking
        var failure: String?
        var hasNotes: Bool
        var hasListed: Bool
    }

    let view = Grid()
    let editor = NoteBox()
    var onNew: @MainActor () -> Void = {}
    private let book: NoteBook
    private let doors: Doors
    private let searched: NoteSearch
    private let find: FileFind
    private let ask = NoteAskRow()
    private let card = NoteSuggestionCard()
    private let status = ComposerParts.label("", size: Double(DesignTypeMetrics.caption), weight: 400)
    private let waiting = DesignProgressParts.spinner()
    private let banner = Border()
    private let bannerWords = ConversationStyle.prose("", size: Double(DesignTypeMetrics.control), selectable: false)
    private let other: Button
    private let otherWords = DesignParts.words("")
    private let writing = Grid()
    private let empty = Border()
    private var emptyTitle = TextBlock()
    private var drawn: Drawing?
    private var line: NoteStatusLine?
    private var shownID: UUID?
    private var shownNote: NoteKey?
    private var generation = 0
    private var isStopped = true
    private var isTelling = false
    private var agent: (harness: HarnessKind, name: String)?

    init(book: NoteBook, doors: Doors) {
        self.book = book
        self.doors = doors
        searched = NoteSearch(editor)
        find = FileFind(in: searched, editor: nil, log: .shared, place: "notes")
        other = DesignParts.button("", size: .small) {}
        layOut()
        listen()
    }

    func start() {
        guard isStopped else { return }
        isStopped = false
        drawn = nil
        follow()
    }

    func stop() {
        editor.sync()
        isStopped = true
        generation += 1
    }

    func focus() {
        guard book.selection == nil else { return editor.focus() }
        if let button = KeptKeyboard.controls(in: empty).first { WindowKeyboard.give(to: button) }
    }

    func openFind() -> Bool {
        guard book.selection != nil else { return false }
        editor.sync()
        find.open(with: editor.isComposing ? nil : NoteSearchRules.wordsToFind(at: editor.selection, in: editor.words))
        return true
    }

    func findNext(backward: Bool) -> Bool {
        guard book.selection != nil else { return false }
        guard find.isOpen else { return openFind() }
        editor.sync()
        find.step(backward: backward)
        return true
    }

    private func layOut() {
        view.background = ComposerParts.clear
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let top = ConnectorSetupParts.line(spacing: 8, [waiting, status])
        top.margin = DesignParts.sides(16, 8)
        SidebarStyle.least(18, of: top)
        MailParts.rows(writing, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (row, part) in ([find.view, searched.view, card.view, ask.view] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            writing.children.append(part)
        }
        layOutBanner()
        layOutEmpty()
        let below = Grid()
        below.children.append(writing)
        below.children.append(empty)
        for (row, part) in ([top, banner, below] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            view.children.append(part)
        }
    }

    private func layOutBanner() {
        let mark = DesignParts.sign("\u{E7BA}", size: 14)
        mark.foreground = WindowsTheme.warn.brush
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        bannerWords.verticalAlignment = .center
        other.content = otherWords
        let keep = DesignParts.button(L10n.string("Keep Mine"), as: .primary, size: .small) { [weak self] in
            self?.answer { $0.keepMine() }
        }
        let words = Grid(), row = Grid()
        words.columnSpacing = 10
        SidebarStyle.columns(words, [SidebarStyle.auto, SidebarStyle.star])
        words.children.append(mark)
        try? Grid.setColumn(bannerWords, 1)
        words.children.append(bannerWords)
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(words)
        let answers = ConnectorSetupParts.line(spacing: 8, [other, keep])
        try? Grid.setColumn(answers, 1)
        row.children.append(answers)
        banner.child = row
        banner.padding = DesignParts.sides(16, 10)
        banner.margin = Thickness(left: 14, top: 0, right: 14, bottom: 6)
        banner.background = DesignPartColors.card.brush
        banner.borderBrush = DesignPartColors.outline.brush
        banner.borderThickness = DesignParts.even(1)
        banner.backgroundSizing = .outerBorderEdge
        banner.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        banner.visibility = .collapsed
        SettingsGroup.wrapControl(of: row)
    }

    private func layOutEmpty() {
        emptyTitle = ConversationStyle.prose("", size: Double(DesignTypeMetrics.section), semibold: true, selectable: false)
        let words = ConversationStyle.prose(L10n.string("Notes are saved as Markdown files. The first line is the title."),
                                            size: Double(DesignTypeMetrics.body), tone: .secondary, selectable: false)
        let new = DesignParts.button(L10n.string("New note"), as: .primary) { [weak self] in self?.onNew() }
        let stack = ConnectorSetupParts.column(spacing: 12, [emptyTitle, words, new])
        for part in [emptyTitle, words, new] as [FrameworkElement] { part.horizontalAlignment = .center }
        for block in [emptyTitle, words] { block.textAlignment = .center }
        stack.maxWidth = 420
        stack.verticalAlignment = .center
        stack.margin = Thickness(left: 24, top: 24, right: 24, bottom: 60)
        empty.child = stack
        empty.visibility = .collapsed
    }

    private func listen() {
        editor.onEdit = { [weak self] text in
            guard let self else { return }
            self.searched.textChanged()
            self.find.textChanged()
            if self.shownID == self.book.loadID { self.book.edit(text) }
        }
        editor.onSelection = { [weak self] in self?.showAsk() }
        editor.onSettled = { [weak self] in self?.settled() }
        editor.onRevise = { [weak self] in self?.revise("") }
        editor.onLink = { [weak self] in self?.doors.openLink($0) }
        book.commitEditing = { [weak self] in self?.editor.sync() }
        ask.onSend = { [weak self] in self?.send() }
        ask.onDismiss = { [weak self] in self?.book.clearRevision() }
        ask.onChange = { [weak self] in self?.showAsk() }
        card.onKeep = { [weak self] in self?.keepAsIs() }
        card.onReplace = { [weak self] in self?.replace() }
        other.click.addHandler { [weak self] _, _ in
            self?.answer { if $0.conflict == .changed { $0.reloadFromDisk() } else { $0.close() } }
        }
        writing.sizeChanged.addHandler { [weak self] _, change in
            if let change { self?.card.fit(height: Double(change.newSize.height)) }
        }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, !self.editor.isComposing else { return }
            let next = NoteEscape.next(isFinding: self.find.isOpen, hasSuggestion: self.book.revision != nil,
                                       asking: self.book.asking)
            guard let next, next != .find || !self.find.isComposing else { return }
            args.handled = true
            switch next {
            case .find: self.find.close()
            case .suggestion: self.keepAsIs()
            case .failure: self.book.clearRevision()
            }
        }
    }

    private func answer(_ change: @MainActor (NoteBook) -> Void) {
        KeptKeyboard.handOn(from: banner, to: editor.box)
        change(book)
    }

    private func follow() {
        guard !isStopped else { return }
        generation += 1
        let current = generation
        let drawing = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(drawing)
    }

    private func read() -> Drawing {
        Drawing(selection: book.selection.map { NoteKey($0) }, loadID: book.loadID, status: book.status, conflict: book.conflict,
                edit: book.pendingEdit, revision: book.revision, asking: book.asking, failure: book.failure,
                hasNotes: !book.notes.isEmpty, hasListed: book.hasListed)
    }

    private func draw(_ next: Drawing) {
        guard next != drawn else { return }
        let last = drawn
        drawn = next
        let isOpen = next.selection != nil
        if !isOpen, last?.selection != nil, KeptKeyboard(in: writing) != nil { moveToEmpty(next) }
        ConnectorSetupParts.show(writing, when: isOpen)
        ConnectorSetupParts.show(empty, when: !isOpen && next.hasListed)
        WholeWords.show(L10n.string(next.hasNotes ? "No note open" : "No notes yet"), in: emptyTitle)
        if shownID != next.loadID { load(next, takesKeyboard: last != nil) } else { shownNote = next.selection }
        showStatus()
        showConflict(next.conflict, last: last?.conflict)
        if last?.revision != nil, next.revision == nil { KeptKeyboard.handOn(from: card.view, to: editor.box) }
        card.show(next.revision)
        agent = doors.agent()
        showAsk()
        takeEdit()
        if next.failure != nil { tellFailure() }
    }

    private func moveToEmpty(_ next: Drawing) {
        empty.visibility = .visible
        guard let button = KeptKeyboard.controls(in: empty).last else { return }
        KeptKeyboard.handOn(from: writing, to: button)
    }

    private func load(_ next: Drawing, takesKeyboard: Bool) {
        let isNew = shownID != nil && book.text.isEmpty && next.selection != nil
        if shownNote != next.selection {
            ask.request = ""
            leaveFind()
        }
        searched.mark(nil, current: nil)
        shownID = next.loadID
        shownNote = next.selection
        editor.put(book.text)
        if isNew, takesKeyboard { editor.focus() }
    }

    private func leaveFind() {
        guard find.isOpen else { return }
        KeptKeyboard.handOn(from: find.view, to: editor.box)
        find.close(givesKeyboard: false)
    }

    private func settled() {
        find.textChanged()
        showStatus()
        showAsk()
        takeEdit()
    }

    private func showStatus() {
        let next = NoteStatusLine(book.status, isOpen: book.selection != nil, isFilling: editor.isFilling,
                                  isFaithful: editor.isFaithful)
        guard next != line else { return }
        line = next
        ConnectorSetupParts.show(waiting, when: next.isWaiting)
        status.text = next.words ?? " "
        status.foreground = (next.isFailure ? WindowsTheme.bad : WindowsTheme.secondaryText).brush
        let path = book.selection.flatMap { book.url(of: $0)?.nativePath }
        try? ToolTipService.setToolTip(status, next.isFailure || path == nil ? next.words : path)
        if next.isFailure, let words = next.words { ScreenReader.say(words, from: editor.box) }
    }

    private func showConflict(_ conflict: NoteBook.Conflict?, last: NoteBook.Conflict?) {
        guard conflict != last || (conflict == nil) != (banner.visibility == .collapsed) else { return }
        guard let conflict else {
            KeptKeyboard.handOn(from: banner, to: editor.box)
            return banner.visibility = .collapsed
        }
        let title = L10n.string(conflict == .changed ? "Use Other Version" : "Close Note"), words = NoteWords.conflict(conflict)
        otherWords.text = title
        try? AutomationProperties.setName(other, title)
        WholeWords.show(words, in: bannerWords)
        banner.visibility = .visible
        ScreenReader.say(words, from: editor.box)
    }

    private var askState: NoteAskState {
        NoteAskState(book.asking, hasSelection: editor.selection.length > 0, request: ask.request, canRevise: editor.canEdit)
    }

    private func showAsk() { ask.show(askState, agent: agent) }

    private func send() {
        switch askState.deed {
        case nil: return
        case .revise: revise(ask.request)
        case .startTask:
            let words = book.handoff(ask.request)
            ask.request = ""
            doors.startTask(words)
        }
    }

    private func revise(_ request: String) {
        book.commitTyping()
        let range = editor.selection
        guard editor.canEdit, range.length > 0, shownID == book.loadID, let reviser = doors.reviser() else { return }
        book.revise(range, instruction: request, using: reviser)
        ask.request = ""
    }

    private func keepAsIs() {
        KeptKeyboard.handOn(from: card.view, to: editor.box)
        book.clearRevision()
    }

    private func replace() {
        KeptKeyboard.handOn(from: card.view, to: editor.box)
        book.acceptRevision()
        takeEdit()
    }

    private func takeEdit() {
        guard let edit = book.pendingEdit, shownID == book.loadID, !editor.isComposing, !editor.isFilling else { return }
        book.finish(edit)
        editor.replace(edit.range, with: edit.replacement, selecting: edit.selection)
    }

    private func tellFailure() {
        guard !isTelling, let words = book.failure, let root = view.xamlRoot else { return }
        isTelling = true
        let dialog = ContentDialog()
        dialog.title = L10n.string("Notes")
        dialog.content = ConversationStyle.prose(words, size: ConversationStyle.calloutSize)
        dialog.closeButtonText = L10n.string("OK")
        dialog.place(over: root)
        Task { [weak self] in
            if let shown = try? dialog.showAsync() {
                _ = try? await shown.get()
                if let self, self.book.failure == words { self.book.failure = nil }
            } else {
                try? await Task.sleep(for: .milliseconds(500))
            }
            self?.isTelling = false
            self?.tellFailure()
        }
    }
}
