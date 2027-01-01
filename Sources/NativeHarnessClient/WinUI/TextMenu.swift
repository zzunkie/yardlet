import UWP
import WinUI

@MainActor
final class ShownText {
    let key: ConversationFindSegmentKey
    private(set) weak var texts: FindableTexts?
    let links: [ConversationLinks.Placed]
    let actions: [TextMenu.Action]

    init(_ key: ConversationFindSegmentKey, in texts: FindableTexts, links: [ConversationLinks.Placed],
         actions: [TextMenu.Action]) {
        self.key = key
        self.texts = texts
        self.links = links
        self.actions = actions
    }
}

@MainActor
final class MessageTextMenu {
    let flyout = MenuFlyout()
    var details: @MainActor () -> String?
    weak var selection: ConversationTextSelection?

    init(details: @escaping @MainActor () -> String? = { nil }, message: @escaping @MainActor () -> String) {
        self.details = details
        flyout.items.append(MenuFlyoutItem())
        flyout.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout, let block = menu.target as? TextBlock else { return }
            let text = block.tag as? ShownText, selection = self.selection
            selection?.isMenuOpen = true
            TextMenu.fill(menu, over: block, links: text?.links ?? [], actions: text?.actions ?? [],
                          message: message(), selection: selection, details: self.details())
        }
        flyout.closed.addHandler { [weak self] sender, _ in
            self?.selection?.isMenuOpen = false
            TextMenu.empty(sender as? MenuFlyout)
        }
    }
}

@MainActor
enum TextMenu {
    struct Action {
        let title: String
        let perform: @MainActor (TextBlock) -> Void
    }

    static func replaceLinks(of block: TextBlock, with links: [ConversationLinks.Placed]) {
        guard let text = block.tag as? ShownText else { return offer(on: block, links: links) }
        guard let texts = text.texts else { return }
        block.tag = ShownText(text.key, in: texts, links: links, actions: text.actions)
    }

    static func offer(on block: TextBlock, links: [ConversationLinks.Placed] = [],
                      actions: @escaping @MainActor () -> [Action] = { [] }) {
        let menu = MenuFlyout()
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout, let block = menu.target as? TextBlock else { return }
            fill(menu, over: block, links: links, actions: actions())
        }
        menu.closed.addHandler { sender, _ in empty(sender as? MenuFlyout) }
        block.contextFlyout = menu
    }

    fileprivate static func fill(_ menu: MenuFlyout, over block: TextBlock, links: [ConversationLinks.Placed],
                                 actions: [Action] = [], message: String = "",
                                 selection: ConversationTextSelection? = nil, details: String? = nil) {
        var first: [MenuFlyoutItemBase] = actions.map { action in
            TaskActions.item(action.title) { action.perform(block) }
        }
        if let point = PointerPlace.over(block), let link = links.first(where: { $0.covers(point) }) {
            first += link.links.menuItems(for: link.url, text: link.text)
        }
        if !message.isEmpty { first.append(copy(L10n.string("Copy message"), message)) }
        var second: [MenuFlyoutItemBase] = []
        if block.isTextSelectionEnabled {
            let selected = selection?.covers(block) == true ? selection?.words ?? "" : WholeWords.plain(block.selectedText)
            if !selected.isEmpty { second.append(copy(L10n.string("Copy"), selected)) }
            second.append(TaskActions.item(L10n.string("Select All")) { [weak selection] in
                _ = try? block.focus(.programmatic)
                if let selection { selection.selectAll(around: block) } else { try? block.selectAll() }
            })
        }
        let last: [MenuFlyoutItemBase] = details.map { [copy(L10n.string("Copy item details"), $0)] } ?? []
        menu.items.clear()
        for group in [first, second, last] where !group.isEmpty {
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            for item in group { menu.items.append(item) }
        }
        DesignMenus.dress(menu, of: .conversation)
    }

    fileprivate static func empty(_ menu: MenuFlyout?) {
        menu?.items.clear()
        menu?.items.append(MenuFlyoutItem())
    }

    private static func copy(_ title: String, _ text: String) -> MenuFlyoutItem {
        TaskActions.item(title) { ConversationStyle.copy(text) }
    }
}
