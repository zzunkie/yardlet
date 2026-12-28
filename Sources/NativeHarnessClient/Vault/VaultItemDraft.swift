import Foundation

struct VaultItemDraft {
    struct SecretField: Identifiable {
        let id = UUID()
        var saved: Int?
        var field: VaultFormField
        var shows = false

        init(saved: Int?, field: VaultFormField = VaultFormField(id: "", name: "", label: "", value: "")) {
            self.saved = saved
            self.field = field
            self.field.value = ""
        }

        var isNameMissing: Bool {
            saved == nil && !field.value.isEmpty && field.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    let original: VaultItem?
    var name: String
    var sitesText: String
    var username: String
    var formFields: [VaultFormField]
    var password = ""
    var secretFields: [SecretField] = []
    var setupKey = ""
    var policy: VaultItem.Policy
    var removesCode = false
    private(set) var savedCode: OneTimeCodeSecret?
    private(set) var previousCount = 0
    private var originalFieldNames: [VaultFormField] = []

    init(_ item: VaultItem?, sites: [String] = [], username: String = "") {
        original = item
        name = item?.name ?? sites.first ?? ""
        sitesText = (item?.sites ?? sites).joined(separator: ", ")
        self.username = item?.username ?? username
        formFields = item?.fields ?? []
        policy = item?.policy ?? .always
    }

    func isWritten(over start: VaultItemDraft) -> Bool {
        name != start.name || sitesText != start.sitesText || username != start.username || formFields != start.formFields
            || password != start.password || setupKey != start.setupKey || policy != start.policy
            || removesCode != start.removesCode || secretFields.map(\.saved) != start.secretFields.map(\.saved)
            || secretFields.map(\.field) != start.secretFields.map(\.field)
    }

    mutating func read(_ secret: VaultSecret) {
        savedCode = secret.oneTimeCode
        previousCount = secret.previousPasswords?.count ?? 0
        secretFields = (secret.fields ?? []).enumerated().map { SecretField(saved: $0.offset, field: $0.element) }
        originalFieldNames = secretFields.map(\.field)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func sites(suffixes: PublicSuffixList) -> [String]? {
        var sites: [String] = []
        for part in sitesText.split(whereSeparator: { ",，、\n".contains($0) }) {
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let site = VaultSite.normalize(text, suffixes: suffixes) else { return nil }
            if !sites.contains(site) { sites.append(site) }
        }
        return sites
    }

    var oneTimeCode: OneTimeCodeSecret?? {
        let text = setupKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .some(nil) }
        return OneTimeCodeSecret(setupText: text).map { .some($0) }
    }

    var holdsMoreThanCode: Bool {
        !password.isEmpty || original?.hasPassword == true || original?.hasPasskey == true
    }

    func canSave(suffixes: PublicSuffixList) -> Bool {
        guard !trimmedName.isEmpty, let sites = sites(suffixes: suffixes), let code = oneTimeCode else { return false }
        guard !secretFields.contains(where: \.isNameMissing) else { return false }
        let keepsCode = code != nil || (original?.hasOneTimeCode == true && !removesCode)
        guard keepsCode || !removesCode || holdsMoreThanCode else { return false }
        return !sites.isEmpty || keepsCode
    }

    @MainActor
    func save(in vault: VaultCenter) async throws {
        guard canSave(suffixes: vault.suffixes), let sites = sites(suffixes: vault.suffixes), let code = oneTimeCode else { return }
        await vault.beginChange()
        defer { vault.endChange() }
        var item = original ?? VaultItem(name: trimmedName, sites: sites, username: "", policy: .always)
        var secret = VaultSecret()
        if var original {
            guard let current = vault.items.first(where: { $0.id == original.id }),
                  let saved = await vault.secret(of: original.id) else {
                throw VaultRefusal(message: HostWords.passwordUnreadable)
            }
            original.lastUsedAt = current.lastUsedAt
            guard current == original, Self.names(of: saved.fields ?? []) == originalFieldNames else {
                throw VaultRefusal(message: L10n.string("This item changed elsewhere while it was open. Close it and open it again."))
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
        try await vault.saveItem(item, secret: secret)
    }

    private static func names(of fields: [VaultFormField]) -> [VaultFormField] {
        fields.map { field in
            var name = field
            name.value = ""
            return name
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

    var sitesAndKinds: String {
        [sites.joined(separator: ", "), kindsTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension OneTimeCode {
    static func grouped(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return String(code[..<middle]) + " " + String(code[middle...])
    }

    static func secondsLeft(of secret: OneTimeCodeSecret, at date: Date) -> Int {
        secret.period - Int(date.timeIntervalSince1970) % secret.period
    }
}
