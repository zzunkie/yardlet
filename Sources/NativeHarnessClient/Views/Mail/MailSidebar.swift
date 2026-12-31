import AppKit
import SwiftUI

struct MailListRail: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let onNewMessage: () -> Void
    let onRefresh: () -> Void
    var googleAccountsMissingFromMail: [String] = []
    var onAddGoogleAccountsToMail: () -> Void = {}
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    var body: some View {
        VStack(spacing: 0) {
            SidebarSearchField(placeholder: L10n.string("Search mail"), text: $window.searchText)
                .padding(.horizontal, SidebarMetrics.rowInset + 4)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .onSubmit { window.showsFolders = false; window.runSearch(in: center) }
                .task(id: window.searchText) {
                    guard !window.searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
                        window.clearSearch()
                        return
                    }
                    window.showsFolders = false
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    window.runSearch(in: center)
                }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if window.showsFolders {
                        MailFolderTree(center: center, window: window)
                    } else {
                        listHeading
                        let rows = window.rows(in: center)
                        let showsAccount = window.mailbox == .allInboxes && center.accounts.count > 1
                        let setAside = center.folder(window.mailbox)?.role.isSetAside == true
                        ForEach(rows) { thread in
                            let me = center.account(thread.id.accountID)?.address
                            let account = showsAccount ? center.account(thread.id.accountID) : nil
                            let isSelected = window.selection == thread.id
                            if NewDesign.isOn {
                                MailDesignThreadRow(thread: thread, me: me, account: account, isSetAside: setAside,
                                                    isSelected: isSelected) { open(thread.id) }
                                    .contextMenu {
                                        if let openInNewTab {
                                            Button(L10n.string("Open in New Tab")) { openInNewTab.open(.mail(thread.id)) }
                                        }
                                    }
                            } else {
                                MailThreadRow(thread: thread, me: me, account: account, isSetAside: setAside,
                                              isSelected: isSelected) { window.select(thread.id, in: center) }
                            }
                        }
                        if rows.isEmpty { emptyLine } else if let text = MailListText.ending(in: center, window: window) { line(text) }
                        if !rows.isEmpty, window.searchResults == nil, window.searchText.isEmpty,
                           center.hasMore(window.mailbox) {
                            HStack { Spacer(); ProgressView().controlSize(.mini); Spacer() }
                                .frame(height: 32)
                                .onAppear { Task { await center.loadMore(window.mailbox) } }
                                .accessibilityLabel(L10n.string("Loading mail…"))
                        }
                    }
                }
                .padding(.horizontal, SidebarMetrics.rowInset + 2)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            if !googleAccountsMissingFromMail.isEmpty { googleNote }
        }
        .innerRailSurface()
    }

    private func open(_ thread: MailThreadKey) {
        if let openInNewTab, RemoteHostView.isCommandClick(NSApp.currentEvent) { return openInNewTab.open(.mail(thread)) }
        window.select(thread, in: center)
    }

    private var googleNote: some View {
        let accounts = googleAccountsMissingFromMail
        return VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(ParityTheme.separator).frame(height: 1).padding(.horizontal, -12)
            Text(MailListText.missingGoogleAccounts(accounts))
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondaryText)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(accounts.joined(separator: ", "))
            Button(L10n.string("Add to Mail…"), action: onAddGoogleAccountsToMail)
                .parityLinkButton()
                .font(.system(size: 11.5 * scale, weight: .medium))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var listHeading: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            HStack(spacing: 8) {
                Button { window.showsFolders = true } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 10 * scale, weight: .semibold))
                        Text(L10n.string("Mailboxes"))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .accessibilityLabel(L10n.string("Mailboxes"))
                Spacer()
                if !NewDesign.isOn {
                    headingButton(L10n.string("New message"), systemName: "square.and.pencil", action: onNewMessage)
                        .disabled(window.isLeaving)
                }
                if center.isLoading || window.isSearching || center.loadingFolders.contains(window.mailbox) {
                    ProgressView().controlSize(.mini).frame(width: 22, height: 22)
                } else {
                    headingButton(L10n.string("Refresh mail"), systemName: "arrow.clockwise") {
                        onRefresh()
                        Task { await center.load(window.mailbox) }
                    }
                }
            }
            .font(.yardlet(.caption, scale: scale).weight(.semibold))
            .foregroundStyle(.secondaryText)
            let folder = center.folder(window.mailbox)
            HStack(spacing: 6) {
                Image(systemName: MailFolderIcon.name(window.searchResults != nil ? nil : folder?.role, all: window.mailbox == .allInboxes))
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(folder?.role.isSetAside == true ? AnyShapeStyle(Color.badTint) : AnyShapeStyle.secondaryText)
                Text(MailListText.title(in: center, window: window))
                    .font(.system(size: 13 * scale, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let account = window.mailbox.accountID.flatMap(center.account) {
                    Text(account.shortName).font(.system(size: 11 * scale)).foregroundStyle(.secondaryText).lineLimit(1)
                }
            }
            if window.searchResults == nil, let folder, folder.role.isSetAside,
               let account = window.mailbox.accountID.flatMap(center.account) {
                Text(MailListText.note(on: folder.role, provider: account.provider))
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = MailListText.failure(in: center, window: window) {
                Text(failure)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 13 - SidebarMetrics.rowInset)
        .padding(.bottom, 6)
    }

    private func headingButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(title)
        .accessibilityLabel(title)
        .frame(width: 22, height: 22)
    }

    @ViewBuilder private var emptyLine: some View {
        if let text = MailListText.empty(in: center, window: window) { line(text) }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 12 * scale)).foregroundStyle(.secondaryText).padding(10)
    }
}

