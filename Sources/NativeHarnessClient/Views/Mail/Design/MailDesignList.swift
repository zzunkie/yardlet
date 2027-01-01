import SwiftUI

struct MailDesignList: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let onRefresh: () -> Void
    let googleAccountsMissingFromMail: [String]
    let onAddGoogleAccountsToMail: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            SidebarSearchField(placeholder: L10n.string("Search mail"), text: $window.searchText)
                .padding(.horizontal, SidebarMetrics.rowInset + 4)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .onSubmit { search() }
                .task(id: window.searchText) {
                    guard !window.searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
                        if window.person == nil { window.clearSearch() }
                        return
                    }
                    window.showsFolders = false
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    search()
                }
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    MailDesignListTitle(center: center, window: window) {
                        onRefresh()
                        window.reload(in: center)
                    }
                    MailDesignFavorites(center: center, window: window)
                    ScrollView {
                        MailDesignRows(center: center, window: window)
                            .padding(.horizontal, SidebarMetrics.rowInset + 2)
                            .padding(.bottom, 12)
                    }
                }
                if window.showsFolders {
                    Color.clear.contentShape(.rect)
                        .onTapGesture { window.showsFolders = false }
                        .accessibilityHidden(true)
                    MailDesignFolderPanel(center: center, window: window)
                        .padding(.horizontal, SidebarMetrics.rowInset + 2)
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }
            }
            .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: window.showsFolders)
            if !googleAccountsMissingFromMail.isEmpty {
                MailGoogleNote(accounts: googleAccountsMissingFromMail, onAdd: onAddGoogleAccountsToMail)
            }
        }
        .innerRailSurface()
    }

    private func search() {
        window.showsFolders = false
        window.runSearch(in: center)
    }
}

struct MailDesignRows: View {
    let center: MailboxCenter
    let window: MailWindowState
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let rows = window.rows(in: center)
        let role = window.role(in: center)
        LazyVStack(alignment: .leading, spacing: 2) {
            notes
            if let line = MailPromotionsLine.line(in: center, window: window) {
                MailDesignPromotionsRow(line: line) { window.show(.promotions, in: center) }
            }
            ForEach(rows) { thread in
                MailDesignListRow(thread: thread, role: role, center: center, window: window)
            }
            if rows.isEmpty {
                if let text = window.filter.isActive && !center.isLoading
                    ? L10n.string("No messages found") : MailListText.empty(in: center, window: window) { words(text) }
            } else if let text = MailListText.ending(in: center, window: window) {
                words(text)
            }
            more(rows.isEmpty)
        }
    }

    @ViewBuilder private var notes: some View {
        if window.searchResults == nil, let folder = center.folder(window.mailbox), folder.role.isSetAside,
           let account = window.mailbox.accountID.flatMap(center.account) {
            words(MailListText.note(on: folder.role, provider: account.provider))
        }
        if let failure = MailListText.failure(in: center, window: window) { words(failure) }
    }

    @ViewBuilder private func more(_ isEmpty: Bool) -> some View {
        if window.searchResults == nil, window.searchText.isEmpty, center.hasMore(window.mailbox) {
            if window.filter.isActive {
                Button(L10n.string("Load more")) { Task { await center.loadMore(window.mailbox) } }
                    .designButton(.quiet, height: DesignMetrics.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            } else if !isEmpty {
                DesignSpinner(size: 13, label: L10n.string("Loading mail…"))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .onAppear { Task { await center.loadMore(window.mailbox) } }
            }
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(.parity(.caption, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
    }
}

struct MailDesignPromotionsRow: View {
    let line: MailPromotionsLine
    let onOpen: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Image(systemName: "megaphone")
                    .font(.parity(.control, weight: .medium, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 20 * scale)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("Promotions & news"))
                        .font(.parity(.control, weight: .medium, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                    Text(line.names)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                }
                Spacer(minLength: 4)
                Text("\(line.count)")
                    .font(.parity(.control, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * scale, weight: .bold))
                    .foregroundStyle(ParityTheme.text2)
            }
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(height: DesignMailMetrics.promotions * scale)
            .background(isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: ParityRadius.row + 2, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(L10n.string("Promotions & news"))
        .accessibilityValue("\(L10n.format("%lld unread", line.count)), \(line.names)")
    }
}
