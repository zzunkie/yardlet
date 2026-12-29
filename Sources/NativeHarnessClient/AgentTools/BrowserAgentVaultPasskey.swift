import Foundation
import YardletAgentTools

@MainActor
enum VaultPasskeyAuthenticator {
    nonisolated static let options: JSONValue = .object([
        "protocol": .string("ctap2"), "ctap2Version": .string("ctap2_1"), "transport": .string("internal"),
        "hasResidentKey": .bool(true), "hasUserVerification": .bool(true), "isUserVerified": .bool(true),
        "automaticPresenceSimulation": .bool(true)
    ])

    nonisolated static func host(_ host: String, mayUse relyingPartyID: String) -> Bool {
        !relyingPartyID.isEmpty && (host == relyingPartyID || host.hasSuffix("." + relyingPartyID))
    }

    nonisolated static func isSecure(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))
    }

    private static var attached: [ObjectIdentifier: [String]] = [:]

    static func attach(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws -> String {
        let place = ObjectIdentifier(cdp), asked = UUID().uuidString
        attached[place, default: []].append(asked)
        do {
            _ = try await cdp.send("WebAuthn.enable", ["enableUI": .bool(false)], timeout: timeout)
            let added = try await cdp.send("WebAuthn.addVirtualAuthenticator", ["options": options], timeout: timeout)
            guard let id = added["authenticatorId"]?.stringValue else {
                throw BrowserAgentToolError("The browser did not make an authenticator for the passkey.")
            }
            attached[place, default: []].append(id)
            attached[place]?.removeAll { $0 == asked }
            return id
        } catch {
            attached[place]?.removeAll { $0 == asked }
            await disable(cdp, timeout: timeout)
            throw error
        }
    }

    static func detach(_ cdp: any BrowserAgentCDP, _ authenticatorID: String, timeout: Duration) async {
        _ = try? await cdp.send("WebAuthn.removeVirtualAuthenticator", ["authenticatorId": .string(authenticatorID)],
                                timeout: timeout)
        attached[ObjectIdentifier(cdp)]?.removeAll { $0 == authenticatorID }
        await disable(cdp, timeout: timeout)
    }

    static func forget(_ cdp: any BrowserAgentCDP) {
        attached[ObjectIdentifier(cdp)] = nil
    }

    private static func disable(_ cdp: any BrowserAgentCDP, timeout: Duration) async {
        guard attached[ObjectIdentifier(cdp)]?.isEmpty != false else { return }
        attached[ObjectIdentifier(cdp)] = nil
        _ = try? await cdp.send("WebAuthn.disable", [:], timeout: timeout)
    }

    static func credential(_ passkey: VaultPasskey) -> JSONValue {
        .object([
            "credentialId": .string(passkey.credentialID), "isResidentCredential": .bool(true),
            "rpId": .string(passkey.relyingPartyID), "privateKey": .string(passkey.privateKey),
            "userHandle": .string(passkey.userHandle), "signCount": .integer(Int64(passkey.signCount))
        ])
    }

    static func event(_ method: String, of authenticatorID: String, on cdp: any BrowserAgentCDP, after mark: Int,
                      limit: Duration, stop: @MainActor () -> Bool = { false }) async -> JSONValue? {
        let deadline = ContinuousClock.now + limit
        var checked = mark
        while true {
            let slice = cdp.events(since: checked)
            if !slice.isEmpty {
                let found = slice.first {
                    $0.method == method && [nil, authenticatorID].contains($0.params["authenticatorId"]?.stringValue)
                }
                if let found { return found.params }
                checked = cdp.eventLogMark
            }
            guard ContinuousClock.now < deadline, !stop() else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

@MainActor
final class VaultPersonPasskeySignIn {
    private(set) var origin: String?
    private var task: Task<Void, Never>?
    private var generation = 0

    enum Outcome: Equatable {
        case stopped
        case failed(String)
        case used(signCount: Int?)
        case unused
    }

    func arm(_ passkey: VaultPasskey, origin: String, on cdp: any BrowserAgentCDP, window: Duration,
             timeout: Duration = .seconds(10), currentOrigin: @escaping @MainActor () async -> String?,
             isLive: @escaping @MainActor () -> Bool, onArmed: @escaping @MainActor () -> Void,
             done: @escaping @MainActor (Outcome) async -> Void) {
        let origin = VaultSite.origin(of: origin) ?? origin
        let previous = task
        previous?.cancel()
        generation += 1
        let generation = generation
        self.origin = origin
        task = Task { @MainActor [weak self] in
            await previous?.value
            @MainActor func live() -> Bool { !Task.isCancelled && self?.generation == generation && isLive() }
            @MainActor func finish(_ outcome: Outcome) async {
                if self?.generation == generation { self?.origin = nil }
                await done(outcome)
            }
            guard live(), await currentOrigin().flatMap(VaultSite.origin(of:)) == origin, live() else {
                return await finish(.stopped)
            }
            let authenticator: String
            do {
                authenticator = try await VaultPasskeyAuthenticator.attach(cdp, timeout: timeout)
            } catch {
                return await finish(.failed(L10n.string("The browser did not make an authenticator for the passkey.")))
            }
            @MainActor func detach() async {
                await Task { @MainActor in await VaultPasskeyAuthenticator.detach(cdp, authenticator, timeout: timeout) }.value
            }
            let mark = cdp.eventLogMark
            guard live() else {
                await detach()
                return await finish(.stopped)
            }
            do {
                _ = try await cdp.send("WebAuthn.addCredential", [
                    "authenticatorId": .string(authenticator), "credential": VaultPasskeyAuthenticator.credential(passkey)
                ], timeout: timeout)
            } catch {
                await detach()
                return await finish(.failed(L10n.string("The browser did not take the passkey.")))
            }
            guard live() else {
                await detach()
                return await finish(.stopped)
            }
            onArmed()
            let asserted = await VaultPasskeyAuthenticator.event("WebAuthn.credentialAsserted", of: authenticator, on: cdp,
                                                                 after: mark, limit: window) { !live() }
            await detach()
            if let asserted {
                await finish(.used(signCount: asserted["credential"]?["signCount"]?.integerValue.map(Int.init)))
            } else {
                await finish(live() ? .unused : .stopped)
            }
        }
    }

    func disarm() {
        task?.cancel()
        generation += 1
        origin = nil
    }

    func pageMoved(to address: String) {
        guard let origin, VaultSite.origin(of: address) != origin else { return }
        disarm()
    }

    func settled() async { await task?.value }
}

struct BrowserAgentArmedPasskey {
    var authenticatorID: String
    var itemID: UUID
    var generation: Int
}

extension BrowserAgentTools {
    static let passkeyWindow: Duration = .seconds(60)

    func armPasskey(itemName: String?, on page: BrowserAgentPage, sessionID: UUID) async throws -> AgentToolResult {
        guard let vault else { throw BrowserAgentToolError("Yardlet's password manager is not available in this build.") }
        guard page.dialog == nil else { throw BrowserAgentDialogOpened() }
        let origin = try await VaultPageScripts.mainFrame(page.cdp, timeout: commandTimeout).origin
        try refuseUntrusted([origin], .passkey, itemName: itemName, vault, sessionID: sessionID)
        let request = VaultFillRequest(sessionID: sessionID, itemName: itemName, kind: .passkey, origin: origin)
        let grant: VaultFillGrant
        switch await vault.authorize(request) {
        case .success(let allowed): grant = allowed
        case .failure(let refusal): throw BrowserAgentToolError(refusal.message, refusal.failure)
        }
        let host = VaultSite.host(of: origin)
        guard let passkey = grant.passkey, VaultPasskeyAuthenticator.host(host, mayUse: passkey.relyingPartyID) else {
            vault.record(grant, for: request, filled: [], failure: "The passkey is for another site.")
            throw BrowserAgentToolError("“\(grant.item.name)”'s passkey is not for \(host).")
        }
        vaultScrub.add(passkey.privateKey)
        await disarmPasskey(on: page)
        let authenticator = try await VaultPasskeyAuthenticator.attach(page.cdp, timeout: commandTimeout)
        do {
            _ = try await send(page, "WebAuthn.addCredential", [
                "authenticatorId": .string(authenticator), "credential": VaultPasskeyAuthenticator.credential(passkey)
            ])
        } catch {
            await VaultPasskeyAuthenticator.detach(page.cdp, authenticator, timeout: commandTimeout)
            vault.record(grant, for: request, filled: [], failure: "The browser did not take the passkey.")
            throw error
        }
        passkeyGeneration += 1
        let generation = passkeyGeneration
        page.onArmedPasskeyChange = { [weak self] page in
            if page.armedPasskey == nil {
                self?.pagesWithPasskeys[ObjectIdentifier(page)] = nil
            } else {
                self?.pagesWithPasskeys[ObjectIdentifier(page)] = { [weak page] in page }
            }
        }
        page.armedPasskey = BrowserAgentArmedPasskey(authenticatorID: authenticator, itemID: grant.item.id, generation: generation)
        vault.record(grant, for: request, filled: ["passkey"])
        let mark = page.cdp.eventLogMark
        let itemID = grant.item.id
        Task { @MainActor [weak self, weak page, weak vault] in
            guard let page else { return }
            let asserted = await VaultPasskeyAuthenticator.event("WebAuthn.credentialAsserted", of: authenticator, on: page.cdp,
                                                                 after: mark, limit: Self.passkeyWindow) {
                page.armedPasskey?.generation != generation || vault?.isEnabled != true
                    || vault?.items.contains { $0.id == itemID && $0.hasPasskey } != true
            }
            if let count = asserted?["credential"]?["signCount"]?.integerValue {
                await self?.vault?.updatePasskeyCount(of: grant.item.id, to: Int(count))
            }
            guard page.armedPasskey?.generation == generation else { return }
            await self?.disarmPasskey(on: page)
        }
        return .text("“\(grant.item.name)”'s passkey answers this tab's next passkey request on \(host) within 60 seconds, "
            + "without a dialog; start the page's passkey sign-in now. The key is not shown to you."
            + Self.chosenNote(grant, host: host))
    }

    func disarmAllPasskeys() async {
        for page in pagesWithPasskeys.values.compactMap({ $0() }) {
            await disarmPasskey(on: page)
        }
        pagesWithPasskeys = [:]
    }

    func disarmPasskey(on page: BrowserAgentPage) async {
        guard let armed = page.armedPasskey else { return }
        page.armedPasskey = nil
        await VaultPasskeyAuthenticator.detach(page.cdp, armed.authenticatorID, timeout: commandTimeout)
    }
}
