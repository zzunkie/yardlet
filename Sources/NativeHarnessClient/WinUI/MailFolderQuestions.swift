import Foundation
import UWP
import WinUI

@MainActor
struct MailFolderQuestions {
    let center: MailboxCenter
    let window: MailWindowState
    let over: @MainActor () -> FrameworkElement?

    func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch is CancellationError {} catch { tell(error) }
        }
    }

    func toggleFavorite(_ favorite: MailFavorite) {
        attempt { [center] in try await center.toggleFavorite(favorite) }
    }

    func create(in accountID: UUID, under parent: MailboxSelection? = nil) {
        let title = parent.flatMap(center.folder).map { L10n.format("New mailbox inside “%@”", $0.name) }
            ?? L10n.string("New mailbox")
        ask(title, name: "", action: L10n.string("Create")) { name in
            attempt {
                _ = try await center.createFolder(name, in: accountID, under: parent)
                if let parent { window.folds.openFolders.insert(parent) }
            }
        }
    }

    func rename(_ place: MailboxSelection) {
        guard let folder = center.folder(place) else { return }
        ask(L10n.format("Rename “%@”", folder.name), name: folder.name, action: L10n.string("Rename")) { name in
            attempt {
                let now = try await center.renameFolderKeepingFavorite(place, to: name)
                if window.mailbox == place, now != place { window.show(now, in: center) }
            }
        }
    }

    func delete(_ place: MailboxSelection, _ deletion: MailFolderDeletion) {
        guard let folder = center.folder(place) else { return }
        attempt {
            let count = try await center.messageCount(in: place)
            confirm(L10n.format("Delete “%@”?", folder.name), MailFolderAction.words(for: deletion, count: count),
                    action: L10n.string("Delete")) {
                attempt {
                    try await center.deleteFolderAndFavorite(place)
                    if window.mailbox == place { window.show(.allInboxes, in: center) }
                }
            }
        }
    }

    func empty(_ place: MailboxSelection) {
        guard let folder = center.folder(place) else { return }
        attempt {
            let count = try await center.messageCount(in: place)
            confirm(L10n.format("Empty “%@”?", folder.name), MailFolderAction.wordsForEmptying(count: count),
                    action: L10n.string("Empty")) {
                attempt {
                    _ = try await center.empty(place)
                    if window.mailbox == place { window.select(nil, in: center) }
                }
            }
        }
    }

    func fill(_ menu: MenuFlyout, for place: MailboxSelection, openLink: @escaping @MainActor (URL) -> Void) {
        menu.items.clear()
        for action in MailFolderAction.offered(for: place, in: center) {
            if action.startsGroup, menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            menu.items.append(TaskActions.item(action.title) { perform(action, on: place, openLink: openLink) })
        }
        DesignMenus.dress(menu, of: .mail)
    }

    private func perform(_ action: MailFolderAction, on place: MailboxSelection, openLink: @escaping @MainActor (URL) -> Void) {
        switch action {
        case .favorite:
            guard let accountID = place.accountID, let folder = center.folder(place) else { return }
            toggleFavorite(.folder(folder.id, of: accountID, named: folder.name))
        case .create:
            if let accountID = place.accountID { create(in: accountID, under: place) }
        case .rename: rename(place)
        case let .delete(deletion): delete(place, deletion)
        case .empty: empty(place)
        case .openInGmail:
            Task { if let url = await center.emptyingElsewhere(place) { openLink(url) } }
        }
    }

    private func tell(_ error: Error) {
        guard let view = over() else { return }
        AgentParts.tell(L10n.string("Mail"), MailboxCenter.failure(error).message, over: view)
    }

    private func confirm(_ title: String, _ words: String, action: String, then perform: @escaping @MainActor () -> Void) {
        guard let view = over() else { return }
        AgentParts.confirm(title, words, action: action, over: view, then: perform)
    }

    private func ask(_ title: String, name: String, action: String, then perform: @escaping @MainActor (String) -> Void) {
        guard let view = over(), view.xamlRoot != nil else { return }
        let field = TextBox()
        field.text = name
        DroppedWords.take(on: field)
        try? AutomationProperties.setName(field, L10n.string("Mailbox name"))
        field.takesKeyboardWithAllChosen()
        let dialog = AccountDialogs.dialog(title: title, in: view)
        dialog.content = field
        dialog.primaryButtonText = action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.isPrimaryButtonEnabled = false
        let typing = field.textChanged.addHandler { sender, _ in
            dialog.isPrimaryButtonEnabled = (sender as? TextBox).flatMap { WindowsMailboxName.chosen($0.text, insteadOf: name) } != nil
        }
        Task {
            let result = await DialogLeaving.answer(of: dialog) { field.text != name }
            typing.dispose()
            guard result == .primary, let chosen = WindowsMailboxName.chosen(field.text, insteadOf: name) else { return }
            perform(chosen)
        }
    }
}
