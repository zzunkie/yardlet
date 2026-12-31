import Foundation

@MainActor
enum VaultPasskeyEnrollment {
    static let window: Duration = .seconds(120)

    enum Outcome: Equatable {
        case saved(itemName: String)
        case timedOut
        case failed(String)
    }

    static func enroll(on cdp: any BrowserAgentCDP, pageAddress: String, vault: VaultCenter,
                       timeout: Duration = .seconds(15), cancelled: @escaping @MainActor () -> Bool = { false },
                       noteKey: @MainActor (String) -> Void = { _ in }) async -> Outcome {
        guard let origin = VaultSite.origin(of: pageAddress), let site = VaultSite.suggestion(for: pageAddress, suffixes: vault.suffixes) else {
            return .failed(L10n.string("Passkeys can be made only on https sites."))
        }
        let authenticator: String
        do {
            authenticator = try await VaultPasskeyAuthenticator.attach(cdp, timeout: timeout)
        } catch {
            return .failed(L10n.string("The browser did not make an authenticator for the passkey."))
        }
        let mark = cdp.eventLogMark
        let added = await VaultPasskeyAuthenticator.event("WebAuthn.credentialAdded", of: authenticator, on: cdp, after: mark,
                                                          limit: window, stop: cancelled)
        var credential = added?["credential"]
        if credential?["privateKey"]?.stringValue == nil, added != nil {
            let listed = try? await cdp.send("WebAuthn.getCredentials", ["authenticatorId": .string(authenticator)], timeout: timeout)
            credential = listed?["credentials"]?.arrayValue?.last
        }
        await VaultPasskeyAuthenticator.detach(cdp, authenticator, timeout: timeout)
        guard let credential else { return .timedOut }
        guard let id = credential["credentialId"]?.stringValue, let key = credential["privateKey"]?.stringValue,
              let rp = credential["rpId"]?.stringValue else {
            return .failed(L10n.string("The browser did not hand over the new passkey."))
        }
        noteKey(key)
        let passkey = VaultPasskey(credentialID: id, relyingPartyID: rp, userHandle: credential["userHandle"]?.stringValue ?? "",
                                   privateKey: key, signCount: Int(credential["signCount"]?.integerValue ?? 0))
        await vault.beginChange()
        defer { vault.endChange() }
        guard !Task.isCancelled else { return .timedOut }
        let userName = credential["userName"]?.stringValue ?? ""
        let owner = await owner(of: passkey, userName: userName, among: vault.items(for: origin), in: vault)
        var item = owner?.item ?? VaultItem(name: VaultSite.host(of: origin), sites: [site], username: userName, policy: .always)
        var secret = owner?.secret ?? VaultSecret()
        secret.passkey = passkey
        item.passkeyMadeAt = Date()
        do {
            guard !Task.isCancelled else { return .timedOut }
            try await vault.saveItem(item, secret: secret)
        } catch {
            return .failed(error.localizedDescription)
        }
        return .saved(itemName: item.name)
    }

    private static func owner(of passkey: VaultPasskey, userName: String, among items: [VaultItem],
                              in vault: VaultCenter) async -> (item: VaultItem, secret: VaultSecret)? {
        let name = userName.trimmingCharacters(in: .whitespaces)
        func isNamed(_ item: VaultItem) -> Bool {
            !name.isEmpty && item.username.compare(name, options: .caseInsensitive) == .orderedSame
        }
        let isNamedAnywhere = items.contains(where: isNamed)
        var free: (item: VaultItem, secret: VaultSecret)?
        for item in items {
            let mayTake = isNamed(item) || items.count == 1 && !isNamedAnywhere && (name.isEmpty || item.username.isEmpty)
            guard mayTake || item.hasPasskey, let secret = try? await vault.trustedSecret(of: item) else { continue }
            guard let earlier = secret.passkey else {
                if mayTake, free == nil { free = (item, secret) }
                continue
            }
            if !passkey.userHandle.isEmpty, earlier.userHandle == passkey.userHandle,
               earlier.relyingPartyID == passkey.relyingPartyID { return (item, secret) }
        }
        return free
    }
}
