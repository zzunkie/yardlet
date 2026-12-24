import Foundation

struct BrowserVaultSaveOffer: Equatable {
    var origin: String
    var site: String
    var username: String
    var password: String
    var updates: VaultItem?
    var presaved: UUID?
    var fields: [VaultFormField] = []
    var secretFields: [VaultFormField] = []
    var addsAccount = false
    var choices: [VaultItem] = []

    var account: String {
        guard var item = updates else { return "" }
        if item.username.isEmpty { item.username = username }
        item.fields = item.merging(fields)
        return item.identity.isEmpty ? "“\(item.name)”" : item.identity
    }
}

struct BrowserVaultSignInStep: Equatable {
    static let keep: Duration = .seconds(300)
    var tab: BrowserTabID
    var site: String
    var username: String
    var item: UUID?
    var at = ContinuousClock.now

    func holds(_ tab: BrowserTabID, origin: String) -> Bool {
        self.tab == tab && VaultSite.matches(site, origin: origin) && ContinuousClock.now - at < Self.keep
    }
}

struct BrowserVaultMadePassword: Equatable {
    var tab: BrowserTabID
    var item: UUID
    var origin: String
    var submitted = false
}

struct BrowserVaultPasswordOffer: Equatable {
    var origin: String
    var page: String
}

struct BrowserVaultDraft: Identifiable, Equatable {
    let id = UUID()
    var sites: [String]
    var username: String
}

struct BrowserVaultSignInOffer: Equatable {
    enum Step: String { case username, password }
    var origin: String
    var page: String
    var step: Step
    var items: [VaultItem]

    static func account(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), (1...254).contains(value.count),
              !value.contains(where: \.isWhitespace) else { return nil }
        return value
    }

    static func items(_ items: [VaultItem], of account: String?) -> [VaultItem] {
        let same = held(by: account, in: items)
        return same.isEmpty ? items : same
    }

    static func held(by account: String?, in items: [VaultItem]) -> [VaultItem] {
        guard let key = Self.account(account)?.lowercased() else { return [] }
        return items.filter { $0.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
    }

    static func offered(_ items: [VaultItem], account: String?, earlierItem: UUID?, earlierUsername: String?) -> [VaultItem] {
        let named = held(by: account, in: items)
        if !named.isEmpty { return named }
        if let filled = items.first(where: { $0.id == earlierItem }) { return [filled] }
        return Self.items(items, of: earlierUsername)
    }

    @MainActor
    static func lead(on origin: String, in vault: VaultCenter, account: String?, earlierItem: UUID?,
                     earlierUsername: String?) -> UUID? {
        let items = vault.pickerItems(for: origin, matching: "", kind: .signIn, first: earlierItem).here.filter(\.hasPassword)
        let named = held(by: account, in: items)
        if let first = named.first { return named.first { $0.id == earlierItem }?.id ?? first.id }
        return earlierItem ?? held(by: earlierUsername, in: items).first?.id
    }
}

struct BrowserVaultPageAccount: Equatable {
    var tab: BrowserTabID
    var page: String
    var username: String
}

struct BrowserVaultCodeOffer: Equatable {
    var origin: String
    var page: String
    var items: [VaultItem]
    var newSite: String? = nil
}

struct BrowserVaultLinkOffer: Equatable {
    var item: VaultItem
    var site: String
}

struct BrowserVaultSetupOffer: Equatable {
    var origin: String
    var site: String?
    var page: String
    var setups: [OneTimeCodeSetup]
    var unsupported: Int
    var target: VaultItem?
    var choices: [VaultItem]
    var ask: UUID?

    var isImport: Bool { site == nil || setups.count > 1 }
}

enum BrowserVaultTarget {
    case item(VaultItem)
    case newItem
}

extension BrowserVaultSaveOffer {
    var isUpdate: Bool { updates != nil && !addsAccount }
    var offersChoice: Bool { isUpdate && choices.count > 1 }
    var actionTitle: String { isUpdate ? L10n.string("Update") : L10n.string("Save") }

    var question: String {
        let host = VaultSite.host(of: origin)
        guard updates != nil else {
            return username.isEmpty ? L10n.format("Save the password for %@?", host)
                : L10n.format("Save the password for %@ on %@?", username, host)
        }
        return addsAccount ? L10n.format("Add %@ to the saved password for %@?", account, host)
            : L10n.format("Update the saved password of %@ for %@?", account, host)
    }

    static func title(of choice: VaultItem) -> String {
        choice.identity.isEmpty ? choice.name : "\(choice.name) · \(choice.identity)"
    }
}

extension BrowserVaultCodeOffer {
    var question: String {
        if let newSite {
            return items.count == 1
                ? L10n.format("Fill the two-factor code from “%@” and link it to %@?", items[0].name, newSite)
                : L10n.format("Fill a two-factor code and link it to %@?", newSite)
        }
        return items.count == 1
            ? L10n.format("Fill the two-factor code from “%@”?", items[0].name)
            : L10n.format("Fill a two-factor code for %@?", VaultSite.host(of: origin))
    }
}

extension BrowserVaultLinkOffer {
    var question: String {
        item.sites.isEmpty ? L10n.format("Save %@ as the site of “%@”?", site, item.name)
            : L10n.format("Also save %@ in “%@”?", site, item.name)
    }
}

extension BrowserVaultSignInOffer {
    var question: String {
        let host = VaultSite.host(of: origin)
        guard items.count == 1 else {
            return step == .password ? L10n.format("Fill a password for %@?", host)
                : L10n.format("Sign in on %@ with a saved account?", host)
        }
        let name = items[0].accountTitle
        return step == .password ? L10n.format("Fill the password for “%@” on %@?", name, host)
            : L10n.format("Sign in as %@ on %@?", name, host)
    }
}

extension BrowserVaultPasswordOffer {
    var question: String {
        L10n.format("Use a strong password for %@? The password manager saves it.", VaultSite.host(of: origin))
    }
}

extension BrowserVaultSetupOffer {
    static func title(of choice: VaultItem) -> String {
        choice.username.isEmpty ? choice.name : "\(choice.name) · \(choice.username)"
    }

    var question: String {
        if isImport {
            return setups.count == 1
                ? L10n.format("Save the two-factor code for “%@”?", setups[0].itemName)
                : L10n.format("Import %lld two-factor codes?", Int64(setups.count))
        }
        let host = VaultSite.host(of: origin)
        let account = setups.first?.account ?? ""
        guard let target = target else {
            if !account.isEmpty {
                return ask == nil ? L10n.format("Save the two-factor code for %@ on %@?", account, host)
                    : L10n.format("Save the two-factor code the agent set up for %@ on %@?", account, host)
            }
            return ask == nil ? L10n.format("Save the two-factor code for %@?", host)
                : L10n.format("Save the two-factor code the agent set up for %@?", host)
        }
        let targetLabel = Self.title(of: target)
        if target.hasOneTimeCode {
            return ask == nil ? L10n.format("Replace the two-factor code in “%@” with this one?", targetLabel)
                : L10n.format("Replace the two-factor code in “%@” with the one the agent set up?", targetLabel)
        }
        return ask == nil ? L10n.format("Save the two-factor code for %@ in “%@”?", host, targetLabel)
            : L10n.format("Save the two-factor code the agent set up for %@ in “%@”?", host, targetLabel)
    }
}
