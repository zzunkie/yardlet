import Foundation
import YardletAgentTools

/// Yardlet's own passkeys (docs/BROWSER_VAULT_DESIGN.md §5.2) over CDP's virtual authenticator, which
/// CEF 154 carries (QA 2026-10-24): one authenticator per tab for a short while, holding one saved
/// credential to answer the page's next passkey request, or none to receive a new one.
@MainActor
enum VaultPasskeyAuthenticator {
    /// A platform authenticator that verifies its user and is present without a touch.
    nonisolated static let options: JSONValue = .object([
        "protocol": .string("ctap2"), "ctap2Version": .string("ctap2_1"), "transport": .string("internal"),
        "hasResidentKey": .bool(true), "hasUserVerification": .bool(true), "isUserVerified": .bool(true),
        "automaticPresenceSimulation": .bool(true)
    ])

    /// Whether a page on `host` may use a credential for `relyingPartyID` (WebAuthn: the RP ID is the
    /// host or a registrable suffix of it).
    nonisolated static func host(_ host: String, mayUse relyingPartyID: String) -> Bool {
        !relyingPartyID.isEmpty && (host == relyingPartyID || host.hasSuffix("." + relyingPartyID))
    }

    /// Whether a page at `origin` is a secure context WebAuthn runs in: `https`, or `http` on the Mac itself
    /// (`localhost`, `127.0.0.1`, `[::1]`).
    nonisolated static func isSecure(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))
    }

    static func attach(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws -> String {
        _ = try await cdp.send("WebAuthn.enable", ["enableUI": .bool(false)], timeout: timeout)
        let added = try await cdp.send("WebAuthn.addVirtualAuthenticator", ["options": options], timeout: timeout)
        guard let id = added["authenticatorId"]?.stringValue else {
            throw BrowserAgentToolError("The browser did not make an authenticator for the passkey.")
        }
        return id
    }

    static func detach(_ cdp: any BrowserAgentCDP, _ authenticatorID: String, timeout: Duration) async {
        _ = try? await cdp.send("WebAuthn.removeVirtualAuthenticator", ["authenticatorId": .string(authenticatorID)],
                                timeout: timeout)
        _ = try? await cdp.send("WebAuthn.disable", [:], timeout: timeout)
    }

    static func credential(_ passkey: VaultPasskey) -> JSONValue {
        .object([
            "credentialId": .string(passkey.credentialID), "isResidentCredential": .bool(true),
            "rpId": .string(passkey.relyingPartyID), "privateKey": .string(passkey.privateKey),
            "userHandle": .string(passkey.userHandle), "signCount": .integer(Int64(passkey.signCount))
        ])
    }

    /// Waits for an event of `method` after `mark` in the tab's event log; nil after `limit`.
    static func event(_ method: String, on cdp: any BrowserAgentCDP, after mark: Int, limit: Duration,
                      stop: @MainActor () -> Bool = { false }) async -> JSONValue? {
        let deadline = ContinuousClock.now + limit
        var checked = mark
        while ContinuousClock.now < deadline, !stop() {
            let slice = cdp.events(since: checked)
            if !slice.isEmpty {
                if let found = slice.first(where: { $0.method == method }) { return found.params }
                checked = cdp.eventLogMark
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// The person's sign-in with a passkey from the vault in one browser panel (docs/BROWSER_VAULT_DESIGN.md §8.3): the
/// passkey goes into a virtual authenticator on the tab for the page's next request, and comes out once the page used
/// it, after `window`, when the page leaves the origin it was armed for, or when `disarm` is called. One sign-in at a
/// time: a new one first waits until the previous authenticator is gone, so taking one off never meets the next.
@MainActor
final class VaultPersonPasskeySignIn {
    /// The origin the armed passkey is for, while one is armed or being armed.
    private(set) var origin: String?
    private var task: Task<Void, Never>?
    private var generation = 0

    enum Outcome: Equatable {
        /// The page left the origin, the tab or vault went, or another sign-in replaced this one before it was armed.
        case stopped
        case failed(String)
        /// The page used it; its new signature count.
        case used(signCount: Int?)
        case unused
    }

    /// Arms `passkey` on `cdp` for the page at `origin`, which the person confirmed it for. `currentOrigin` reads the
    /// page's origin again just before the authenticator goes in (the page may have moved during Touch ID), and
    /// `isLive` says the tab and vault are still there. `onArmed` says it is ready; `done` how it ended.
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
            // Taken off in a task of its own, which a cancelled sign-in does not stop, and waited for, so the next
            // sign-in attaches only after it.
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
            let asserted = await VaultPasskeyAuthenticator.event("WebAuthn.credentialAsserted", on: cdp, after: mark,
                                                                 limit: window) { !live() }
            await detach()
            if let asserted {
                await finish(.used(signCount: asserted["credential"]?["signCount"]?.integerValue.map(Int.init)))
            } else {
                await finish(live() ? .unused : .stopped)
            }
        }
    }

    /// Takes the armed passkey off (its authenticator goes once the waiting task sees it).
    func disarm() {
        task?.cancel()
        generation += 1
        origin = nil
    }

    /// The page moved: a passkey armed for another origin comes off.
    func pageMoved(to address: String) {
        guard let origin, VaultSite.origin(of: address) != origin else { return }
        disarm()
    }

    /// Waits until the current sign-in is over (tests).
    func settled() async { await task?.value }
}

/// A passkey the vault put into a tab's authenticator, until the page uses it or its time runs out.
struct BrowserAgentArmedPasskey {
    var authenticatorID: String
    var itemID: UUID
    var generation: Int
}

extension BrowserAgentTools {
    /// How long an armed passkey waits for the page's request.
    static let passkeyWindow: Duration = .seconds(60)

    /// `browser_fill_credential` with `kind: passkey`.
    func armPasskey(itemName: String?, on page: BrowserAgentPage, sessionID: UUID) async throws -> AgentToolResult {
        guard let vault else { throw BrowserAgentToolError("Yardlet's password manager is not available in this build.") }
        let tree = try await send(page, "Page.getFrameTree")
        let frame = tree["frameTree"]?["frame"]
        let origin = VaultPageScripts.securityOrigin(of: frame) ?? frame?["url"]?.stringValue.flatMap(VaultSite.origin(of:)) ?? ""
        if !vault.items(for: origin).isEmpty {
            try await takeOwnProfile(sessionID, on: page, how: "password manager passkey", undone: "no passkey was prepared",
                                     again: "call browser_fill_credential again")
        }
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
        // The authenticator answers one request, then goes; unused, it goes after the window.
        Task { @MainActor [weak self, weak page] in
            guard let page else { return }
            let asserted = await VaultPasskeyAuthenticator.event("WebAuthn.credentialAsserted", on: page.cdp, after: mark,
                                                                 limit: Self.passkeyWindow) {
                page.armedPasskey?.generation != generation
            }
            guard page.armedPasskey?.generation == generation else { return }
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

    /// The vault was turned off or emptied: every armed passkey goes.
    func disarmAllPasskeys() async {
        for page in pagesWithPasskeys.values.compactMap({ $0() }) {
            await disarmPasskey(on: page)
        }
        pagesWithPasskeys = [:]
    }

    /// Takes the vault's authenticator off the tab, if one is there.
    func disarmPasskey(on page: BrowserAgentPage) async {
        guard let armed = page.armedPasskey else { return }
        page.armedPasskey = nil
        await VaultPasskeyAuthenticator.detach(page.cdp, armed.authenticatorID, timeout: commandTimeout)
    }
}
