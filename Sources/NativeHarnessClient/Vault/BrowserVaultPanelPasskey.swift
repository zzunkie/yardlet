import Foundation

extension BrowserVaultPanel {
    func keepsPasskey(of item: UUID?, on tab: BrowserTab, from address: String) -> Bool { true }

    func tellsPasskey(of tab: BrowserTab) -> Bool { true }

    func signInWithPasskey(_ item: VaultItem) {
        guard let tab else { return }
        passkeySignIn.disarm()
        passkeySignInTask?.cancel()
        let making = passkeyTask
        if isMakingPasskey { closeNotice() }
        making?.cancel()
        passkeySignInTask = Task { @MainActor [weak self] in
            await making?.value
            guard !Task.isCancelled else { return }
            let answered = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            guard let frame = answered else {
                if self.tab === tab, self.tellsPasskey(of: tab) { self.vaultSays(Self.unansweredWords) }
                return
            }
            if VaultSite.isUntrusted(frame.origin) {
                if self.tellsPasskey(of: tab) { self.vaultSays(Self.untrustedWords) }
                return
            }
            let wasClosed = self.vault.isClosed && VaultPasskeyAuthenticator.isSecure(frame.origin)
            if wasClosed {
                guard await self.opensForPasskey(on: tab), !Task.isCancelled, self.tab === tab else { return }
            }
            let passkey: VaultPasskey
            switch await self.vault.passkeyForPerson(item, origin: frame.origin, isConfirmed: wasClosed) {
            case .passkey(let found): passkey = found
            case .otherSite:
                guard self.tellsPasskey(of: tab) else { return }
                return self.vaultSays(L10n.format("The passkey in “%@” is not for %@.", item.name, VaultSite.host(of: frame.origin)))
            case .unreadable:
                guard self.tellsPasskey(of: tab) else { return }
                return self.vaultSays(HostWords.passwordUnreadable)
            case .unavailable: return
            }
            guard !Task.isCancelled, self.tab === tab else { return }
            self.noteVaultValues([passkey.privateKey])
            self.passkeySignIn.arm(passkey, origin: frame.origin, on: tab.devTools, window: BrowserAgentTools.passkeyWindow,
                                   currentOrigin: { (try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)))?.origin },
                                   isLive: { [weak self] in
                                       guard let self else { return false }
                                       return self.tab === tab && !tab.isClosed && self.vault.isEnabled
                                           && self.keepsPasskey(of: item.id, on: tab, from: frame.origin)
                                   },
                                   onArmed: { [weak self] in
                                       self?.vault.noteUsed(item.id)
                                       self?.showVaultNotice(L10n.format(
                                           "Start this page's passkey sign-in: “%@” answers it for the next minute.", item.name),
                                           for: .seconds(60))
                                   },
                                   done: { [weak self] outcome in
                                       switch outcome {
                                       case .used(let count):
                                           if let count { await self?.vault.updatePasskeyCount(of: item.id, to: count) }
                                           if self?.tab === tab { self?.closeNotice() }
                                       case .failed(let message):
                                           if self?.tab === tab { self?.vaultSays(message) }
                                       case .stopped, .unused:
                                           break
                                       }
                                   })
        }
    }

    func makeVaultPasskey() {
        guard let tab, let address = tab.currentURL else { return }
        isMakingPasskey = true
        passkeySignInTask?.cancel()
        passkeySignIn.disarm()
        let next = L10n.string("The next passkey this site makes is saved in the password manager.")
        let isClosed = vault.isClosed
        passkeyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await !self.tellsUntrusted(tab) else { return self.isMakingPasskey = false }
            if !isClosed, !Task.isCancelled { self.showVaultNotice(next, for: VaultPasskeyEnrollment.window) }
            if isClosed {
                guard await self.opensForPasskey(on: tab), !Task.isCancelled, self.tab === tab,
                      self.keepsPasskey(of: nil, on: tab, from: address) else { return self.isMakingPasskey = false }
                self.showVaultNotice(next, for: VaultPasskeyEnrollment.window)
            }
            await self.passkeySignIn.settled()
            let outcome = await VaultPasskeyEnrollment.enroll(on: tab.devTools, pageAddress: address, vault: self.vault, cancelled: { [weak self] in
                Task.isCancelled || self?.keepsPasskey(of: nil, on: tab, from: address) != true
            }, noteKey: { [weak self] in self?.noteVaultValues([$0]) })
            self.isMakingPasskey = false
            guard self.tellsPasskey(of: tab) else { return }
            switch outcome {
            case .saved(let name): self.vaultSays(L10n.format("Saved the passkey in “%@”.", name))
            case .timedOut where Task.isCancelled: break
            case .timedOut: self.vaultSays(L10n.string("No passkey was made, so none was saved."))
            case .failed(let message): self.vaultSays(message)
            }
        }
    }

    private func opensForPasskey(on tab: BrowserTab) async -> Bool {
        do {
            try await vault.open()
            return true
        } catch {
            if tellsPasskey(of: tab) { vaultSays(error.localizedDescription) }
            return false
        }
    }

    func leavePasskeys() {
        passkeyTask?.cancel()
        passkeySignInTask?.cancel()
        passkeySignIn.disarm()
    }
}
