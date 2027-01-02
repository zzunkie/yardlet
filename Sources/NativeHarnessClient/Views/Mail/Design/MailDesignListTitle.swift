import SwiftUI

struct MailDesignListTitle: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let onRefresh: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            Button { window.showsFolders.toggle() } label: { title }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(window.showsFolders ? L10n.string("Mailboxes") : name)
                .accessibilityValue(L10n.string(window.showsFolders ? "Expanded" : "Collapsed"))
                .accessibilityHint(L10n.string("Mailboxes"))
                .mailSpringOpens(window) { window.showsFolders = true }
            Spacer(minLength: 0)
            if center.isLoading || window.isSearching || center.loadingFolders.contains(window.mailbox) {
                DesignSpinner(size: 12, label: L10n.string("Loading mail…"))
            }
            if !window.showsFolders { filter }
        }
        .padding(.leading, SidebarMetrics.rowInset + 13)
        .padding(.trailing, SidebarMetrics.rowInset + 6)
        .frame(height: DesignMailMetrics.listTitle * scale)
    }

    private var folder: MailFolder? { window.searchResults == nil ? center.folder(window.mailbox) : nil }

    private var account: MailAccount? {
        window.searchResults == nil ? window.mailbox.accountID.flatMap(center.account) : nil
    }

    private var name: String {
        if let person = window.person { return person.name }
        if window.searchResults != nil { return L10n.string("Search results") }
        if window.mailbox == .promotions { return L10n.string("Promotions & news") }
        return folder?.name ?? L10n.string("All inboxes")
    }

    private var count: Int? {
        guard window.searchResults == nil else { return nil }
        let count = switch window.mailbox {
        case .allInboxes: center.unreadInInboxes
        case .promotions: center.promotionThreads.filter(\.isUnread).count
        case .folder: folder?.unreadCount ?? 0
        }
        return count > 0 ? count : nil
    }

    private var title: some View {
        HStack(spacing: 7) {
            if window.showsFolders {
                Text(L10n.string("Mailboxes")).fontWeight(.semibold).foregroundStyle(ParityTheme.text)
            } else {
                place
            }
            Image(systemName: window.showsFolders ? "chevron.up" : "chevron.down")
                .font(.system(size: 9 * scale, weight: .bold))
                .foregroundStyle(ParityTheme.text2)
        }
        .font(.parity(.body, scale: scale))
        .lineLimit(1)
        .frame(height: DesignMailMetrics.listTitle * scale)
        .contentShape(.rect)
    }

    @ViewBuilder private var place: some View {
        if let account, center.accounts.count > 1 {
            Circle().fill(MailAccountTint.color(of: account.id, in: center, colorScheme)).frame(width: 8, height: 8)
                .help(account.address)
        }
        if let folder, let account, let parent = MailFolderPath.parents(of: folder, in: center.folders[account.id] ?? []).last {
            Text(parent).foregroundStyle(ParityTheme.text2).layoutPriority(-1)
            Image(systemName: "chevron.right").font(.system(size: 8 * scale, weight: .bold)).foregroundStyle(ParityTheme.text2)
        }
        Text(name).fontWeight(.semibold).foregroundStyle(ParityTheme.text)
        if let count {
            Text("\(count)")
                .font(.parity(.control, scale: scale).monospacedDigit())
                .foregroundStyle(ParityTheme.text2)
                .fixedSize()
        }
    }

    private var filter: some View {
        Menu {
            Toggle(L10n.string("Unread"), isOn: filterBinding(\.unread))
            Toggle(L10n.string("Starred"), isOn: filterBinding(\.starred))
            Toggle(L10n.string("Has attachment"), isOn: filterBinding(\.withFiles))
            if center.accounts.contains(where: { center.abilities(of: $0.id).supportsPromotionsSplit }) {
                Divider()
                Toggle(L10n.string("Group promotions and newsletters"), isOn: Binding(
                    get: { center.groupsPromotions },
                    set: { groups in
                        if !groups, window.mailbox == .promotions { window.show(.allInboxes, in: center) }
                        Task { await center.setGroupsPromotions(groups) }
                    }))
            }
            Divider()
            Button(L10n.string("Select multiple")) { window.picks.start() }
            Button(L10n.string("Refresh mail"), action: onRefresh)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(MailFilterButtonStyle(isOn: window.filter.isActive))
        .fixedSize()
        .help(L10n.string("Filter mail"))
        .accessibilityLabel(L10n.string("Filter mail"))
        .accessibilityAddTraits(window.filter.isActive ? .isSelected : [])
    }

    private func filterBinding(_ path: WritableKeyPath<MailListFilter, Bool>) -> Binding<Bool> {
        Binding(get: { window.filter[keyPath: path] }, set: { isOn in
            window.filter[keyPath: path] = isOn
            window.picks.clear()
        })
    }
}

private struct MailFilterButtonStyle: ButtonStyle {
    let isOn: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        let side = DesignMailMetrics.chip * scale
        configuration.label
            .font(.parity(.control, weight: .medium, scale: scale))
            .foregroundStyle(isOn ? ParityTheme.primaryActionForeground : ParityTheme.text2)
            .frame(width: side, height: side)
            .background(isOn ? ParityTheme.primaryActionFill : .clear, in: .circle)
            .contentShape(.circle)
            .parityPointer()
    }
}

enum MailAccountTint {
    private static let inks: [(light: Int, dark: Int)] = [
        (0x2C5FA8, 0x8FB7EE), (0x2B7350, 0x8ED0A8), (0x6A49A8, 0xC7ACF2), (0x9A4A1F, 0xF0B48E), (0x8A3A66, 0xEBA6CB),
        (0x5E6366, 0xB9BDC2),
    ]

    static func ink(at index: Int, dark: Bool) -> Int {
        let pair = inks[index % inks.count]
        return dark ? pair.dark : pair.light
    }

    @MainActor
    static func color(of id: UUID, in center: MailboxCenter, _ scheme: ColorScheme) -> Color {
        let value = ink(at: center.accounts.firstIndex { $0.id == id } ?? 0, dark: scheme == .dark)
        return Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
