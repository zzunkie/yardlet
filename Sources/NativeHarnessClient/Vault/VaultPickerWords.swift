import Foundation

enum VaultPickerWords {
    static func siteTitle(_ host: String, _ kind: VaultPickerKind?) -> String {
        switch kind {
        case .signIn: L10n.format("Passwords for %@", host)
        case .code: L10n.format("Two-factor codes for %@", host)
        case nil: L10n.format("Saved for %@", host)
        }
    }

    static func nothingHere(_ kind: VaultPickerKind?) -> String {
        switch kind {
        case .signIn: L10n.string("No password is saved for this site. Search for one saved elsewhere.")
        case .code: L10n.string("No two-factor code is saved for this site. Search for one saved elsewhere.")
        case nil: L10n.string("Nothing is saved for this site. Search for a sign-in or code saved elsewhere.")
        }
    }

    static func others(_ kind: VaultPickerKind?) -> String {
        kind == .code ? L10n.string("Other two-factor codes") : L10n.string("Other passwords")
    }

    static func nothingFound(_ kind: VaultPickerKind?) -> String {
        kind == .code ? L10n.string("No matching two-factor codes") : L10n.string("No matching passwords")
    }

    static func detail(of item: VaultItem, isHere: Bool) -> String {
        let place = item.sites.first.map { site in
            item.sites.count == 1 ? site : L10n.format("%@ and %lld more", site, Int64(item.sites.count - 1))
        } ?? L10n.string("No site")
        return [item.accountDetail, isHere ? "" : place].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension VaultItem {
    var accountDetail: String {
        let named = username.isEmpty ? L10n.string("No username")
            : name.caseInsensitiveCompare(username) == .orderedSame ? "" : name
        return ((fields ?? []).map(\.value) + [named]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var menuTitle: String { [accountTitle, accountDetail].filter { !$0.isEmpty }.joined(separator: " · ") }

    var passkeyTitle: String { menuTitle + " · " + L10n.string("Passkey") }

    func kindTitle(for kind: VaultPickerKind?) -> String {
        switch kind {
        case .code: L10n.string("Verification code")
        case .signIn: hasPassword ? L10n.string("Password") : L10n.string("Passkey")
        case nil:
            [hasPassword ? L10n.string("Password") : nil, hasPasskey ? L10n.string("Passkey") : nil,
             hasOneTimeCode ? L10n.string("Verification code") : nil].compactMap { $0 }.joined(separator: " · ")
        }
    }
}
