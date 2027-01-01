import Foundation
import UWP
import WinUI

@MainActor
enum RailInfoMenus {
    static func opening(_ fill: @escaping @MainActor (MenuFlyout) -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            fill(menu)
            DesignMenus.dress(menu, of: .rail)
        }
        return menu
    }

    static func place(_ environment: SessionRailContent.Environment, _ actions: RailActions, in menu: MenuFlyout) {
        if let branch = environment.branch {
            if let url = environment.branchURL {
                menu.items.append(ComposerParts.menuItem(L10n.string("Open branch on GitHub")) { actions.openURL(url) })
            }
            menu.items.append(ComposerParts.menuItem(L10n.string("Copy branch name")) { ConversationStyle.copy(branch) })
            menu.items.append(MenuFlyoutSeparator())
        }
        if let url = environment.folderURL {
            let path = ProjectSidebarPresentation.displayPath(for: url)
            menu.items.append(SidebarAccountFooter.heading(path))
            if let reveal = actions.reveal {
                menu.items.append(ComposerParts.menuItem(L10n.string("Show in File Explorer")) { reveal(url) })
            }
            menu.items.append(ComposerParts.menuItem(L10n.string("Copy path")) { ConversationStyle.copy(path) })
        } else {
            menu.items.append(SidebarAccountFooter.heading(environment.folderName))
        }
        if let worktree = environment.worktreeName { add(L10n.string("Worktree"), [worktree], to: menu) }
        let reveal = environment.folderURL == nil || actions.isOnHost ? nil : actions.reveal
        if !environment.additionalRoots.isEmpty {
            add(L10n.string("Additional folders"), environment.additionalRoots, to: menu,
                isOnHost: actions.isOnHost, open: reveal)
        }
        let sources = environment.instructionSources
        if !sources.isEmpty {
            add(L10n.string(sources.origin == .provider ? "Applied instruction files" : "Instruction files present"),
                sources.paths, to: menu, isOnHost: actions.isOnHost, open: reveal)
        }
    }

    private static func add(_ title: String, _ names: [String], to menu: MenuFlyout, isOnHost: Bool = true,
                            open: (@MainActor (URL) -> Void)? = nil) {
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(SidebarAccountFooter.heading(title))
        for name in names {
            let words = isOnHost ? name : ProjectSidebarPresentation.displayPath(for: URL(filePath: name))
            if let open {
                menu.items.append(ComposerParts.menuItem(words) { open(URL(filePath: name)) })
            } else {
                menu.items.append(SidebarAccountFooter.heading(words))
            }
        }
    }

    static func account(_ content: SessionRailContent, _ actions: RailActions, folds: @escaping @MainActor () -> SessionRailFolds,
                        fold: @escaping @MainActor (SessionRailFolds) -> Void, in menu: MenuFlyout) {
        if let name = content.settings?.accountName {
            menu.items.append(SidebarAccountFooter.heading(L10n.string("Account")))
            menu.items.append(SidebarAccountFooter.heading(name))
            if let choose = actions.chooseAccount {
                menu.items.append(ComposerParts.menuItem(L10n.string("Choose account…")) { choose() })
            }
        }
        let details: [(SessionRailCardKind, Bool)] = [
            (.connectors, content.connectors != nil), (.usage, RailInfoSection.hasUsageDetails(content))
        ]
        let offered = details.filter(\.1).map(\.0)
        if menu.items.size > 0, !offered.isEmpty { menu.items.append(MenuFlyoutSeparator()) }
        for detail in offered {
            let item = ToggleMenuFlyoutItem(), isOpen = !folds().isFolded(detail)
            item.text = detail.title
            item.isChecked = isOpen
            item.click.addHandler { _, _ in fold(RailInfoSection.opening(detail, !isOpen, in: folds())) }
            menu.items.append(item)
        }
    }
}
