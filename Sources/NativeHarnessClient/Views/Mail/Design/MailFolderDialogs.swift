import AppKit
import SwiftUI

@MainActor
enum MailFolderDialogs {
    static func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch { tell(error) }
        }
    }

    static func create(in accountID: UUID, under parent: MailboxSelection?, center: MailboxCenter, window: MailWindowState) {
        ask(title: parent.flatMap(center.folder).map { L10n.format("New mailbox inside “%@”", $0.name) } ?? L10n.string("New mailbox"),
            name: "", confirm: L10n.string("Create")) { name in
            attempt {
                _ = try await center.createFolder(name, in: accountID, under: parent)
                if let parent { window.folds.openFolders.insert(parent) }
            }
        }
    }

    static func rename(_ place: MailboxSelection, center: MailboxCenter, window: MailWindowState) {
        guard let folder = center.folder(place) else { return }
        ask(title: L10n.format("Rename “%@”", folder.name), name: folder.name, confirm: L10n.string("Rename")) { name in
            attempt {
                let now = try await center.renameFolderKeepingFavorite(place, to: name)
                if window.mailbox == place, now != place { window.show(now, in: center) }
            }
        }
    }

    static func delete(_ place: MailboxSelection, _ deletion: MailFolderDeletion, center: MailboxCenter, window: MailWindowState) {
        guard let folder = center.folder(place) else { return }
        attempt {
            let count = try await center.messageCount(in: place)
            confirm(title: L10n.format("Delete “%@”?", folder.name), words: MailFolderAction.words(for: deletion, count: count),
                    action: L10n.string("Delete")) {
                attempt {
                    try await center.deleteFolderAndFavorite(place)
                    if window.mailbox == place { window.show(.allInboxes, in: center) }
                }
            }
        }
    }

    static func empty(_ place: MailboxSelection, center: MailboxCenter, window: MailWindowState) {
        guard let folder = center.folder(place) else { return }
        attempt {
            let count = try await center.messageCount(in: place)
            confirm(title: L10n.format("Empty “%@”?", folder.name), words: MailFolderAction.wordsForEmptying(count: count),
                    action: L10n.string("Empty")) {
                attempt {
                    _ = try await center.empty(place)
                    if window.mailbox == place { window.select(nil, in: center) }
                }
            }
        }
    }

    private static func tell(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = MailboxCenter.failure(error).message
        alert.addButton(withTitle: L10n.string("OK"))
        present(alert) { _ in }
    }

    static func confirm(title: String, words: String, action: String, isDestructive: Bool = true, perform: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = words
        alert.addButton(withTitle: action).hasDestructiveAction = isDestructive
        alert.addButton(withTitle: L10n.string("Cancel"))
        present(alert) { if $0 == .alertFirstButtonReturn { perform() } }
    }

    private static func ask(title: String, name: String, confirm: String, perform: @escaping @MainActor (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = name
        field.setAccessibilityLabel(L10n.string("Mailbox name"))
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: L10n.string("Cancel"))
        alert.window.initialFirstResponder = field
        present(alert) { response in
            let chosen = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn, !chosen.isEmpty, chosen != name { perform(chosen) }
        }
    }

    private static func present(_ alert: NSAlert, then: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return then(alert.runModal()) }
        alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { then(response) } }
    }
}

struct MailFolderMenuItems: View {
    let place: MailboxSelection
    let center: MailboxCenter
    let window: MailWindowState
    let openLink: (URL) -> Void

    var body: some View {
        ForEach(Array(MailFolderAction.offered(for: place, in: center).enumerated()), id: \.offset) { _, action in
            item(action)
        }
    }

    @ViewBuilder private func item(_ action: MailFolderAction) -> some View {
        switch action {
        case let .favorite(isOn):
            Button(L10n.string(isOn ? "Remove from favorites" : "Add to favorites")) { toggleFavorite() }
        case .create:
            Divider()
            Button(L10n.string("New mailbox inside…")) {
                guard let accountID = place.accountID else { return }
                MailFolderDialogs.create(in: accountID, under: place, center: center, window: window)
            }
        case .rename:
            Button(L10n.string("Rename…")) { MailFolderDialogs.rename(place, center: center, window: window) }
        case let .delete(deletion):
            Button(L10n.string("Delete…")) { MailFolderDialogs.delete(place, deletion, center: center, window: window) }
        case .empty:
            Divider()
            Button(L10n.string("Empty…")) { MailFolderDialogs.empty(place, center: center, window: window) }
        case .openInGmail:
            Divider()
            Button(L10n.string("Open in Gmail")) {
                Task { if let url = await center.emptyingElsewhere(place) { openLink(url) } }
            }
        }
    }

    private func toggleFavorite() {
        guard let accountID = place.accountID, let folder = center.folder(place) else { return }
        MailFolderDialogs.attempt { try await center.toggleFavorite(.folder(folder.id, of: accountID, named: folder.name)) }
    }
}
