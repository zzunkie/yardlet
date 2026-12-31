import Foundation

extension BrowserVaultPanel {
    func passwordFieldFocused(on tab: BrowserTab, page: String, isNew: Bool) {
        focusedPasswordPage = page
        guard isNew, vault.isAllowedBuild, vault.isEnabled, vaultPasswordOffer == nil,
              !offeredPasswordPages.contains(page) else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes), self.tab === tab,
                  !self.offeredPasswordPages.contains(page),
                  let shown = await VaultPageScripts.showing(page, tab.devTools, sites: [[site]]) else { return }
            self.offeredPasswordPages.insert(page)
            self.vaultSignInOffer = nil
            self.vaultPasswordOffer = BrowserVaultPasswordOffer(origin: frame.origin, page: shown)
        }
    }

    func useStrongPassword() {
        let offer = vaultPasswordOffer
        vaultPasswordOffer = nil
        guard let tab, vault.isAllowedBuild, vault.isEnabled else { return }
        Task { @MainActor [weak self] in
            guard let self, await !self.tellsUntrusted(tab) else { return }
            guard let field = await VaultPageScripts.newPasswordField(tab.devTools, suffixes: self.vault.suffixes) else {
                guard self.tab === tab else { return }
                return self.vaultSays(L10n.string("This page has no password field to fill."))
            }
            let context = field.context
            guard let password = self.vault.makePassword(rules: context["rules"]?.stringValue,
                                                         minLength: Int(context["minLength"]?.integerValue ?? 0),
                                                         maxLength: Int(context["maxLength"]?.integerValue ?? 0)) else {
                return self.vaultSays(L10n.string("Yardlet could not make a password."))
            }
            let earlier = self.madePassword.flatMap { $0.tab == tab.id && !$0.submitted ? $0.item : nil }
            let origin = field.frame.frame.origin
            let item: VaultItem
            do {
                item = try await self.vault.presaveMadePassword(password, origin: origin,
                                                                username: context["username"]?.stringValue ?? "",
                                                                into: earlier, taskID: self.session)
            } catch {
                self.vaultSays((error as? VaultRefusal)?.message ?? error.localizedDescription)
                if let offer, await self.mayOfferAgain(on: offer.page, of: tab), self.vaultPasswordOffer == nil {
                    self.vaultPasswordOffer = offer
                }
                return
            }
            self.noteVaultValues([password])
            if password.count >= VaultScrubList.shortest {
                tab.send(.guardFilledValues(tab: tab.id, values: VaultScrubList.spellings(of: password)))
            }
            switch await VaultPageScripts.fillNewPassword(tab.devTools, frame: field.frame, fills: tab.vaultFills,
                                                          into: field.objectID, password: password) {
            case .nothing:
                if earlier != item.id {
                    try? await self.vault.deleteMadePassword(item.id, origin: origin, taskID: self.session,
                                                             "The page took nothing: it moved on first or had no password field.")
                }
                guard self.tab === tab else { return }
                return self.vaultSays(L10n.string("This page has no password field to fill."))
            case .unanswered:
                self.vault.logMadePassword(item, .saved, origin: origin, taskID: self.session,
                                           "The page gave no answer to the fill, so the item stays.")
            case .filled:
                break
            }
            self.madePassword = BrowserVaultMadePassword(tab: tab.id, item: item.id, origin: origin)
            self.vaultSays(L10n.format("Saved the new password in “%@”.", item.name))
        }
    }

    func madePasswordSubmitted(username: String, fields: [VaultFormField], origin: String, site: String,
                               on tab: BrowserTab) async {
        guard let made = madePassword, made.tab == tab.id else { return }
        await vault.beginChange()
        defer { vault.endChange() }
        guard var item = vault.items(for: origin).first(where: { $0.id == made.item }),
              let secret = await vault.secret(of: item.id), let password = secret.password,
              self.tab === tab, madePassword?.item == made.item else { return }
        madePassword?.submitted = true
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let unnamed = username.isEmpty && item.username.isEmpty
            ? await vault.unnamedUpdate(password, origin: origin, fields: fields, excluding: item.id) : nil
        let saved: VaultItem? = !username.isEmpty
            ? vault.items(for: origin).first(where: { $0.id != item.id && $0.username == username && $0.admits(fields) })
            : unnamed?.item
        if let saved {
            guard await vault.secret(of: saved.id)?.password != password else {
                return vault.logMadePassword(item, .saved, origin: origin, taskID: session,
                                             "The form holding it was sent; “\(saved.name)” already has it.")
            }
            vaultOffer = BrowserVaultSaveOffer(origin: origin, site: site, username: saved.username, password: password,
                                               updates: saved, presaved: item.id, fields: fields, choices: unnamed?.choices ?? [])
            return vault.logMadePassword(item, .saved, origin: origin, taskID: session,
                                         "The form holding it was sent; the bar asks to update “\(saved.name)”.")
        }
        let merged = item.merging(fields)
        guard !username.isEmpty && item.username != username || Set(merged ?? []) != Set(item.fields ?? []) else {
            return vault.logMadePassword(item, .saved, origin: origin, taskID: session, "The form holding it was sent.")
        }
        if !username.isEmpty { item.username = username }
        item.fields = merged
        guard (try? await vault.saveItem(item, secret: secret)) != nil else { return }
        vault.logMadePassword(item, .saved, origin: origin, taskID: session,
                              "The form holding it was sent; the item took the form's username.")
    }

    func madePasswordCleared(on tab: BrowserTab) {
        guard let made = madePassword, made.tab == tab.id, !made.submitted,
              let item = vault.items.first(where: { $0.id == made.item }) else { return }
        vault.logMadePassword(item, .saved, origin: made.origin, taskID: session,
                              "Its fields were emptied before the form was seen to be sent; the item keeps it.")
    }

    func signInFieldFocused(on tab: BrowserTab, page: String, step: BrowserVaultSignInOffer.Step?, account: String?) {
        guard let step, vault.isAllowedBuild, vault.isEnabled,
              vaultCodeOffer == nil, vaultPasswordOffer == nil, !isWalletOffered else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  self.tab === tab else { return }
            let step1 = self.vaultItemFromEarlierStep(on: tab.currentURL)
            let items = self.vault.pickerItems(for: frame.origin, matching: "", kind: .signIn, first: step1).here
                .filter { step == .password ? $0.hasPassword : !$0.username.isEmpty }
            guard !items.isEmpty else { return }
            guard let shown = await VaultPageScripts.showing(page, tab.devTools, sites: items.map(\.sites)),
                  self.tab === tab else { return }
            if step == .password {
                self.signInPageAccount = account.map { BrowserVaultPageAccount(tab: tab.id, page: shown, username: $0) }
            } else if self.signInPageAccount?.page == shown {
                self.signInPageAccount = nil
            }
            guard !self.dismissedSignInPages.contains(shown) else { return }
            guard self.vaultCodeOffer == nil, self.vaultPasswordOffer == nil, !self.isWalletOffered else { return }
            let earlier = self.signInStep.flatMap { $0.holds(tab.id, origin: frame.origin) ? $0 : nil }
            let offered = step != .password ? items : BrowserVaultSignInOffer.offered(
                items, account: account, earlierItem: earlier?.item, earlierUsername: earlier?.username)
            self.vaultSignInOffer = BrowserVaultSignInOffer(origin: frame.origin, page: shown, step: step, items: offered)
        }
    }

    func dismissSignInOffer() {
        guard let offer = vaultSignInOffer else { return }
        vaultSignInOffer = nil
        dismissedSignInPages.insert(offer.page)
    }

    func fillFromSignInOffer(_ item: VaultItem) {
        guard let tab, let offer = vaultSignInOffer else { return }
        vaultSignInOffer = nil
        let item = vault.items.first { $0.id == item.id } ?? item
        fill(item, codeOnly: false, on: offer.origin) { [weak self] in
            guard let self, await self.mayOfferAgain(on: offer.page, of: tab), self.vaultSignInOffer == nil else { return }
            self.vaultSignInOffer = offer
        }
    }

    private func mayOfferAgain(on page: String, of tab: BrowserTab) async -> Bool {
        guard vault.isClosed, await VaultPageScripts.shows(page, tab.devTools) else { return false }
        return self.tab === tab && vault.isEnabled
    }

    func vaultItemsForPage(_ address: String?) -> [VaultItem] {
        guard let address, let origin = VaultSite.origin(of: address) else { return [] }
        return vault.items(for: origin)
    }

    func showsVaultKey(for address: String?, in vault: VaultCenter) -> Bool {
        vault.isAllowedBuild && vault.isEnabled && !vault.items.isEmpty && !showsStartPage
            && address.flatMap(VaultSite.origin(of:)) != nil
    }

    func openVaultPicker(codes: Bool = false) {
        vaultPickerQuery = ""
        guard !codes, let tab else { return showVaultPicker(codes ? .code : nil) }
        Task { @MainActor [weak self] in
            guard await self?.tellsUntrusted(tab, timeout: .milliseconds(500)) != true else { return }
            let sites = self?.vaultItemsForPage(tab.currentURL).flatMap(\.sites) ?? []
            let kind = await VaultPageScripts.personFieldKind(tab.devTools, sites: sites, timeout: .milliseconds(500))
            guard let self, self.tab === tab else { return }
            self.showVaultPicker(kind)
        }
    }

    private func showVaultPicker(_ kind: VaultPickerKind?) {
        vaultPickerKind = kind
        vaultPickerOrigin = tab?.currentURL.flatMap(VaultSite.origin(of:))
        isVaultPickerShown = true
    }

    func fillFromMenu(_ item: VaultItem, on address: String) {
        vaultPickerKind = nil
        fillForPerson(item, on: VaultSite.origin(of: address))
    }

    func fillFromPicker(_ item: VaultItem) { fillForPerson(item, on: vaultPickerOrigin) }

    func fillForPerson(_ item: VaultItem, on origin: String? = nil) {
        let item = vault.items.first { $0.id == item.id } ?? item
        let codes = vaultPickerKind == .code
        leavePicker()
        if codes { vaultCodeOffer = nil }
        if !codes, !item.hasPassword, item.hasPasskey { return signInWithPasskey(item) }
        fill(item, codeOnly: codes || !item.hasPassword && item.hasOneTimeCode, on: origin)
    }

    func usePasskeyForPerson(_ item: VaultItem) {
        leavePicker()
        signInWithPasskey(vault.items.first { $0.id == item.id } ?? item)
    }

    private func leavePicker() {
        vaultPickerKind = nil
        isVaultPickerShown = false
        vaultPickerQuery = ""
    }

    func copyPasswordForPerson(_ item: VaultItem) {
        isVaultPickerShown = false
        Task { @MainActor in
            guard let password = await vault.passwordForCopy(of: item.id) else {
                return vaultSays(L10n.string("Password was not copied."))
            }
            noteVaultValues([password])
            guard copyVaultValue(password) else { return vaultSays(L10n.string("Password was not copied.")) }
            vaultSays(L10n.string("Password copied. It will be cleared from the clipboard in 90 seconds."))
        }
    }

    func acceptVaultLinkOffer(_ presented: BrowserVaultLinkOffer? = nil) async {
        guard let offer = vaultLinkOffer, presented == nil || presented == offer else { return }
        vaultLinkOffer = nil
        if await vault.link(offer.item.id, to: offer.site) == nil {
            vaultSays(HostWords.passwordUnreadable)
        }
    }

    func fillCodeForPerson(_ item: VaultItem) {
        guard let offer = vaultCodeOffer else { return }
        vaultCodeOffer = nil
        let tab = tab
        let site = offer.items.contains { $0.id == item.id } ? offer.newSite : nil
        fill(item, codeOnly: true, on: offer.origin, linking: site) { [weak self] in
            guard let self, let tab, await self.mayOfferAgain(on: offer.page, of: tab),
                  self.vaultCodeOffer == nil else { return }
            self.vaultCodeOffer = offer
        }
    }

    func fill(_ item: VaultItem, codeOnly: Bool, on origin: String?, linking site: String? = nil,
              refused: @escaping @MainActor () async -> Void = {}) {
        guard let tab else { return }
        Task { @MainActor [weak self] in
            let answered = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10))
            guard let self else { return }
            if let answered, VaultSite.isUntrusted(answered.origin) {
                if self.tab === tab { self.vaultSays(Self.untrustedWords) }
                return
            }
            guard let frame = answered,
                  origin.map({ VaultSite.origin(of: $0) == VaultSite.origin(of: frame.origin) }) ?? true else {
                guard self.tab === tab else { return }
                self.vaultSays(Self.unansweredWords)
                return await refused()
            }
            do {
                try await self.vault.open()
            } catch {
                self.vaultSays(error.localizedDescription)
                return await refused()
            }
            var item = item
            if let site, VaultSite.matches(site, origin: frame.origin) { item = await self.vault.link(item.id, to: site) ?? item }
            let read: VaultFillGrant?
            do {
                read = try await self.vault.valuesForPerson(item, origin: frame.origin, codeOnly: codeOnly)
            } catch {
                self.vaultSays((error as? VaultRefusal)?.message ?? HostWords.passwordUnreadable)
                return await refused()
            }
            guard let grant = read, self.tab === tab, self.vault.isEnabled else { return }
            let secrets = [grant.password] + (grant.secretFields ?? []).map(\.value)
            self.noteVaultValues(secrets + [grant.code])
            let guarded = secrets.compactMap { $0 }.filter { $0.count >= VaultScrubList.shortest }
            if !guarded.isEmpty {
                tab.send(.guardFilledValues(tab: tab.id, values: guarded.flatMap(VaultScrubList.spellings(of:))))
            }
            let filled = await VaultPageScripts.fillForPerson(tab.devTools, frame: frame, sites: grant.item.sites,
                                                              codeSites: grant.codeSites, fills: tab.vaultFills,
                                                              username: grant.username, password: grant.password,
                                                              code: grant.code, fields: grant.item.fields,
                                                              secretFields: grant.secretFields, codeOnly: codeOnly)
            guard filled else {
                guard self.tab === tab, self.vault.isEnabled else { return }
                return self.tellNothingFilled(codeOnly: codeOnly, code: grant.code, of: item)
            }
            self.vault.noteUsed(grant.item.id)
            if !codeOnly, let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) {
                self.signInStep = BrowserVaultSignInStep(tab: tab.id, site: site, username: grant.username ?? item.username,
                                                         item: grant.item.id)
            }
            if !grant.item.sites.contains(where: { VaultSite.matches($0, origin: frame.origin) }),
               let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes), self.tab === tab {
                self.vaultLinkOffer = BrowserVaultLinkOffer(item: grant.item, site: site)
            }
        }
    }

    private func tellNothingFilled(codeOnly: Bool, code: String?, of item: VaultItem) {
        guard codeOnly else { return vaultSays(L10n.string("This page has no sign-in field to fill.")) }
        guard let code, copyVaultValue(code) else { return vaultSays(L10n.string("This page has no code field to fill.")) }
        vaultSays(L10n.format(
            "This page has no code field, so the code from “%@” is copied. It is cleared from the clipboard in 90 seconds.",
            item.name))
    }

    func startVaultDraft() {
        guard let tab, let address = tab.currentURL,
              let site = VaultSite.suggestion(for: address, suffixes: vault.suffixes) else { return }
        Task { @MainActor [weak self] in
            guard await self?.tellsUntrusted(tab) != true else { return }
            let username = await VaultPageScripts.typedUsername(tab.devTools)
            guard let self, self.tab === tab, self.vault.isEnabled else { return }
            self.vaultDraft = BrowserVaultDraft(sites: [site], username: username)
        }
    }
}