struct MailFolderTree: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        row(title: L10n.string("All inboxes"), systemName: MailFolderIcon.name(nil, all: true), depth: 0,
            count: center.unreadInInboxes, selection: .allInboxes)
            .padding(.bottom, 6)
        ForEach(MailFolderLine.lines(in: center, window: window)) { line in
            switch line {
            case let .account(account, folded):
                disclosure(account.address, folded: folded, depth: 0) {
                    window.toggledAccounts.formSymmetricDifference([account.id])
                }
            case let .folder(folder, account, depth):
                row(folder, of: account, depth: depth)
            case let .labels(account, folded):
                disclosure(MailListText.labels(of: account.provider), folded: folded, depth: 1) {
                    window.foldedLabels.formSymmetricDifference([account.id])
                }
            case let .failure(_, message):
                Text(message).font(.system(size: 11 * scale)).foregroundStyle(.secondaryText)
                    .padding(.leading, 30).padding(.vertical, 4)
            case .gap:
                Spacer().frame(height: 6)
            }
        }
    }

    private func row(_ folder: MailFolder, of account: MailAccount, depth: Int) -> some View {
        row(title: folder.name, systemName: folder.role == .label && account.provider != .gmail ? "folder"
                : MailFolderIcon.name(folder.role, all: false), depth: depth,
            count: folder.unreadCount, role: folder.role,
            selection: .folder(accountID: account.id, folderID: folder.id), detail: account.address)
    }

    private func row(title: String, systemName: String, depth: Int, count: Int?, role: MailFolderRole? = nil,
                     selection: MailboxSelection, detail: String? = nil) -> some View {
        let isSelected = window.mailbox == selection
        return Button { window.show(selection, in: center) } label: {
            HStack(spacing: 7) {
                Image(systemName: systemName)
                    .font(.system(size: 12.5 * scale))
                    .foregroundStyle(role?.isSetAside == true ? AnyShapeStyle(Color.badTint) : AnyShapeStyle.secondaryText)
                    .frame(width: 18 * scale)
                Text(title).font(.system(size: 13 * scale)).lineLimit(1)
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: 11.5 * scale)).foregroundStyle(.secondaryText).monospacedDigit()
                }
            }
            .padding(.leading, 8 + CGFloat(depth) * 14)
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.rowHeight * scale)
            .background(isSelected ? ParityTheme.selectedFill : .clear, in: SidebarMetrics.rowShape())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(title)
        .accessibilityValue([detail, count.flatMap { MailText.count($0, in: role) }]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func disclosure(_ title: String, folded: Bool, depth: Int, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * scale, weight: .semibold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .frame(width: 12 * scale)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: SidebarMetrics.projectHeaderFontSize * scale, weight: .semibold))
            .foregroundStyle(.secondaryText)
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .frame(height: SidebarMetrics.projectHeaderHeight * scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(title)
        .accessibilityValue(L10n.string(folded ? "Collapsed" : "Expanded"))
    }
}

