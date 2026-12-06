import SwiftUI

struct VaultPickerView: View {
    static let width: CGFloat = 372

    @ObservedObject var vault: VaultCenter
    let origin: String?
    var kind: VaultPickerKind? = nil
    var first: UUID? = nil
    @Binding var query: String
    let onPick: (VaultItem) -> Void
    let onCopyPassword: (VaultItem) -> Void
    @State private var selected: UUID?
    @State private var keyed: UUID?
    @State private var listHeight: CGFloat = 0
    @FocusState private var isSearchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let found = vault.pickerItems(for: origin, matching: query, kind: kind, first: first)
        let rows = found.here + found.elsewhere
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 8) {
            searchField(rows)
            ScrollViewReader { proxy in
                ScrollView {
                    list(found, searching: searching)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .onChange(of: keyed) { _, id in if let id { proxy.scrollTo(id) } }
            }
            .frame(height: min(max(listHeight, 24), 320))
        }
        .padding(10)
        .frame(width: Self.width)
        .modalListNavigation(rows.map(\.id), selection: Binding(get: { selected }, set: { selected = $0; keyed = $0 }),
                             choose: { id in if let item = rows.first(where: { $0.id == id }) { onPick(item) } })
        .modalInitialFocus($isSearchFocused)
        .modalKeyboardScope(back: {
            guard !query.isEmpty else { return false }
            query = ""
            return true
        }, dismiss: { dismiss() })
        .onChange(of: query) { selected = rows.first?.id }
        .onChange(of: rows.map(\.id), initial: true) { _, ids in
            if selected.map(ids.contains) != true { selected = ids.first }
        }
    }

    private func searchField(_ rows: [VaultItem]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.string("Search passwords"), text: $query)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .accessibilityLabel(L10n.string("Search passwords"))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
    }

    private func list(_ found: (here: [VaultItem], elsewhere: [VaultItem]), searching: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let origin, !searching || !found.here.isEmpty {
                header(siteTitle(VaultSite.host(of: origin)))
                if found.here.isEmpty { note(emptySiteNote) }
                ForEach(found.here) { row($0, here: true) }
            }
            if !found.elsewhere.isEmpty {
                header(kind == .code ? L10n.string("Other two-factor codes") : L10n.string("Other passwords"))
                ForEach(found.elsewhere) { row($0, here: false) }
            }
            if searching, found.here.isEmpty, found.elsewhere.isEmpty {
                note(kind == .code ? L10n.string("No matching two-factor codes") : L10n.string("No matching passwords"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func siteTitle(_ host: String) -> String {
        switch kind {
        case .signIn: L10n.format("Passwords for %@", host)
        case .code: L10n.format("Two-factor codes for %@", host)
        case nil: L10n.format("Saved for %@", host)
        }
    }

    private var emptySiteNote: String {
        switch kind {
        case .signIn: L10n.string("No password is saved for this site. Search for one saved elsewhere.")
        case .code: L10n.string("No two-factor code is saved for this site. Search for one saved elsewhere.")
        case nil: L10n.string("Nothing is saved for this site. Search for a sign-in or code saved elsewhere.")
        }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.top, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    private func row(_ item: VaultItem, here: Bool) -> some View {
        HStack(spacing: 2) {
            fillButton(item, here: here)
            if item.hasPassword, kind != .code {
                ParityIconButton(systemName: "doc.on.doc", help: L10n.format("Copy password for %@", item.accountTitle)) {
                    onCopyPassword(item)
                }
            }
        }
    }

    private func fillButton(_ item: VaultItem, here: Bool) -> some View {
        let place = item.sites.first.map { site in
            item.sites.count == 1 ? site : L10n.format("%@ and %lld more", site, Int64(item.sites.count - 1))
        } ?? L10n.string("No site")
        let detail = [item.accountDetail, here ? "" : place].filter { !$0.isEmpty }.joined(separator: " · ")
        let fills = item.kindTitle(for: kind)
        return Button { onPick(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbolName(for: kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.accountTitle)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(fills)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected == item.id ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { if $0 { selected = item.id } }
        .accessibilityLabel(item.accountTitle)
        .accessibilityValue([fills, detail].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

extension VaultItem {
    var accountDetail: String {
        let named = username.isEmpty ? L10n.string("No username")
            : name.caseInsensitiveCompare(username) == .orderedSame ? "" : name
        return ((fields ?? []).map(\.value) + [named]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func kindTitle(for kind: VaultPickerKind?) -> String {
        switch kind {
        case .code: L10n.string("Verification code")
        case .signIn: hasPassword ? L10n.string("Password") : L10n.string("Passkey")
        case nil:
            [hasPassword ? L10n.string("Password") : nil, hasPasskey ? L10n.string("Passkey") : nil,
             hasOneTimeCode ? L10n.string("Verification code") : nil].compactMap { $0 }.joined(separator: " · ")
        }
    }

    func symbolName(for kind: VaultPickerKind?) -> String {
        if kind == .code || !hasPassword && !hasPasskey { return "number" }
        return hasPassword ? "key.horizontal" : "person.badge.key"
    }
}
