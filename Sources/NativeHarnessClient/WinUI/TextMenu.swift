import UWP
import WinUI

@MainActor
final class ShownText {
    let key: ConversationFindSegmentKey
    let links: [ConversationLinks.Placed]
    let actions: [TextMenu.Action]

    init(_ key: ConversationFindSegmentKey, links: [ConversationLinks.Placed], actions: [TextMenu.Action]) {
        self.key = key
        self.links = links
        self.actions = actions
    }
}

@MainActor
final class MessageTextMenu {
    let flyout = MenuFlyout()
    var details: String?

    init(details: String?, message: @escaping @MainActor () -> String) {
        self.details = details
        flyout.items.append(MenuFlyoutItem())
        flyout.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout, let block = menu.target as? TextBlock else { return }
            let text = block.tag as? ShownText
            TextMenu.fill(menu, over: block, links: text?.links ?? [], actions: text?.actions ?? [],
                          message: message(), details: self.details)
        }
    }
}

@MainActor
enum TextMenu {
    struct Action {
        let title: String
        let perform: @MainActor (TextBlock) -> Void
    }

    static func offer(on block: TextBlock, links: [ConversationLinks.Placed]) {
        let menu = MenuFlyout()
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout, let block = menu.target as? TextBlock else { return }
            fill(menu, over: block, links: links)
        }
        block.contextFlyout = menu
    }

    fileprivate static func fill(_ menu: MenuFlyout, over block: TextBlock, links: [ConversationLinks.Placed],
                                 actions: [Action] = [], message: String = "", details: String? = nil) {
        var first: [MenuFlyoutItemBase] = actions.map { action in
            TaskActions.item(action.title) { [weak block] in
                if let block { action.perform(block) }
            }
        }
        if let point = PointerPlace.over(block), let link = links.first(where: { $0.covers(point) }) {
            first += link.links.menuItems(for: link.url, text: link.text)
        }
        if !message.isEmpty { first.append(copy(L10n.string("Copy message"), message)) }
        var second: [MenuFlyoutItemBase] = []
        if block.isTextSelectionEnabled {
            let selected = block.selectedText
            if !selected.isEmpty { second.append(copy(L10n.string("Copy"), selected)) }
            second.append(TaskActions.item(L10n.string("Select All")) { [weak block] in
                _ = try? block?.focus(.programmatic)
                try? block?.selectAll()
            })
        }
        let last: [MenuFlyoutItemBase] = details.map { [copy(L10n.string("Copy item details"), $0)] } ?? []
        menu.items.clear()
        for group in [first, second, last] where !group.isEmpty {
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            for item in group { menu.items.append(item) }
        }
    }

    private static func copy(_ title: String, _ text: String) -> MenuFlyoutItem {
        TaskActions.item(title) { ConversationStyle.copy(text) }
    }
}
