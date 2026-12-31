import SwiftUI

struct VaultWalletSection: View {
    @ObservedObject var vault: VaultCenter
    @State private var editing: Editing?
    @State private var confirmsDeleting = false
    @State private var failure: String?

    private enum Editing: Identifiable {
        case address(VaultAddress?)
        case card(VaultCard?)

        var id: String {
            switch self {
            case .address(let address): "address-\(address?.id.uuidString ?? "new")"
            case .card(let card): "card-\(card?.id.uuidString ?? "new")"
            }
        }
    }

    var body: some View {
        let wallet = vault.wallet
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Addresses and cards"))
                .font(SettingsMetrics.groupTitleFont)
            VStack(alignment: .trailing, spacing: 8) {
                VStack(spacing: 0) {
                    switchRow
                    ForEach(wallet.addresses) { address in
                        Divider()
                        row(systemName: "house", title: address.title, detail: address.detail) {
                            editing = .address(address)
                        }
                    }
                    ForEach(wallet.cards) { card in
                        Divider()
                        row(systemName: "creditcard", title: card.label, detail: card.detail) {
                            editing = .card(card)
                        }
                    }
                }
                .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
                .parityCard()
                HStack(spacing: 8) {
                    if !wallet.isEmpty {
                        Button(L10n.string("Delete All Addresses and Cards…"), role: .destructive) { confirmsDeleting = true }
                    }
                    Spacer(minLength: 8)
                    if let failure {
                        Text(failure).font(SettingsMetrics.detailFont).foregroundStyle(.badTint).lineLimit(2)
                    }
                    Button(L10n.string("Add Address…")) { editing = .address(nil) }
                    Button(L10n.string("Add Card…")) { editing = .card(nil) }
                }
                .controlSize(.small)
                .disabled(!vault.isAllowedBuild)
            }
        }
        .task(id: vault.isAllowedBuild) {
            if vault.isAllowedBuild { await vault.loadWallet() }
        }
        .alert(L10n.string("Delete all saved addresses and cards?"), isPresented: $confirmsDeleting) {
            Button(L10n.string("Delete All"), role: .destructive) {
                Task {
                    do { try await vault.deleteWallet() } catch { failure = error.localizedDescription }
                }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(HostWords.walletDeletion)
        }
        .sheet(item: $editing) { editing in
            switch editing {
            case .address(let address): VaultAddressSheet(vault: vault, address: address) { self.editing = nil }
            case .card(let card): VaultCardSheet(vault: vault, card: card) { self.editing = nil }
            }
        }
    }

    private var switchRow: some View {
        SettingsRow(setting: .addressesAndCards) {
            Toggle(YardletSetting.addressesAndCards.title, isOn: Binding(
                get: { vault.offersWallet }, set: { vault.isWalletEnabled = $0 }))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!vault.isAllowedBuild)
        }
    }

    private func row(systemName: String, title: String, detail: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VaultSettingsIcon(systemName: systemName)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(SettingsMetrics.titleFont).lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail).font(SettingsMetrics.detailFont).foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiaryText)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }
}

private struct VaultWalletSheetFrame<Fields: View>: View {
    let title: String
    let canDelete: Bool
    let canSave: Bool
    let failure: String?
    let onDelete: () async -> Void
    let onCancel: () -> Void
    let onSave: () async -> Void
    @State private var submitting = false
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                fields()
            }
            .textFieldStyle(.roundedBorder)
            .padding(20)
            Divider()
            HStack(spacing: 8) {
                if canDelete { Button(L10n.string("Delete"), role: .destructive) { submit(onDelete) } }
                if let failure {
                    Text(failure).font(SettingsMetrics.detailFont).foregroundStyle(.badTint).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button(L10n.string("Cancel"), action: onCancel)
                Button(L10n.string("Save")) { submit(onSave) }.modalConfirm().disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .disabled(submitting)
        .frame(width: 480)
        .background(ParityTheme.canvas)
        .modalKeyboardScope(isBusy: submitting, dismiss: onCancel)
    }

    private func submit(_ operation: @escaping () async -> Void) {
        guard !submitting else { return }
        submitting = true
        Task {
            await operation()
            submitting = false
        }
    }
}

