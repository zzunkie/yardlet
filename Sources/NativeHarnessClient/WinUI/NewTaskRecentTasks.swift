import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskRecentTasks {
    let view = StackPanel()
    var onImportConversation: (() -> Void)?
    var onImportFromOtherApps: (() -> Void)?

    private struct Row: Equatable {
        let id: SessionRecord.ID
        let title: String
        let place: String
        let harness: HarnessKind
        let status: SessionStatus

        init(_ session: SessionRecord, place: String) {
            id = session.id
            title = session.title
            self.place = place
            harness = session.harness
            status = session.status
        }
    }

    private struct Head: Equatable {
        var isAlone: Bool
        var importsConversation: Bool
        var importsFromOtherApps: Bool
    }

    private static let linkInset: Double = 6
    private var open: @MainActor (SessionRecord.ID) -> Void = { _ in }
    private var head: (facts: Head, view: FrameworkElement?, links: [HomeRowFocus.Row])?
    private var drawn: [(row: Row, button: Button)] = []

    init() {
        view.spacing = 2
        view.visibility = .collapsed
    }

    func show(_ sessions: [SessionRecord]?, place: (SessionRecord) -> String,
              open: @escaping @MainActor (SessionRecord.ID) -> Void) {
        self.open = open
        view.visibility = sessions == nil ? .collapsed : .visible
        let focus = HomeRowFocus(in: focusable), before = elements
        if let sessions { showHead(isAlone: sessions.isEmpty) } else { head = nil }
        let kept = Dictionary(drawn.map { ($0.row.id, $0) }, uniquingKeysWith: { first, _ in first })
        drawn = (sessions ?? []).map { session in
            let row = Row(session, place: place(session))
            if let same = kept[row.id], same.row == row { return same }
            return (row, make(row))
        }
        view.keepChildren(elements, shown: before)
        if sessions != nil { focus?.restore(in: focusable) }
    }

    private var elements: [UIElement] { (head?.view.map { [$0] } ?? []) + drawn.map(\.button) }

    private var focusable: [HomeRowFocus.Row] {
        (head?.links ?? []) + drawn.map { .init(key: "task \($0.row.id)", button: $0.button) }
    }

    private func showHead(isAlone: Bool) {
        let facts = Head(isAlone: isAlone, importsConversation: onImportConversation != nil,
                         importsFromOtherApps: onImportFromOtherApps != nil)
        guard facts != head?.facts else { return }
        let links = links(isAlone: isAlone), shown = isAlone ? links.suffix(1) : links[...]
        let view: FrameworkElement? = isAlone ? shown.last : header(links)
        head = (facts, view, shown.enumerated().map { .init(key: "link \($0.offset)", button: $0.element) })
    }

    private func header(_ links: [Button]) -> Grid {
        let header = Grid()
        header.margin = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 6)
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star])
        header.children.append(ComposerParts.label(L10n.string("Recent tasks"), size: 12, weight: 600))
        for link in links {
            let column = ColumnDefinition()
            column.width = GridLength(value: 1000, gridUnitType: .star)
            column.maxWidth = ((link.content as? TextBlock).map(HomeRows.width) ?? 0) + 2 * Self.linkInset + 1
            header.columnDefinitions.append(column)
            try? Grid.setColumn(link, Int32(header.columnDefinitions.size) - 1)
            header.children.append(link)
        }
        return header
    }

    private func links(isAlone: Bool) -> [Button] {
        var links: [Button] = []
        if onImportConversation != nil {
            let link = Self.link(L10n.string("Import conversation…"), name: L10n.string("Import conversation"),
                                 help: L10n.string("Continue a conversation started in another app or CLI."), isAlone: isAlone)
            link.click.addHandler { [weak self] _, _ in self?.onImportConversation?() }
            links.append(link)
        }
        if onImportFromOtherApps != nil {
            let link = Self.link(L10n.string("Import Conversations from Other Apps…"),
                                 name: L10n.string("Import Conversations from Other Apps"),
                                 help: L10n.string("Bring in the conversations open in the Claude and Codex apps."),
                                 isAlone: isAlone)
            link.click.addHandler { [weak self] _, _ in self?.onImportFromOtherApps?() }
            links.append(link)
        }
        return links
    }

    private static func link(_ title: String, name: String, help: String, isAlone: Bool) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button)
        let words = ComposerParts.label(title, size: isAlone ? 13 : 12,
                                        color: isAlone ? WindowsTheme.accentText : WindowsTheme.secondaryText,
                                        weight: isAlone ? 500 : 400)
        if isAlone {
            SidebarStyle.least(28, of: button)
            button.padding = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 0)
            button.horizontalAlignment = .left
            let mark = ComposerParts.glyph("\u{E8B5}", size: 13, color: WindowsTheme.accentText)
            button.content = ConversationStyle.marked(mark, words, spacing: 6)
            mark.verticalAlignment = .center
        } else {
            SidebarStyle.least(20, of: button)
            button.padding = Thickness(left: linkInset, top: 0, right: linkInset, bottom: 0)
            button.content = words
        }
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, help)
        return button
    }

    private func make(_ task: Row) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 10, top: 6, right: 10, bottom: 6)
        button.minHeight = 48
        let row = Grid()
        row.columnSpacing = 11
        SidebarStyle.columns(row, [SidebarStyle.pixels(24), SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let icon = HarnessIcon.element(for: task.harness) {
            icon.verticalAlignment = .center
            icon.horizontalAlignment = .center
            row.children.append(icon)
        }
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(ComposerParts.label(task.title, size: 13, color: WindowsTheme.text))
        words.children.append(MiddleLabel("\(task.place) · \(task.harness.displayName)", size: 12, weight: 400,
                                          ending: .from(" · ")).view)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let state = ComposerParts.label(task.status.displayName, size: 12,
                                        color: task.status == .failed ? ComposerParts.red : WindowsTheme.secondaryText,
                                        weight: 400)
        try? Grid.setColumn(state, 2)
        row.children.append(state)
        let chevron = ComposerParts.glyph(HomeRows.Glyph.chevron, size: 10, color: WindowsTheme.tertiaryText)
        try? Grid.setColumn(chevron, 3)
        row.children.append(chevron)
        button.content = row
        try? AutomationProperties.setName(button, task.title)
        HomeRows.tell([task.place, task.harness.displayName, task.status.displayName], of: button)
        let id = task.id
        button.click.addHandler { [weak self] _, _ in self?.open(id) }
        return button
    }
}
