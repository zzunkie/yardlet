import AppKit
import SwiftUI

struct VaultItemSheet: View {
    let vault: VaultCenter
    private let onDone: () -> Void
    private let uses: [VaultUse]
    @State private var draft: VaultItemDraft
    @State private var showsPassword = false
    @State private var confirmsDeleting = false
    @State private var deletedPasskeySites: [String] = []
    @State private var failure: String?
    @State private var submitting = false
    private enum SecretLoad { case loading, ready, failed }
    @State private var secretLoad: SecretLoad
    @State private var previousPasswords: [VaultPreviousPassword]?
    @FocusState private var isNameFocused: Bool

    init(vault: VaultCenter, item: VaultItem?, draftSites: [String] = [], draftUsername: String = "",
         onDone: @escaping () -> Void) {
        self.vault = vault
        _secretLoad = State(initialValue: item == nil ? .ready : .loading)
        self.onDone = onDone
        uses = item.map { vault.uses(of: $0.id, limit: 20) } ?? []
        _draft = State(initialValue: VaultItemDraft(item, sites: draftSites, username: draftUsername))
    }

    private var original: VaultItem? { draft.original }
    private var sites: [String]? { draft.sites(suffixes: vault.suffixes) }

    var body: some View {
        VStack(spacing: 0) {
            Text(original?.name ?? L10n.string("New sign-in"))
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                fields.disabled(secretLoad != .ready)
                if !uses.isEmpty { recentUses }
            }
            .padding(20)
            Divider()
            footer
        }
        .disabled(submitting)
        .frame(width: 520)
        .background(ParityTheme.canvas)
        .modalKeyboardScope(isBusy: submitting, dismiss: onDone)
        .task {
            guard let original, secretLoad == .loading else { return }
            let loaded = await vault.secret(of: original.id)
            guard !Task.isCancelled else { return }
            guard let secret = loaded else {
                secretLoad = .failed
                failure = HostWords.passwordUnreadable
                return
            }
            draft.read(secret)
            secretLoad = .ready
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didSendActionNotification)) { note in
            let action = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action
            guard action == #selector(NSText.copy(_:)) || action == #selector(NSText.cut(_:)) else { return }
            VaultClipboard.conceal(ifPartOf: [draft.password, draft.setupKey] + draft.secretFields.map(\.field.value)
                + (previousPasswords ?? []).map(\.password))
        }
        .alert(L10n.format("Delete “%@”?", original?.name ?? ""), isPresented: $confirmsDeleting) {
            Button(L10n.string("Delete"), role: .destructive, action: { submit(delete) })
            Button(L10n.string("Cancel"), role: .cancel) {}
        }
        .alert(L10n.string("Remove Yardlet's passkey on these sites too"), isPresented: Binding(
            get: { !deletedPasskeySites.isEmpty },
            set: { shown in
                guard !shown, !deletedPasskeySites.isEmpty else { return }
                deletedPasskeySites = []
                onDone()
            })) {
            Button(L10n.string("OK"), role: .cancel) {}
        } message: {
            Text(deletedPasskeySites.joined(separator: "\n"))
        }
    }

    private var fields: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                label(L10n.string("Name"))
                TextField(designPrompt: L10n.string("Name"), text: $draft.name)
                    .focused($isNameFocused)
                    .modalInitialFocus(secretLoad == .ready ? $isNameFocused : nil)
            }
            GridRow {
                label(L10n.string("Sites"))
                TextField(L10n.string("Sites"), text: $draft.sitesText, prompt: Text(verbatim: "example.com").designPrompt)
                    .foregroundColor(sites == nil ? .badTint : nil)
                    .overlay {
                        if sites == nil {
                            RoundedRectangle(cornerRadius: 5).stroke(Color.red.opacity(0.7))
                        }
                    }
            }
            GridRow {
                label(L10n.string("Username"))
                TextField(designPrompt: L10n.string("Username"), text: $draft.username)
            }
            ForEach(draft.formFields.indices, id: \.self) { index in
                GridRow {
                    label(draft.formFields[index].title)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 150, alignment: .trailing)
                    TextField(designPrompt: draft.formFields[index].title, text: $draft.formFields[index].value)
                }
            }
            GridRow {
                label(L10n.string("Password"))
                HStack(spacing: 6) {
                    Group {
                        if showsPassword {
                            TextField(L10n.string("Password"), text: $draft.password, prompt: unchangedPrompt(original?.hasPassword))
                        } else {
                            SecureField(L10n.string("Password"), text: $draft.password, prompt: unchangedPrompt(original?.hasPassword))
                        }
                    }
                    if original?.hasPassword == true {
                        Button(showsPassword ? L10n.string("Hide") : L10n.string("Show a saved password"),
                               action: togglePassword)
                    }
                    rowButton("plus", L10n.string("Add Secret Field")) {
                        draft.secretFields.append(VaultItemDraft.SecretField(saved: nil))
                    }
                }
            }
            ForEach($draft.secretFields) { $row in
                GridRow {
                    if row.saved == nil {
                        TextField(L10n.string("Field name"), text: $row.field.label, prompt: Text(L10n.string("Field name")).designPrompt)
                            .frame(width: 150)
                            .gridColumnAlignment(.trailing)
                    } else {
                        label(row.field.title)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 150, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Group {
                            if row.shows {
                                TextField(designPrompt: row.field.title, text: $row.field.value)
                            } else {
                                SecureField(row.field.title, text: $row.field.value,
                                            prompt: unchangedPrompt(row.saved != nil) ?? Text(verbatim: ""))
                            }
                        }
                        if row.saved != nil {
                            Button(row.shows ? L10n.string("Hide") : L10n.string("Show a saved password")) { toggle(row.id) }
                        }
                        rowButton("minus", L10n.string("Remove")) {
                            draft.secretFields.removeAll { $0.id == row.id }
                        }
                    }
                }
            }
            if draft.previousCount > 0 {
                GridRow {
                    label(L10n.string("Previous passwords"))
                    previousPasswordsView
                }
            }
            GridRow {
                label(L10n.string("Two-factor setup key"))
                TextField(L10n.string("Two-factor setup key"), text: $draft.setupKey,
                          prompt: unchangedPrompt(original?.hasOneTimeCode == true && !draft.removesCode)
                            ?? Text(L10n.string("Setup key or otpauth:// address")).designPrompt)
                    .foregroundColor(draft.oneTimeCode == nil ? .badTint : nil)
            }
            if let savedCode = draft.savedCode, draft.setupKey.isEmpty {
                GridRow {
                    label(L10n.string("Code"))
                    HStack(spacing: 10) {
                        if draft.removesCode {
                            Text(draft.holdsMoreThanCode ? L10n.string("Removed when you save")
                                 : L10n.string("This item has only its code. Delete it instead."))
                                .font(.callout)
                                .foregroundStyle(.secondaryText)
                            Button(L10n.string("Undo")) { draft.removesCode = false }
                        } else {
                            VaultLiveCode(vault: vault, secret: savedCode)
                            Button(L10n.string("Remove")) { draft.removesCode = true }
                        }
                    }
                }
            }
            GridRow {
                label(L10n.string("Agent use"))
                Picker(L10n.string("Agent use"), selection: $draft.policy) {
                    ForEach(VaultItem.Policy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if let original, original.hasPasskey {
                GridRow {
                    Text(verbatim: "")
                    Text(L10n.format("Passkey · made %@", original.createdAt.formatted(date: .abbreviated, time: .omitted)))
                        .font(.callout)
                        .foregroundStyle(.secondaryText)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
    }

    @ViewBuilder
    private var previousPasswordsView: some View {
        if let previousPasswords {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(previousPasswords.enumerated()), id: \.offset) { _, previous in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: previous.password)
                            .font(.callout.monospaced()).fontDesign(nil)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(L10n.format("Replaced %@", previous.replacedAt.formatted(date: .abbreviated, time: .shortened)))
                            .font(.caption)
                            .foregroundStyle(.secondaryText)
                    }
                }
                Button(L10n.string("Hide")) { self.previousPasswords = nil }
            }
        } else {
            HStack(spacing: 6) {
                Text(L10n.format("%lld kept", Int64(draft.previousCount)))
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
                Button(L10n.string("Show a saved password"), action: showPreviousPasswords)
            }
        }
    }

    private func rowButton(_ systemName: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).frame(width: 16)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondaryText)
            .gridColumnAlignment(.trailing)
    }

    private func unchangedPrompt(_ hasValue: Bool?) -> Text? {
        hasValue == true ? Text(L10n.string("Unchanged")).designPrompt : nil
    }

    private var recentUses: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Recent use"))
                .font(.callout.weight(.semibold))
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(uses.enumerated()), id: \.offset) { index, use in
                        if index > 0 { Divider() }
                        useRow(use)
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func useRow(_ use: VaultUse) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(use.at.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                .monospacedDigit()
                .foregroundStyle(.secondaryText)
                .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text([use.taskTitle ?? "—", VaultSite.host(of: use.origin)].joined(separator: " · "))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(use.outcome == .filled ? L10n.string("Filled") : L10n.string("Refused"))
                .fontWeight(.medium)
                .foregroundStyle(use.outcome == .filled ? AnyShapeStyle.secondaryText : AnyShapeStyle(.warningTint))
        }
        .font(.caption)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if original != nil {
                Button(L10n.string("Delete…"), role: .destructive) { confirmsDeleting = true }
            }
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.badTint)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel"), action: onDone)
            Button(L10n.string("Save"), action: { submit(save) })
                .modalConfirm()
                .disabled(secretLoad != .ready || !draft.canSave(suffixes: vault.suffixes))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func togglePassword() {
        if showsPassword {
            showsPassword = false
            return
        }
        guard let id = original?.id else { return }
        Task { @MainActor in
            guard await vault.confirmPerson(L10n.string("show the saved password")) else { return }
            if let saved = await vault.secret(of: id)?.password, draft.password.isEmpty { draft.password = saved }
            showsPassword = true
        }
    }

    private func toggle(_ row: UUID) {
        guard let index = draft.secretFields.firstIndex(where: { $0.id == row }) else { return }
        if draft.secretFields[index].shows {
            draft.secretFields[index].shows = false
            return
        }
        guard let id = original?.id, let saved = draft.secretFields[index].saved else { return }
        Task { @MainActor in
            guard await vault.confirmPerson(L10n.string("show a saved secret field")),
                  let fields = await vault.secret(of: id)?.fields,
                  let index = draft.secretFields.firstIndex(where: { $0.id == row }) else { return }
            if draft.secretFields[index].field.value.isEmpty, fields.indices.contains(saved) {
                draft.secretFields[index].field.value = fields[saved].value
            }
            draft.secretFields[index].shows = true
        }
    }

    private func showPreviousPasswords() {
        guard let id = original?.id else { return }
        Task { @MainActor in
            guard await vault.confirmPerson(L10n.string("show the previous passwords")) else { return }
            previousPasswords = await vault.secret(of: id)?.previousPasswords ?? []
        }
    }

    private func submit(_ operation: @escaping () async -> Void) {
        guard !submitting else { return }
        submitting = true
        Task {
            await operation()
            submitting = false
        }
    }

    private func save() async {
        guard secretLoad == .ready, draft.canSave(suffixes: vault.suffixes) else { return }
        do {
            try await draft.save(in: vault)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func delete() async {
        guard let original else { return }
        do {
            try await vault.delete(original.id)
        } catch {
            failure = error.localizedDescription
            return
        }
        guard original.hasPasskey, !original.sites.isEmpty else { return onDone() }
        Task { @MainActor in deletedPasskeySites = original.sites }
    }
}