private func walletLabel(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondaryText).gridColumnAlignment(.trailing)
}

struct VaultAddressSheet: View {
    @ObservedObject var vault: VaultCenter
    private let onDone: () -> Void
    @State private var draft: VaultAddressDraft
    @State private var failure: String?
    @FocusState private var isNameFocused: Bool

    init(vault: VaultCenter, address: VaultAddress?, onDone: @escaping () -> Void) {
        self.vault = vault
        self.onDone = onDone
        _draft = State(initialValue: VaultAddressDraft(address))
    }

    var body: some View {
        VaultWalletSheetFrame(title: draft.title, canDelete: draft.original != nil, canSave: draft.canSave,
                              failure: failure, onDelete: delete, onCancel: onDone, onSave: save) {
            GridRow {
                walletLabel(L10n.string("Name"))
                TextField(designPrompt: L10n.string("Name"), text: $draft.address.name)
                    .focused($isNameFocused)
                    .modalInitialFocus($isNameFocused)
            }
            row(L10n.string("Organization"), $draft.address.organization)
            GridRow {
                walletLabel(L10n.string("Street"))
                TextField(designPrompt: L10n.string("Street"), text: $draft.address.street, axis: .vertical).lineLimit(2...4)
                    .wrapsBetweenWords()
            }
            row(L10n.string("City"), $draft.address.city)
            row(L10n.string("State or province"), $draft.address.region)
            row(L10n.string("Postal code"), $draft.address.postalCode)
            row(L10n.string("Country"), $draft.address.country)
            row(L10n.string("Phone"), $draft.address.phone)
            row(L10n.string("Email"), $draft.address.email)
        }
    }

    private func row(_ title: String, _ value: Binding<String>) -> some View {
        GridRow {
            walletLabel(title)
            TextField(designPrompt: title, text: value)
        }
    }

    private func save() async {
        do {
            try await draft.save(in: vault)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func delete() async {
        do {
            try await vault.deleteWalletEntry(draft.address.id)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct VaultCardSheet: View {
    @ObservedObject var vault: VaultCenter
    private let onDone: () -> Void
    @State private var draft: VaultCardDraft
    @State private var failure: String?
    @FocusState private var isNameFocused: Bool

    init(vault: VaultCenter, card: VaultCard?, onDone: @escaping () -> Void) {
        self.vault = vault
        self.onDone = onDone
        _draft = State(initialValue: VaultCardDraft(card))
    }

    var body: some View {
        VaultWalletSheetFrame(title: draft.title, canDelete: draft.original != nil, canSave: draft.card != nil,
                              failure: failure, onDelete: delete, onCancel: onDone, onSave: save) {
            GridRow {
                walletLabel(L10n.string("Name on card"))
                TextField(designPrompt: L10n.string("Name on card"), text: $draft.name)
                    .focused($isNameFocused)
                    .modalInitialFocus($isNameFocused)
            }
            GridRow {
                walletLabel(L10n.string("Card number"))
                SecureField(L10n.string("Card number"), text: $draft.number,
                            prompt: draft.original.map { _ in Text(L10n.string("Unchanged")) })
                    .foregroundColor(draft.isNumberWrong ? .badTint : nil)
            }
            GridRow {
                walletLabel(L10n.string("Expires"))
                HStack(spacing: 6) {
                    TextField(L10n.string("Month"), text: $draft.month, prompt: Text(verbatim: "MM").designPrompt).frame(width: 56)
                    Text(verbatim: "/").foregroundStyle(.secondaryText)
                    TextField(L10n.string("Year"), text: $draft.year, prompt: Text(verbatim: "YYYY").designPrompt).frame(width: 72)
                }
                .foregroundColor(draft.isExpiryWrong ? .badTint : nil)
            }
            GridRow {
                walletLabel(L10n.string("Nickname"))
                TextField(designPrompt: L10n.string("Nickname"), text: $draft.nickname)
            }
        }
    }

    private func save() async {
        guard draft.card != nil else { return }
        do {
            try await draft.save(in: vault)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func delete() async {
        guard let original = draft.original else { return }
        do {
            try await vault.deleteWalletEntry(original.id)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }
}
