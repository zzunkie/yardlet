import SwiftUI

struct ServiceAccountList: View {
    let center: ConnectorCenter
    let provider: ConnectorAccountProvider
    @Binding var newAccountServices: Set<LocalConnectorService>
    @State private var removingAccount: UUID?
    @State private var editingGoogleAccount: ConnectorCenter.ServiceAccount?
    @State private var addingToMail: ConnectorCenter.ServiceAccount?
    @State private var calendarIssue: String?
    @State private var calendarSigningIn = false

    private var canSignIn: Bool { center.canSignIn(with: provider) }
    private var signInServices: [LocalConnectorService] { center.signInServices(provider) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let list = center.accounts(provider)
            if let calendarIssue {
                Text(calendarIssue).font(.caption).foregroundStyle(.badTint)
            }
            if !list.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, account in
                        if index > 0 { Divider() }
                        accountRow(account)
                    }
                }
                .padding(.horizontal, 10)
                .background(ParityTheme.subtleFill.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if provider == .microsoft { microsoftSignIn(listIsEmpty: list.isEmpty) }
        }
        .padding(.top, 2)
        .sheet(item: $editingGoogleAccount) { account in
            GoogleAccountClientSheet(center: center, account: account)
        }
        .sheet(item: $addingToMail) { account in
            if let address = account.address { GoogleMailboxAppPasswordSheet(center: center, address: address) }
        }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { removingAccount != nil },
                                                               set: { if !$0 { removingAccount = nil } })) {
            Button(L10n.string("Remove"), role: .destructive) {
                if let id = removingAccount { center.removeAccount(id) }
                removingAccount = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { removingAccount = nil }
        } message: {
            Text(L10n.string("Tasks stop using its services, and Yardlet signs out of the account."))
        }
    }

    private func microsoftSignIn(listIsEmpty: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ForEach(signInServices) { service in
                    Toggle(service.shortName, isOn: Binding(
                        get: { newAccountServices.contains(service) },
                        set: { on in
                            if on { newAccountServices.insert(service) } else { newAccountServices.remove(service) }
                        }))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
                Spacer(minLength: 6)
                Button {
                    center.addAccount(services: newAccountServices)
                } label: {
                    Label(listIsEmpty ? L10n.string("Sign in with Microsoft") : L10n.string("Add another Microsoft account"),
                          systemImage: "person.badge.plus")
                }
                .parityProminentButton()
                .controlSize(.small)
                .disabled(!canSignIn || newAccountServices.intersection(signInServices).isEmpty)
            }
            if !canSignIn {
                Text(L10n.string("Save the Microsoft app first.")).font(.caption).foregroundStyle(.secondaryText)
            }
        }
    }

    private var removalTitle: String {
        let account = center.accounts(provider).first { $0.id == removingAccount }
        return L10n.format("Remove %@?", account?.address ?? provider.accountWord)
    }

    private func accountRow(_ account: ConnectorCenter.ServiceAccount) -> some View {
        let row = ServiceAccountRow(account, in: center)
        let inMail = provider == .google && center.isShownInMailbox(account)
        let missingFromMail = provider == .google && center.googleAccountsMissingFromMailbox.contains { $0.id == account.id }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(row.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if let busyWord = row.busyWord {
                    ProgressView().controlSize(.mini)
                    Text(busyWord)
                        .font(.caption)
                        .foregroundStyle(.secondaryText)
                    Button(L10n.string("Cancel")) {
                        if let first = row.enabled.first { center.cancelConnect(first.id) }
                    }
                    .controlSize(.small)
                } else if let action = row.action {
                    Button(action.title) {
                        if row.needsClient {
                            editingGoogleAccount = account
                        } else if let first = row.enabled.first {
                            account.address == nil ? center.connect(first.id) : center.reconnect(first.id)
                        }
                    }
                    .controlSize(.small)
                    .disabled(provider == .microsoft && !canSignIn)
                } else if missingFromMail {
                    Button(L10n.string("Show in Mail")) { addingToMail = account }
                        .controlSize(.small)
                        .help(L10n.string("Gmail's agent tools are connected, but Mail signs in separately."))
                }
                Menu {
                    if row.canReconnect, let first = row.enabled.first {
                        Button(L10n.string("Reconnect")) { center.reconnect(first.id) }
                    }
                    if provider == .google {
                        if missingFromMail {
                            Button(L10n.string("Show in Mail with an app password…")) { addingToMail = account }
                        }
                        Button(L10n.string("Change OAuth client for this account…")) { editingGoogleAccount = account }
                        if center.googleBuiltInApp != nil {
                            Button(L10n.string("Sign in to Google for Yardlet Calendar")) {
                                calendarSigningIn = true
                                calendarIssue = nil
                                Task {
                                    defer { calendarSigningIn = false }
                                    do { try await center.signInGoogleCalendarUI(account: account.id) }
                                    catch is CancellationError {}
                                    catch { calendarIssue = error.localizedDescription }
                                }
                            }
                            .disabled(calendarSigningIn)
                        }
                    }
                    Divider()
                    Button(provider.removalWord, role: .destructive) {
                        removingAccount = account.id
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.format("More for %@", row.name))
            }
            if account.services.contains(where: { $0.hasGoogleUISignIn }) {
                Label(L10n.string("Yardlet Calendar connected"), systemImage: "calendar")
                    .font(.caption).foregroundStyle(.secondaryText)
            }
            if inMail {
                Label(L10n.string("Shown in Mail"), systemImage: "envelope")
                    .font(.caption).foregroundStyle(.secondaryText)
            }
            SentAttachmentFlow(spacing: 6, alignsTrailing: false) {
                ForEach(row.chips) { chip in serviceChip(chip, account: account) }
            }
            ForEach(row.reasons, id: \.self) { reason in
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.badTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(row.notes, id: \.self) { note in
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(note)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.name)
    }

    private func serviceChip(_ chip: ServiceAccountRow.Chip, account: ConnectorCenter.ServiceAccount) -> some View {
        Button {
            Task { await center.setService(chip.service, on: !chip.isOn, account: account.id) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: chip.isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chip.isOn ? AnyShapeStyle(chip.state?.color ?? ParityTheme.accent) : AnyShapeStyle.tertiaryText)
                Text(chip.service.shortName)
                    .foregroundStyle(chip.isOn ? AnyShapeStyle(.primary) : AnyShapeStyle.secondaryText)
                if !chip.note.isEmpty {
                    Text(chip.note)
                        .foregroundStyle(.secondaryText)
                }
            }
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(minHeight: 22)
            .fixedSize()
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(chip.isOn ? ParityTheme.subtleFill : Color.clear)
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(ParityTheme.separator, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .disabled(!chip.canPress)
        .help(chip.help)
        .accessibilityLabel(chip.service.name)
        .accessibilityValue(chip.value)
    }
}

private struct GoogleAccountClientSheet: View {
    let center: ConnectorCenter
    let account: ConnectorCenter.ServiceAccount
    @Environment(\.dismiss) private var dismiss
    @State private var client: GoogleClientDraft
    @State private var issue: String?
    @State private var saving = false

    init(center: ConnectorCenter, account: ConnectorCenter.ServiceAccount) {
        self.center = center
        self.account = account
        _client = State(initialValue: GoogleClientDraft(id: account.services.first?.googleOAuthClientID ?? ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(account.address ?? L10n.string("Google account")).font(.headline)
            GooglePersonalModeLink()
            GoogleClientFields(client: $client, takesInitialFocus: true)
            if let issue { Text(issue).font(.caption).foregroundStyle(.badTint) }
            HStack {
                Spacer()
                Button(L10n.string("Cancel")) { dismiss() }
                Button(account.enabled.isEmpty ? L10n.string("Save") : L10n.string("Reconnect")) {
                    guard client.valid, !saving else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await center.saveGoogleClient(account: account.id, clientID: client.id, secret: client.secret)
                            if let first = account.services.first(where: { $0.localService.map(account.enabled.contains) == true }) {
                                center.reconnect(first.id)
                            }
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }
                .modalConfirm()
                .disabled(!client.valid)
            }
        }
        .disabled(saving)
        .padding(20)
        .frame(width: 440)
        .modalKeyboardScope(isBusy: saving) { dismiss() }
    }
}
