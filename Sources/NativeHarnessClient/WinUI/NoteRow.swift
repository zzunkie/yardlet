import Foundation
import UWP
import WinUI

@MainActor
final class NoteRow {
    struct State: Equatable {
        var name: String
        var title: String
        var excerpt: String
        var time: String
        var isPinned: Bool

        init(_ note: NoteSummary, isPinned: Bool, time: String) {
            name = note.name
            title = note.title
            excerpt = note.excerpt
            self.time = time
            self.isPinned = isPinned
        }

        var key: NoteKey { NoteKey(name) }

        var words: String {
            [title, isPinned ? L10n.string("Pinned") : "", time, excerpt].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    struct Actions {
        var openInNewTab: (@MainActor (String) -> Void)?
        var togglePin: @MainActor (String) -> Void
        var reveal: @MainActor (String) -> Void
        var remove: @MainActor (String) -> Void
    }

    let entry: SidebarItem
    private let title = ComposerParts.label("", size: Double(DesignTypeMetrics.control), color: WindowsTheme.text, weight: 400)
    private let time = ConversationStyle.steady(ComposerParts.label("", size: Double(DesignTypeMetrics.caption), weight: 400))
    private let excerpt = ComposerParts.label("", size: Double(DesignTypeMetrics.caption), weight: 400)
    private let actions: Actions
    private var drawn: State?

    init(actions: Actions) {
        self.actions = actions
        let look = MailLook(isDesign: true), grid = Grid(), item = ListViewItem(), title = title
        let plate = SidebarList.shape(item, around: grid, cornerRadius: look.rowRadius)
        entry = SidebarItem(view: item, plate: plate)
        SidebarStyle.least(NotesLook.rowHeight, of: grid)
        let below = Grid()
        below.columnSpacing = 6
        SidebarStyle.columns(below, [SidebarStyle.auto, SidebarStyle.star])
        below.children.append(time)
        try? Grid.setColumn(excerpt, 1)
        below.children.append(excerpt)
        let words = ConnectorSetupParts.column(spacing: 2, [title, below])
        words.verticalAlignment = .center
        words.margin = DesignParts.sides(look.rowLeading, 6, 0)
        grid.children.append(words)
        plate.onChosen = { title.fontWeight = UWP.FontWeight(weight: $0 ? 500 : 400) }
        item.content = grid
        item.contextFlyout = menu()
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        drawn = state
        title.text = state.title
        time.text = state.time
        excerpt.text = state.excerpt
        try? AutomationProperties.setName(entry.view, state.words)
    }

    private func menu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .notes)
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout else { return }
            self.fill(menu)
            DesignMenus.dress(menu, of: .notes)
        }
        return menu
    }

    private func fill(_ menu: MenuFlyout) {
        guard let drawn else { return }
        menu.items.clear()
        let actions = actions, name = drawn.name
        func add(_ title: String, _ glyph: String, _ action: @escaping @MainActor (String) -> Void) {
            menu.items.append(ComposerParts.menuItem(title, glyph: glyph) { Task { @MainActor in action(name) } })
        }
        if let openInNewTab = actions.openInNewTab {
            add(L10n.string("Open in New Tab"), "\u{E8A7}", openInNewTab)
            menu.items.append(MenuFlyoutSeparator())
        }
        add(L10n.string(drawn.isPinned ? "Unpin" : "Pin"), drawn.isPinned ? "\u{E77A}" : "\u{E718}", actions.togglePin)
        add(L10n.string("Show in File Explorer"), ComposerParts.Glyph.folder, actions.reveal)
        menu.items.append(MenuFlyoutSeparator())
        add(L10n.string("Move to Recycle Bin"), "\u{E74D}", actions.remove)
    }
}
