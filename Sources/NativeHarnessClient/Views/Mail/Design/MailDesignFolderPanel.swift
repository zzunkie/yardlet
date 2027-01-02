import SwiftUI

struct MailDesignFolderPanel: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let lines = MailFolderPanelLine.lines(in: center, window: window, listsFavorites: false)
        VStack(spacing: 0) {
            if MailFolderPanelLine.offersSearch(in: center) {
                DesignField(label: L10n.string("Find a mailbox"), text: $window.folds.query,
                            prompt: L10n.string("Find a mailbox"), kind: .search)
                    .padding(.horizontal, SidebarMetrics.rowInset + 4)
                    .padding(.bottom, 6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                    ForEach(lines) { line in row(line) }
                }
                .padding(.horizontal, SidebarMetrics.rowInset + 2)
                .padding(.bottom, 12)
            }
        }
        .onExitCommand { window.showsFolders = false }
        .onDisappear { window.folds.query = "" }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Mailboxes"))
    }

    @ViewBuilder private func row(_ line: MailFolderPanelLine) -> some View {
        switch line {
        case let .all(unread):
            MailFolderPanelRow(systemName: "tray.2", title: L10n.string("All inboxes"), count: unread,
                               isChosen: isChosen(.allInboxes)) { window.show(.allInboxes, in: center) }
        case let .promotions(unread):
            MailFolderPanelRow(systemName: "megaphone", title: L10n.string("Promotions & news"), count: unread,
                               isChosen: isChosen(.promotions)) { window.show(.promotions, in: center) }
        case let .account(account, unread, isOpen):
            accountRow(account, unread: unread, isOpen: isOpen)
        case let .folder(folder, account, level, parent, isOpen):
            folderRow(folder, account, level: level, parent: parent, isOpen: isOpen)
        case let .strip(account, title, isOpen):
            MailFolderPanelRow(systemName: "ellipsis", title: title, shortTitle: L10n.string("More"), level: 1,
                               isOpen: isOpen) { toggleStrip(account.id) }
                .mailSpringOpens(window) { window.folds.openStrips.insert(account.id) }
        case let .failure(_, message):
            note(message)
        case .nothingFound:
            note(L10n.string("No mailboxes found"))
        case .favoritesHeading, .favorite, .rule:
            EmptyView()
        }
    }

    private func accountRow(_ account: MailAccount, unread: Int?, isOpen: Bool) -> some View {
        let toggle = { window.folds.toggledAccounts.formSymmetricDifference([account.id]) }
        return MailFolderPanelRow(tint: MailAccountTintSource(id: account.id, center: center), title: account.address, count: unread,
                                  isOpen: isOpen, action: toggle)
            .padding(.top, account.id == center.accounts.first?.id ? SidebarMetrics.groupBottomSpacing : SidebarMetrics.projectHeaderTopSpacing)
            .contextMenu {
                if center.abilities(of: account.id).managesFolders {
                    Button(L10n.string("New mailbox…")) {
                        MailFolderDialogs.create(in: account.id, under: nil, center: center, window: window)
                    }
                }
            }
            .mailSpringOpens(window) { if !isOpen { toggle() } }
    }

    private func folderRow(_ folder: MailFolder, _ account: MailAccount, level: Int, parent: String?, isOpen: Bool?) -> some View {
        let place = MailboxSelection.folder(accountID: account.id, folderID: folder.id)
        let favorite = MailFavorite.folder(folder.id, of: account.id, named: folder.name)
        let star: MailFolderPanelRow.Star? = center.keepsFavoritesHere ? .init(isOn: center.isFavorite(favorite)) {
            MailFolderDialogs.attempt { try await center.toggleFavorite(favorite) }
        } : nil
        return MailFolderPanelRow(
            systemName: folder.role == .label && account.provider != .gmail ? "folder" : MailFolderIcon.name(folder.role, all: false),
            title: folder.name, detail: parent, count: folder.unreadCount, level: level, isOpen: isOpen, isChosen: isChosen(place),
            star: star, fold: isOpen == nil ? nil : { window.folds.openFolders.formSymmetricDifference([place]) },
            action: { window.show(place, in: center) })
            .modifier(MailFolderPlace(place: place, center: center, window: window))
    }

    private func isChosen(_ place: MailboxSelection) -> Bool { window.searchResults == nil && window.mailbox == place }

    private func toggleStrip(_ id: UUID) { window.folds.openStrips.formSymmetricDifference([id]) }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.parity(.caption, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
    }
}

private struct MailFolderPlace: ViewModifier {
    let place: MailboxSelection
    let center: MailboxCenter
    let window: MailWindowState
    @State private var isOver = false
    @Environment(\.openMailLink) private var openLink

    func body(content: Content) -> some View {
        content
            .overlay {
                if isOver { SidebarMetrics.rowShape().strokeBorder(ParityTheme.text, lineWidth: 1.5).allowsHitTesting(false) }
            }
            .contextMenu { MailFolderMenuItems(place: place, center: center, window: window,
                                               openLink: openLink?.open ?? { OutsideBrowser.open($0) }) }
            .onDrop(of: [.yardletMailReference], delegate: MailFolderDrop(place: place, center: center, window: window, isOver: $isOver))
    }
}

struct OpenMailLinkAction: Equatable {
    let open: @MainActor (URL) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var openMailLink: OpenMailLinkAction? = nil
}
