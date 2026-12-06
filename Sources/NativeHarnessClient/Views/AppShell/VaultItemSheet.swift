import AppKit
import SwiftUI

struct VaultItemSheet: View {
    let vault: VaultCenter
    private let original: VaultItem?
    private let onDone: () -> Void
    private let uses: [VaultUse]
    @State private var name: String
    @State private var sitesText: String
    @State private var username: String
    @State private var formFields: [VaultFormField]
    @State private var password = ""
    @State private var secretFields: [SecretFieldRow] = []
    @State private var originalFieldNames: [VaultFormField] = []
    @State private var setupKey = ""
    @State private var policy: VaultItem.Policy
    @State private var showsPassword = false
    @State private var confirmsDeleting = false
    @State private var deletedPasskeySites: [String] = []
    @State private var failure: String?
    @State private var submitting = false
    private enum SecretLoad { case loading, ready, failed }
    @State private var secretLoad: SecretLoad
    @State private var savedCode: OneTimeCodeSecret?
    @State private var removesCode = false
    @State private var previousCount = 0
    @State private var previousPasswords: [VaultPreviousPassword]?
    @FocusState private var isNameFocused: Bool

    init(vault: VaultCenter, item: VaultItem?, draftSites: [String] = [], draftUsername: String = "",
         onDone: @escaping () -> Void) {
        self.vault = vault
        original = item
        _secretLoad = State(initialValue: item == nil ? .ready : .loading)
        self.onDone = onDone
        uses = item.map { vault.uses(of: $0.id, limit: 20) } ?? []
        _name = State(initialValue: item?.name ?? draftSites.first ?? "")
        _sitesText = State(initialValue: (item?.sites ?? draftSites).joined(separator: ", "))
        _username = State(initialValue: item?.username ?? draftUsername)
        _formFields = State(initialValue: item?.fields ?? [])
        _policy = State(initialValue: item?.policy ?? .always)
    }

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
                failure = L10n.string("Yardlet could not read this sign-in from the keychain.")
                return
            }
            secretLoad = .ready
            savedCode = secret.oneTimeCode
            previousCount = secret.previousPasswords?.count ?? 0
            secretFields = (secret.fields ?? []).enumerated().map { SecretFieldRow(saved: $0.offset, field: $0.element) }
            originalFieldNames = secretFields.map(\.field)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didSendActionNotification)) { note in
            let action = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action
            guard action == #selector(NSText.copy(_:)) || action == #selector(NSText.cut(_:)) else { return }
            VaultClipboard.conceal(ifPartOf: [password, setupKey] + secretFields.map(\.field.value)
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
                TextField(L10n.string("Name"), text: $name)
                    .focused($isNameFocused)
                    .modalInitialFocus(secretLoad == .ready ? $isNameFocused : nil)
            }
            GridRow {
                label(L10n.string("Sites"))
                TextField(L10n.string("Sites"), text: $sitesText, prompt: Text(verbatim: "example.com"))
                    .foregroundColor(sites == nil ? .red : nil)
                    .overlay {
                        if sites == nil {
                            RoundedRectangle(cornerRadius: 5).stroke(Color.red.opacity(0.7))
                        }
                    }
            }
            GridRow {
                label(L10n.string("Username"))
                TextField(L10n.string("Username"), text: $username)
            }
            ForEach(formFields.indices, id: \.self) { index in
                GridRow {
                    label(formFields[index].title)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 150, alignment: .trailing)
                    TextField(formFields[index].title, text: $formFields[index].value)
                }
            }
            GridRow {
                label(L10n.string("Password"))
                HStack(spacing: 6) {
                    Group {
                        if showsPassword {
                            TextField(L10n.string("Password"), text: $password, prompt: unchangedPrompt(original?.hasPassword))
                        } else {
                            SecureField(L10n.string("Password"), text: $password, prompt: unchangedPrompt(original?.hasPassword))
                        }
                    }
                    if original?.hasPassword == true {
                        Button(showsPassword ? L10n.string("Hide") : L10n.string("Show a saved password"),
                               action: togglePassword)
                    }
                    rowButton("plus", L10n.string("Add Secret Field")) {
                        secretFields.append(SecretFieldRow(saved: nil, field: VaultFormField(id: "", name: "", label: "", value: "")))
                    }
                }
            }
            ForEach($secretFields) { $row in
                GridRow {
                    if row.saved == nil {
                        TextField(L10n.string("Field name"), text: $row.field.label, prompt: Text(L10n.string("Field name")))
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
                                TextField(row.field.title, text: $row.field.value)
                            } else {
                                SecureField(row.field.title, text: $row.field.value,
                                            prompt: unchangedPrompt(row.saved != nil) ?? Text(verbatim: ""))
                            }
                        }
                        if row.saved != nil {
                            Button(row.shows ? L10n.string("Hide") : L10n.string("Show a saved password")) { toggle(row.id) }
                        }
                        rowButton("minus", L10n.string("Remove")) {
                            secretFields.removeAll { $0.id == row.id }
                        }
                    }
                }
            }
            if previousCount > 0 {
                GridRow {
                    label(L10n.string("Previous passwords"))
                    previousPasswordsView
                }
            }
            GridRow {
                label(L10n.string("Two-factor setup key"))
                TextField(L10n.string("Two-factor setup key"), text: $setupKey,
                          prompt: unchangedPrompt(original?.hasOneTimeCode == true && !removesCode)
                            ?? Text(L10n.string("Setup key or otpauth:// address")))
                    .foregroundColor(oneTimeCode == nil ? .red : nil)
            }
            if let savedCode, setupKey.isEmpty {
                GridRow {
                    label(L10n.string("Code"))
                    HStack(spacing: 10) {
                        if removesCode {
                            Text(holdsMoreThanCode ? L10n.string("Removed when you save")
                                 : L10n.string("This item has only its code. Delete it instead."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button(L10n.string("Undo")) { removesCode = false }
                        } else {
                            VaultLiveCode(vault: vault, secret: savedCode)
                            Button(L10n.string("Remove")) { removesCode = true }
                        }
                    }
                }
            }
            GridRow {
                label(L10n.string("Agent use"))
                Picker(L10n.string("Agent use"), selection: $policy) {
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
                        .foregroundStyle(.secondary)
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
                            .foregroundStyle(.secondary)
                    }
                }
                Button(L10n.string("Hide")) { self.previousPasswords = nil }
            }
        } else {
            HStack(spacing: 6) {
                Text(L10n.format("%lld kept", Int64(previousCount)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private func unchangedPrompt(_ hasValue: Bool?) -> Text? {
        hasValue == true ? Text(L10n.string("Unchanged")) : nil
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
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text([use.taskTitle ?? "—", VaultSite.host(of: use.origin)].joined(separator: " · "))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(use.outcome == .filled ? L10n.string("Filled") : L10n.string("Refused"))
                .fontWeight(.medium)
                .foregroundStyle(use.outcome == .filled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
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
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel"), action: onDone)
            Button(L10n.string("Save"), action: { submit(save) })
                .modalConfirm()
                .disabled(secretLoad != .ready || !canSave)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var sites: [String]? {
        let suffixes = vault.suffixes
        var sites: [String] = []
        for part in sitesText.split(separator: ",") {
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let site = VaultSite.normalize(text, suffixes: suffixes) else { return nil }
            if !sites.contains(site) { sites.append(site) }
        }
        return sites
    }

    private var oneTimeCode: OneTimeCodeSecret?? {
        let text = setupKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .some(nil) }
        return OneTimeCodeSecret(setupText: text).map { .some($0) }
    }

    private var holdsMoreThanCode: Bool {
        !password.isEmpty || original?.hasPassword == true || original?.hasPasskey == true
    }

    private var canSave: Bool {
        guard !trimmedName.isEmpty, let sites, let code = oneTimeCode else { return false }
        guard !secretFields.contains(where: { $0.saved == nil && !$0.field.value.isEmpty
            && $0.field.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return false }
        let keepsCode = code != nil || (original?.hasOneTimeCode == true && !removesCode)
        guard keepsCode || !removesCode || holdsMoreThanCode else { return false }
        return !sites.isEmpty || keepsCode
    }

    private func togglePassword() {
        if showsPassword {
            showsPassword = false
            return
        }
        guard let id = original?.id else { return }
        Task { @MainActor in
            guard await vault.confirmPerson(L10n.string("show the saved password")) else { return }
            if let saved = await vault.secret(of: id)?.password, password.isEmpty { password = saved }
            showsPassword = true
        }
    }

    private func toggle(_ row: UUID) {
        guard let index = secretFields.firstIndex(where: { $0.id == row }) else { return }
        if secretFields[index].shows {
            secretFields[index].shows = false
            return
        }
        guard let id = original?.id, let saved = secretFields[index].saved else { return }
        Task { @MainActor in
            guard await vault.confirmPerson(L10n.string("show a saved secret field")),
                  let fields = await vault.secret(of: id)?.fields,
                  let index = secretFields.firstIndex(where: { $0.id == row }) else { return }
            if secretFields[index].field.value.isEmpty, fields.indices.contains(saved) {
                secretFields[index].field.value = fields[saved].value
            }
            secretFields[index].shows = true
        }
    }

    private func keptSecretFields(from saved: [VaultFormField]) -> [VaultFormField]? {
        let kept = secretFields.compactMap { row -> VaultFormField? in
            let value = row.field.value
            if let index = row.saved, saved.indices.contains(index) {
                guard !value.isEmpty else { return saved[index] }
                var field = saved[index]
                field.value = value
                return field
            }
            let name = row.field.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { return nil }
            return VaultFormField(id: name, name: name, label: name, value: value)
        }
        return kept.isEmpty ? nil : kept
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
        guard secretLoad == .ready, canSave, let sites, let code = oneTimeCode else { return }
        await vault.beginChange()
        defer { vault.endChange() }
        var item = original ?? VaultItem(name: trimmedName, sites: sites, username: "", policy: .always)
        var secret = VaultSecret()
        if var original {
            guard let current = vault.items.first(where: { $0.id == original.id }),
                  let saved = await vault.secret(of: original.id) else {
                failure = L10n.string("Yardlet could not read this sign-in from the keychain.")
                return
            }
            original.lastUsedAt = current.lastUsedAt
            let fieldNames = (saved.fields ?? []).map { field in
                var name = field
                name.value = ""
                return name
            }
            guard current == original, fieldNames == originalFieldNames else {
                failure = L10n.string("Nothing was changed.")
                return
            }
            item = current
            secret = saved
        }
        if !password.isEmpty { secret.password = password }
        secret.fields = keptSecretFields(from: secret.fields ?? [])
        if let code {
            secret.oneTimeCode = code
        } else if removesCode {
            secret.oneTimeCode = nil
        }
        item.name = trimmedName
        item.sites = sites
        item.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = formFields.map { field in
            var field = field
            field.value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return field
        }.filter { !$0.value.isEmpty }
        item.fields = kept.isEmpty ? nil : kept
        item.policy = policy
        do {
            try await vault.saveItem(item, secret: secret)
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

private struct SecretFieldRow: Identifiable {
    let id = UUID()
    var saved: Int?
    var field: VaultFormField
    var shows = false

    init(saved: Int?, field: VaultFormField) {
        self.saved = saved
        self.field = field
        self.field.value = ""
    }
}

extension VaultItem.Policy {
    var title: String {
        switch self {
        case .always: L10n.string("Always")
        case .whileUnlocked: L10n.string("While unlocked")
        case .everyTime: L10n.string("Every time")
        }
    }
}

extension VaultItem {
    var kindsTitle: String {
        [hasPassword ? L10n.string("Password") : nil,
         hasOneTimeCode ? L10n.string("Code") : nil,
         hasPasskey ? L10n.string("Passkey") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
