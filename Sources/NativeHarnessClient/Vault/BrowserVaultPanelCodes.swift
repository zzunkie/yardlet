import Foundation

extension BrowserVaultPanel {
    func codeFieldShown(on tab: BrowserTab, page: String) {
        guard vault.isAllowedBuild, vault.isEnabled else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            let own = self.vault.items(for: frame.origin).filter(\.hasOneTimeCode)
            let items = own.isEmpty ? self.vault.unlinkedCodeItems(for: frame.origin) : own
            guard !items.isEmpty, self.tab === tab, self.vaultSetupOffer == nil,
                  let shown = await VaultPageScripts.showing(page, tab.devTools, sites: items.map(\.sites)) else { return }
            self.vaultSignInOffer = nil
            self.vaultCodeOffer = BrowserVaultCodeOffer(
                origin: frame.origin, page: shown, items: items,
                newSite: own.isEmpty ? VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) : nil)
        }
    }

    func scanForCodes(on tab: BrowserTab? = nil, page: String? = nil, asked: Bool) {
        guard vault.isAllowedBuild, vault.isEnabled, let tab = tab ?? self.tab, !isScanningForCodes else { return }
        isScanningForCodes = true
        Task { @MainActor [weak self] in
            let shot = try? await tab.devTools.send("Page.captureScreenshot", ["format": .string("png")], timeout: .seconds(10))
            let image = shot?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }
            let found = await Task.detached(priority: .utility) {
                guard let image else { return ([OneTimeCodeSetup](), 0) }
                return await Self.codeSetups(inPicture: image)
            }.value
            guard let self else { return }
            self.isScanningForCodes = false
            self.setupsFound(found, on: tab, page: page ?? tab.currentURL ?? "", asked: asked)
        }
    }

    func setupsFound(_ found: (setups: [OneTimeCodeSetup], unsupported: Int), on tab: BrowserTab, page: String,
                     asked: Bool) {
        guard vault.isAllowedBuild, vault.isEnabled else { return }
        keepSetupKeysFromAgents(found.setups, on: tab)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var new: [OneTimeCodeSetup] = []
            for setup in found.setups where asked || !dismissedSetups.contains(setup.secret.key) {
                if vault.isClosed { new.append(setup) } else if await !vault.holds(setup.secret) { new.append(setup) }
            }
            guard self.tab === tab, vault.isEnabled else { return }
            guard !new.isEmpty else {
                if asked {
                    vaultSays(found.setups.isEmpty
                        ? L10n.string("No two-factor QR code is on the screen.")
                        : L10n.string("The two-factor code on the screen is already saved."))
                }
                return
            }
            let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10))
            if let frame, VaultSite.isUntrusted(frame.origin) {
                if asked, self.tab === tab { vaultSays(Self.untrustedWords) }
                return
            }
            guard let frame, self.tab === tab, await VaultPageScripts.shows(page, tab.devTools) else {
                if asked, self.tab === tab {
                    vaultSays(L10n.string("The page changed or didn't answer, so its QR code wasn't read."))
                }
                return
            }
            guard tab.vaultSetupAsk.map({ $0.answer != nil }) ?? true else { return }
            let site = new.count == 1 ? VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) : nil
            self.vaultCodeOffer = nil
            self.vaultSetupOffer = BrowserVaultSetupOffer(
                origin: frame.origin, site: site, page: page, setups: new, unsupported: found.unsupported,
                target: site == nil ? nil : self.vault.oneTimeCodeTarget(for: new[0], origin: frame.origin),
                choices: site == nil ? [] : self.vault.items(for: frame.origin))
        }
    }

    func keepSetupKeysFromAgents(_ setups: [OneTimeCodeSetup], on tab: BrowserTab) {
        let spellings = setups.flatMap { VaultPageScripts.spellings(ofSetupKey: $0.secret.key) }
        guard !spellings.isEmpty else { return }
        noteVaultValues(spellings)
        Task { await VaultPageScripts.noteSecretsShown(spellings, on: tab.devTools, fills: tab.vaultFills) }
    }

    func showSetupAsk(of tab: BrowserTab) {
        guard let ask = tab.vaultSetupAsk, ask.answer == nil, vault.isAllowedBuild, vault.isEnabled,
              let site = VaultSite.suggestion(for: ask.origin, suffixes: vault.suffixes) else {
            if let offer = vaultSetupOffer, offer.ask != nil, offer.ask != tab.vaultSetupAsk?.id
                || tab.vaultSetupAsk?.answer != nil { vaultSetupOffer = nil }
            return
        }
        guard vaultSetupOffer?.ask != ask.id else { return }
        vaultCodeOffer = nil
        vaultSetupOffer = BrowserVaultSetupOffer(
            origin: ask.origin, site: site, page: tab.currentURL ?? "", setups: [ask.setup], unsupported: 0,
            target: vault.oneTimeCodeTarget(for: ask.setup, origin: ask.origin), choices: vault.items(for: ask.origin),
            ask: ask.id)
    }

    func acceptSetupOffer(_ presented: BrowserVaultSetupOffer? = nil, into choice: BrowserVaultTarget? = nil) async {
        guard let offer = vaultSetupOffer, presented == nil || presented == offer else { return }
        let sourceTab = tab
        vaultSetupOffer = nil
        guard let site = offer.site, !offer.isImport else {
            do { try await vault.open() } catch {
                return ask(again: offer, on: sourceTab, error.localizedDescription)
            }
            let count = await vault.importOneTimeCodes(offer.setups)
            vaultSays(offer.unsupported > 0
                ? L10n.format("Imported %lld two-factor codes. %lld counter-based codes were left out.",
                              Int64(count), Int64(offer.unsupported))
                : L10n.format("Imported %lld two-factor codes.", Int64(count)))
            return
        }
        let target: VaultItem?
        switch choice {
        case .item(let item): target = item
        case .newItem: target = nil
        case nil: target = offer.target
        }
        if let ask = offer.ask {
            guard let tab, tab.vaultSetupAsk?.id == ask else { return }
            switch choice {
            case .item(let item): tab.answerSetupAsk(.save(.item(item.id)))
            case .newItem: tab.answerSetupAsk(.save(.newItem))
            case nil: tab.answerSetupAsk(.save(.suggested))
            }
            return
        }
        let saved: VaultItem
        do {
            saved = try await vault.saveOneTimeCode(offer.setups[0], site: site, into: target)
        } catch {
            return ask(again: offer, on: sourceTab, error.localizedDescription)
        }
        vaultSays(L10n.format("Saved the two-factor code in “%@”.", saved.name))
        guard let tab = sourceTab, self.tab === tab else { return }
        Task { @MainActor [weak self] in
            guard await VaultPageScripts.hasCodeField(tab.devTools), await VaultPageScripts.shows(offer.page, tab.devTools),
                  let self, self.tab === tab, self.vault.isEnabled else { return }
            self.vaultCodeOffer = nil
            self.fill(saved, codeOnly: true, on: offer.origin)
        }
    }

    private func ask(again offer: BrowserVaultSetupOffer, on source: BrowserTab?, _ refusal: String) {
        if vaultSetupOffer == nil, tab === source, vault.isEnabled { vaultSetupOffer = offer }
        vaultSays(refusal)
    }

    func dismissSetupOffer() {
        guard let offer = vaultSetupOffer else { return }
        vaultSetupOffer = nil
        offer.setups.forEach { dismissedSetups.insert($0.secret.key) }
        if let ask = offer.ask, tab?.vaultSetupAsk?.id == ask { tab?.answerSetupAsk(.declined) }
    }
}
