import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerMentionList {
    struct Source {
        var draft: any ComposerDraftEditing
        var roots: [URL] = []
        var search: (@MainActor (String) async -> WorkspaceFileSearchResult)?
    }

    private struct Drawn: Equatable {
        var query: String?
        var matches: [WorkspaceFileMatch]
        var isSearching: Bool
        var failed: Bool
    }

    private let rows = ComposerListRows(name: L10n.string("Files"))
    var view: Border { rows.view }
    var source: () -> Source? = { nil }
    var isCovered: () -> Bool = { false }
    private let field: TextBox
    private let log: QAEventLog
    private let search = ComposerFileMentionSearch()
    private var token: ComposerMentionToken?
    private var showsRoot = false
    private var dismissedText: String?
    private var drawn: Drawn?
    private var highlighted = 0
    private var generation = 0
    private var text: String { YardletInstructionsSettings.normalizedNewlines(field.text) }

    init(field: TextBox, log: QAEventLog) {
        self.field = field
        self.log = log
        field.selectionChanged.addHandler { [weak self] _, _ in self?.update() }
        field.gotFocus.addHandler { [weak self] _, _ in self?.update() }
        field.lostFocus.addHandler { [weak self] _, _ in self?.update() }
        follow()
    }

    func update(_ typed: String? = nil) {
        let source = field.focusState == .unfocused || isCovered() ? nil : source()
        let text = source == nil && dismissedText == nil ? "" : typed ?? text
        if dismissedText != text { dismissedText = nil }
        let caret = ComposerCaret(text: text, selection: NSRange(location: Int(field.selectionStart),
                                                                 length: Int(field.selectionLength)))
        let next = source.flatMap { source in
            ComposerTypedLists.mention(
                in: text, caret: caret, offersMentions: true, hasRoots: source.search != nil || !source.roots.isEmpty,
                isFocused: field.focusState != .unfocused, isMenuOpen: false, isBashMode: false, showsCommands: isCovered(),
                dismissedText: dismissedText)
        }
        guard next != token else { return }
        if token == nil { log.write("mentions: open") }
        token = next
        showsRoot = (source?.roots.count ?? 0) > 1
        search.update(query: next?.query, roots: next == nil ? [] : source?.roots ?? [], search: source?.search)
        follow()
    }

    var isOpen: Bool { token != nil }

    func take(_ key: ComposerListKey, otherwise: @escaping @MainActor () -> Void = {}) -> Bool {
        guard token != nil else { return false }
        switch key {
        case .previous, .next:
            guard !search.matches.isEmpty else { return false }
            search.moveHighlight(by: key == .next ? 1 : -1)
        case .complete, .choose:
            let text = text
            return search.press(take: { [weak self] match in
                if self?.text == text { self?.choose(match) }
            }, otherwise: { [weak self] in
                if key == .choose, self?.text == text { otherwise() }
            })
        case .dismiss:
            dismissedText = text
            update()
        }
        return true
    }

    private func choose(_ match: WorkspaceFileMatch) {
        guard let token, let source = source() else { return }
        let draft = source.draft
        let edit = source.search == nil ? draft.insertMention(match, replacing: token)
            : RemoteComposerMentionIndex.insert(match, replacing: token, into: draft)
        guard let edit else { return }
        log.write("mention: \(QAEventLog.masked(match.relativePath))")
        ComposerCard.type(draft.text, caret: edit.caret, in: field)
        dismissedText = draft.text
        update()
        _ = try? field.focus(.programmatic)
    }

    private func follow() {
        generation += 1
        let current = generation
        let (next, highlight) = withObservationTracking {
            (Drawn(query: search.query, matches: search.matches, isSearching: search.isSearching, failed: search.failed),
             search.highlightedIndex)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let moves = next == drawn && highlight != highlighted
        highlighted = highlight
        if next != drawn {
            drawn = next
            draw(next)
        }
        rows.highlight(highlight, bringsIntoView: moves || highlight > 0)
    }

    private func draw(_ state: Drawn) {
        rows.clear(isShown: state.query != nil)
        guard let query = state.query else { return }
        if query.isEmpty {
            rows.say(L10n.string("Type to search for files"))
        } else if state.matches.isEmpty, state.isSearching {
            rows.sayBusy(L10n.string("Searching files…"))
        } else if state.failed {
            rows.say(L10n.string("Unable to search files"))
        } else if state.matches.isEmpty {
            rows.say(L10n.string("No matching files"))
        } else {
            for match in state.matches {
                let line = line(match)
                rows.add(line, name: match.name, detail: match.relativePath, inset: 6) { [weak self] in
                    self?.choose(match)
                }
            }
        }
    }

    private func line(_ match: WorkspaceFileMatch) -> Grid {
        let line = Grid()
        line.columnSpacing = 7
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon(match.isDirectory ? "\u{E8B7}" : "\u{E8A5}", size: 12)
        mark.minWidth = 16
        mark.verticalAlignment = .center
        line.children.append(mark)
        let name = SettingsGroup.text(match.name, isTitle: true)
        name.textWrapping = .noWrap
        try? Grid.setColumn(name, 1)
        line.children.append(name)
        let root = showsRoot ? match.root.lastPathComponent : ""
        let place = MiddleLabel([root, match.folder].filter { !$0.isEmpty }.joined(separator: "/"), size: 12, weight: 400).view
        try? Grid.setColumn(place, 2)
        line.children.append(place)
        return line
    }
}