enum MailFolderIcon {
    static func name(_ role: MailFolderRole?, all: Bool) -> String {
        guard let role else { return all ? "tray.2" : "magnifyingglass" }
        return switch role {
        case .inbox: "tray"
        case .starred: "star"
        case .sent: "paperplane"
        case .drafts: "doc"
        case .archive: "archivebox"
        case .spam: "xmark.bin"
        case .trash: "trash"
        case .label: "tag"
        }
    }
}

struct MailThreadRow: View {
    let thread: MailThreadSummary
    let me: String?
    let account: MailAccount?
    var isSetAside = false
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.self) private var environment

    var body: some View {
        let primarySender = thread.senders.first ?? MailAddress(name: MailText.senders(thread, me: me), address: thread.id.threadID)
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 9 * scale) {
                ZStack(alignment: .topLeading) {
                    MailSenderInitial(address: primarySender, size: 26 * scale)
                        .padding(.top, 2 * scale)
                    if thread.isUnread {
                        Circle()
                            .fill(ParityTheme.accent)
                            .frame(width: 7.5 * scale, height: 7.5 * scale)
                            .overlay(Circle().stroke(ParityTheme.innerRail, lineWidth: 1.5))
                            .offset(x: -2, y: 0)
                    }
                }
                .padding(.leading, 8 * scale)
                VStack(alignment: .leading, spacing: 2.5 * scale) {
                    HStack(spacing: 4) {
                        Text(MailText.senders(thread, me: me))
                            .font(.system(size: 13 * scale, weight: thread.isUnread ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if thread.hasAttachments {
                            Image(systemName: "paperclip").font(.system(size: 10 * scale)).foregroundStyle(.secondaryText)
                        }
                        Text(MailText.listTime(thread.date))
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(thread.isUnread ? AnyShapeStyle(ParityTheme.accentText) : AnyShapeStyle.secondaryText)
                            .monospacedDigit()
                    }
                    HStack(spacing: 4) {
                        if thread.hasDraft {
                            Text(L10n.string("Draft"))
                                .font(.system(size: 12 * scale, weight: .semibold))
                                .foregroundStyle(ThemeContrast.readableTint(.warningTint,
                                    over: ThemeSurface.canvas.resolve(in: environment), in: environment))
                        }
                        Text(MailText.subject(thread.subject)).lineLimit(1)
                    }
                    .font(.system(size: 12.5 * scale, weight: thread.isUnread ? .semibold : .regular))
                    Text(account.map { "\($0.shortName) · \(thread.snippet)" } ?? thread.snippet)
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
            }
            .opacity(isSetAside ? 0.72 : 1)
            .padding(.vertical, 8 * scale)
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? AnyShapeStyle(ParityTheme.selectedFill)
                        : (isHovering ? AnyShapeStyle(ParityTheme.hoverFill) : AnyShapeStyle(.clear)),
                        in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(ParityTheme.accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 7 * scale)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MailText.senders(thread, me: me))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}

extension MailThreadRow {
    fileprivate var accessibilityValue: String { Self.accessibilityValue(thread, account: account) }

    static func accessibilityValue(_ thread: MailThreadSummary, account: MailAccount?) -> String {
        var parts: [String] = []
        if thread.isUnread { parts.append(L10n.string("Unread")) }
        parts.append(MailText.subject(thread.subject))
        if let account { parts.append(account.address) }
        parts.append(MailText.listTime(thread.date))
        return parts.joined(separator: ", ")
    }
}

private struct MailboxKey: EnvironmentKey {
    static let defaultValue: MailboxCenter? = nil
}

extension EnvironmentValues {
    var mailbox: MailboxCenter? {
        get { self[MailboxKey.self] }
        set { self[MailboxKey.self] = newValue }
    }
}

struct MailUnseenMark: View {
    let mailbox: MailboxCenter
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        if mailbox.hasUnseenMail {
            Circle()
                .fill(ParityTheme.accent)
                .frame(width: 6 * scale, height: 6 * scale)
                .accessibilityHidden(true)
        }
    }
}
