import AppKit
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

struct BrowserWalletFillOffer: Equatable {
    enum Which: String { case address, card }
    var which: Which
    var page: String
}

struct BrowserWalletSaveOffer: Equatable {
    var address: VaultAddress?
    var card: VaultCard?
    var updates = false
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

extension BrowserHostPaneController {
    var vault: VaultCenter { preparedVault ?? MacAgentToolService.shared.vault }

    func prepareVault() async {
        guard preparedVault == nil else { return }
        if let vault = vaultIfPrepared() {
            preparedVault = vault
        } else {
            let vault = await vaultOncePrepared()
            if preparedVault == nil { preparedVault = vault }
        }
    }

    static let neverSaveKey = "Yardlet.vault.neverSave"

    func adoptVault(_ tab: BrowserTab, in view: BrowserHostView) {
        if preparedVault == nil, let vault = vaultIfPrepared() { preparedVault = vault }
        guard preparedVault != nil else {
            vaultAdoptionWhenPrepared?.cancel()
            vaultAdoptionWhenPrepared = Task { [weak self, weak tab, weak view] in
                await self?.prepareVault()
                guard !Task.isCancelled, let self, let tab, let view, self.tab === tab else { return }
                self.vaultAdoptionWhenPrepared = nil
                self.adoptVault(tab, in: view)
            }
            return
        }
        vaultAdoptionWhenPrepared?.cancel()
        vaultAdoptionWhenPrepared = nil
        view.contextMenuItems = { [weak self] menu in self?.contextMenuItems(for: menu) ?? BrowserPanelMenuItems() }
        if vaultFillObserver == nil {
            vaultFillObserver = NotificationCenter.default.addObserver(forName: .vaultFilled, object: nil, queue: .main) { [weak self] note in
                let filledTab = note.userInfo?[VaultFillNotice.tabKey] as? BrowserTabID
                MainActor.assumeIsolated { self?.vaultFilled(tab: filledTab) }
            }
        }
        guard vault.isAllowedBuild && (vault.isEnabled || vault.isWalletEnabled) else { return }
        tab.devTools.onVaultBinding = { [weak self, weak tab] params, session in
            guard params["name"]?.stringValue == VaultPageScripts.offerBinding,
                  let tab, let payload = params["payload"]?.stringValue else { return }
            self?.pageSaid(payload, session: session, on: tab)
        }
        tab.devTools.onFrameAttached = { [weak tab] session in
            guard let tab else { return }
            Task { await VaultPageScripts.installWatchForAttached(tab.devTools, session: session) }
        }
        vaultWatch = (tab.id, UUID())
        Task { await VaultPageScripts.installWatch(tab.devTools) }
    }

    func releaseVault(_ tab: BrowserTab, owns: Bool = true) {
        if owns, let watch = vaultWatch, watch.tab == tab.id {
            tab.devTools.onVaultBinding = nil
            tab.devTools.onFrameAttached = nil
        }
        vaultWatch = nil
        vaultOffer = nil
        vaultCodeOffer = nil
        vaultSetupOffer = nil
        vaultPasswordOffer = nil
        vaultSignInOffer = nil
        signInPageAccount = nil
        vaultLinkOffer = nil
        isVaultPickerShown = false
        focusedPasswordPage = nil
        offeredPasswordPages = []
        dismissedSignInPages = []
        madePassword = nil
        walletFillOffer = nil
        walletSaveOffer = nil
        dismissedWalletPages = []
        dismissedSetups = []
        passkeyTask?.cancel()
        passkeySignInTask?.cancel()
        passkeySignIn.disarm()
        view?.contextMenuItems = nil
    }

    func vaultPageMoved(to address: String) {
        passkeySignIn.pageMoved(to: address)
        if let offer = vaultCodeOffer, offer.page != address { vaultCodeOffer = nil }
        if let offer = vaultSetupOffer, offer.page != address {
            vaultSetupOffer = nil
            if offer.ask != nil, tab?.vaultSetupAsk?.id == offer.ask { tab?.answerSetupAsk(.pageMoved) }
        }
        if let offer = vaultPasswordOffer, offer.page != address { vaultPasswordOffer = nil }
        if let offer = vaultSignInOffer, offer.page != address { vaultSignInOffer = nil }
        if let shown = signInPageAccount, shown.page != address { signInPageAccount = nil }
        if !dismissedSignInPages.contains(address) { dismissedSignInPages.removeAll() }
        if let offer = vaultLinkOffer, !VaultSite.matches(offer.site, origin: address) { vaultLinkOffer = nil }
        if focusedPasswordPage != address { focusedPasswordPage = nil }
        if let offer = walletFillOffer, offer.page != address { walletFillOffer = nil }
    }

    private func pageSaid(_ payload: String, session: String?, on tab: BrowserTab) {
        guard let data = payload.data(using: .utf8),
              let fields = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        if let session {
            Task { @MainActor [weak self, weak tab] in
                guard let self, let tab, self.tab === tab,
                      await self.isSameSiteOOPIF(session: session, on: tab) else { return }
                self.handleWatchFields(fields, on: tab)
            }
            return
        }
        handleWatchFields(fields, on: tab)
    }

    private func isSameSiteOOPIF(session: String, on tab: BrowserTab) async -> Bool {
        guard let frames = try? await VaultPageScripts.frames(tab.devTools, timeout: .seconds(5)),
              let main = frames.first,
              let sessionFrame = frames.first(where: { $0.session == session }),
              let around = VaultPageScripts.origins(around: sessionFrame, in: frames),
              let site = VaultSite.suggestion(for: main.origin, suffixes: vault.suffixes) else { return false }
        return VaultSite.matches([site], origins: [sessionFrame.origin] + around)
    }

    private func handleWatchFields(_ fields: [String: String], on tab: BrowserTab) {
        switch fields["kind"] {
        case "codeField":
            codeFieldShown(on: tab, page: fields["page"] ?? "")
        case "typedSecret": personTypedSecret(on: tab)
        case "qr": scanForCodes(on: tab, page: fields["page"] ?? "", asked: false)
        case "setup": setupsFound(OneTimeCodeSetup.setups(in: fields["text"] ?? ""), on: tab, page: fields["page"] ?? "",
                                  asked: false)
        case "passwordFocus": passwordFieldFocused(on: tab, page: fields["page"] ?? "", isNew: fields["isNew"] == "1")
        case "passwordBlur": focusedPasswordPage = nil
        case "signInFocus":
            signInFieldFocused(on: tab, page: fields["page"] ?? "",
                               step: BrowserVaultSignInOffer.Step(rawValue: fields["step"] ?? ""),
                               account: BrowserVaultSignInOffer.account(fields["username"]))
        case "madeCleared": madePasswordCleared(on: tab)
        case "username": usernameStepTyped(fields["username"] ?? "", on: tab)
        case "walletFocus": walletFieldFocused(on: tab, page: fields["page"] ?? "", which: fields["which"] ?? "")
        case "card": cardSent(fields, on: tab)
        case "address": addressSent(fields["values"] ?? "", on: tab)
        default: personSignedIn(fields, on: tab)
        }
    }

    private func personSignedIn(_ fields: [String: String], on tab: BrowserTab) {
        let made = fields["made"] == "1"
        guard made || !(fields["password"] ?? "").isEmpty else { return }
        let secrets = made ? [] : fields["secrets"].flatMap { try? JSONDecoder().decode([VaultFormField].self, from: Data($0.utf8)) } ?? []
        MacAgentToolService.shared.broker.noteVaultValues([fields["password"]] + secrets.map(\.value))
        let typedUsername = (fields["username"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let others = fields["fields"].flatMap { try? JSONDecoder().decode([VaultFormField].self, from: Data($0.utf8)) } ?? []
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) else { return }
            guard self.vault.isAllowedBuild, self.vault.isEnabled else { return }
            let step = self.signInStep.flatMap { $0.holds(tab.id, origin: frame.origin) ? $0 : nil }
            let username = typedUsername.isEmpty ? step?.username ?? "" : typedUsername
            if made {
                return await self.madePasswordSubmitted(username: username, fields: others, origin: frame.origin, site: site, on: tab)
            }
            guard let password = fields["password"] else { return }
            let never = UserDefaults.yardlet.stringArray(forKey: Self.neverSaveKey) ?? []
            guard !never.contains(site) else { return }
            @MainActor func holds(_ item: VaultItem) async -> Bool {
                guard let secret = await self.vault.secret(of: item.id), secret.password == password else { return false }
                return Set(secret.fields?.merging(secrets) ?? secrets) == Set(secret.fields ?? [])
            }
            if username.isEmpty {
                let update = await self.vault.update(forUnnamed: password, origin: frame.origin, fields: others)
                if update.holdsIt, let item = update.item, await holds(item) {
                    guard self.tab === tab, self.vault.isEnabled,
                          Set(item.merging(others) ?? []) != Set(item.fields ?? []) else { return }
                    self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username, password: password,
                                                            updates: item, fields: others, secretFields: secrets, addsAccount: true)
                    return
                }
                guard self.tab === tab, self.vault.isEnabled else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username, password: password,
                                                        updates: update.item, fields: others, secretFields: secrets,
                                                        choices: update.choices)
                return
            }
            let here = self.vault.items(for: frame.origin)
            if let same = here.first(where: { $0.username == username && $0.admits(others) }) {
                let held = await holds(same)
                guard self.tab === tab, self.vault.isEnabled,
                      !held || Set(same.merging(others) ?? []) != Set(same.fields ?? []) else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username, password: password,
                                                        updates: same, fields: others, secretFields: secrets, addsAccount: held)
                return
            }
            for blank in here where blank.username.isEmpty && blank.admits(others) {
                guard await holds(blank) else { continue }
                guard self.tab === tab, self.vault.isEnabled else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username, password: password,
                                                        updates: blank, fields: others, secretFields: secrets, addsAccount: true)
                return
            }
            guard self.tab === tab, self.vault.isEnabled else { return }
            self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                    password: password, updates: nil, fields: others, secretFields: secrets)
        }
    }

    private func usernameStepTyped(_ username: String, on tab: BrowserTab) {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, vault.isAllowedBuild, vault.isEnabled else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) else { return }
            let item = self.signInStep.flatMap { $0.holds(tab.id, origin: frame.origin) && $0.username == username ? $0.item : nil }
            self.signInStep = BrowserVaultSignInStep(tab: tab.id, site: site, username: username, item: item)
            self.signInPageAccount = nil
        }
    }

    func vaultItemFromEarlierStep(on address: String?) -> UUID? {
        guard let tab, let address, let origin = VaultSite.origin(of: address) else { return nil }
        let step = signInStep.flatMap { $0.holds(tab.id, origin: origin) ? $0 : nil }
        let shown = signInPageAccount.flatMap { $0.tab == tab.id && $0.page == address ? $0.username : nil }
        guard step != nil || shown != nil else { return nil }
        return BrowserVaultSignInOffer.lead(on: origin, in: vault, account: shown, earlierItem: step?.item,
                                            earlierUsername: step?.username)
    }

    private func personTypedSecret(on tab: BrowserTab) {
        guard vault.isAllowedBuild, vault.isEnabled || vault.isWalletEnabled, let used = tab.lastPersonUse,
              ContinuousClock.now - used < .seconds(5) else { return }
        Task { await VaultPageScripts.noteSecretsShown([], on: tab.devTools, fills: tab.vaultFills) }
    }

    func acceptVaultOffer(_ presented: BrowserVaultSaveOffer? = nil, into choice: BrowserVaultTarget? = nil) async {
        guard var offer = vaultOffer, presented == nil || presented == offer else { return }
        vaultOffer = nil
        switch choice {
        case .item(let item):
            offer.updates = item
            offer.addsAccount = false
        case .newItem:
            offer.updates = nil
            if let presaved = offer.presaved, let item = vault.items.first(where: { $0.id == presaved }) {
                return vault.logMadePassword(item, .saved, origin: offer.origin, taskID: session,
                                             "The person kept it in its own item.")
            }
        case nil:
            break
        }
        do {
            if let target = offer.updates {
                let item: VaultItem
                do {
                    await vault.beginChange()
                    defer { vault.endChange() }
                    guard var current = vault.items(for: offer.origin).first(where: { $0.id == target.id }),
                          current.username == target.username, current.admits(offer.fields),
                          var secret = await vault.secret(of: current.id) else {
                        return showVaultNotice(L10n.string("Yardlet could not read this sign-in from the keychain."))
                    }
                    secret.password = offer.password
                    secret.fields = (secret.fields ?? []).merging(offer.secretFields)
                    if current.username.isEmpty { current.username = offer.username }
                    current.fields = current.merging(offer.fields)
                    try await vault.saveItem(current, secret: secret)
                    item = current
                }
                if let presaved = offer.presaved {
                    vault.logMadePassword(item, .saved, origin: offer.origin, taskID: session,
                                          "The person updated the item with the password made on this page.")
                    try await vault.deleteMadePassword(presaved, origin: offer.origin, taskID: session,
                                                 "Its password went into “\(item.name)”, which the person updated.")
                    if madePassword?.item == presaved { madePassword = nil }
                }
            } else {
                let item = VaultItem(name: VaultSite.host(of: offer.origin), sites: [offer.site], username: offer.username,
                                     fields: offer.fields.isEmpty ? nil : offer.fields)
                try await vault.save(item, secret: VaultSecret(password: offer.password,
                                                         fields: offer.secretFields.isEmpty ? nil : offer.secretFields))
            }
        } catch {
            showVaultNotice(error.localizedDescription)
        }
    }

    func neverSaveHere() {
        guard let offer = vaultOffer else { return }
        vaultOffer = nil
        var never = UserDefaults.yardlet.stringArray(forKey: Self.neverSaveKey) ?? []
        if !never.contains(offer.site) { never.append(offer.site) }
        UserDefaults.yardlet.set(never, forKey: Self.neverSaveKey)
    }

    private func passwordFieldFocused(on tab: BrowserTab, page: String, isNew: Bool) {
        focusedPasswordPage = page
        guard isNew, vault.isAllowedBuild, vault.isEnabled, vaultPasswordOffer == nil, !offeredPasswordPages.contains(page) else { return }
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
        vaultPasswordOffer = nil
        guard let tab, vault.isAllowedBuild, vault.isEnabled else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let field = await VaultPageScripts.newPasswordField(tab.devTools, suffixes: self.vault.suffixes) else {
                return self.showVaultNotice(L10n.string("This page has no password field to fill."))
            }
            let context = field.context
            guard let password = self.vault.makePassword(rules: context["rules"]?.stringValue,
                                                         minLength: Int(context["minLength"]?.integerValue ?? 0),
                                                         maxLength: Int(context["maxLength"]?.integerValue ?? 0)) else {
                return self.showVaultNotice(L10n.string("Yardlet could not make a password."))
            }
            let earlier = self.madePassword.flatMap { $0.tab == tab.id && !$0.submitted ? $0.item : nil }
            let origin = field.frame.frame.origin
            let item: VaultItem
            do {
                item = try await self.vault.presaveMadePassword(password, origin: origin, username: context["username"]?.stringValue ?? "",
                                                          into: earlier, taskID: self.session)
            } catch {
                return self.showVaultNotice((error as? VaultRefusal)?.message ?? error.localizedDescription)
            }
            MacAgentToolService.shared.broker.noteVaultValues([password])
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
                return self.showVaultNotice(L10n.string("This page has no password field to fill."))
            case .unanswered:
                self.vault.logMadePassword(item, .saved, origin: origin, taskID: self.session,
                                           "The page gave no answer to the fill, so the item stays.")
            case .filled:
                break
            }
            self.madePassword = BrowserVaultMadePassword(tab: tab.id, item: item.id, origin: origin)
            self.showVaultNotice(L10n.format("Saved the new password in “%@”.", item.name))
        }
    }

    private func madePasswordSubmitted(username: String, fields: [VaultFormField], origin: String, site: String,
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

    private func madePasswordCleared(on tab: BrowserTab) {
        guard let made = madePassword, made.tab == tab.id, !made.submitted,
              let item = vault.items.first(where: { $0.id == made.item }) else { return }
        vault.logMadePassword(item, .saved, origin: made.origin, taskID: session,
                              "Its fields were emptied before the form was seen to be sent; the item keeps it.")
    }

    private func signInFieldFocused(on tab: BrowserTab, page: String, step: BrowserVaultSignInOffer.Step?, account: String?) {
        guard let step, vault.isAllowedBuild, vault.isEnabled,
              vaultCodeOffer == nil, vaultPasswordOffer == nil, walletFillOffer == nil else { return }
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
            guard self.vaultCodeOffer == nil, self.vaultPasswordOffer == nil, self.walletFillOffer == nil else { return }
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
        let offer = vaultSignInOffer
        vaultSignInOffer = nil
        let item = vault.items.first { $0.id == item.id } ?? item
        guard let tab, let offer else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  self.tab === tab, frame.origin == offer.origin else { return }
            self.fill(item, codeOnly: false)
        }
    }

    private func walletFieldFocused(on tab: BrowserTab, page: String, which: String) {
        guard vault.offersWallet, let which = BrowserWalletFillOffer.Which(rawValue: which), walletFillOffer == nil,
              !dismissedWalletPages.contains(page) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let wallet = await self.vault.loadWallet()
            guard which == .card ? !wallet.cards.isEmpty : !wallet.addresses.isEmpty,
                  await VaultPageScripts.shows(page, tab.devTools), self.tab === tab, self.vault.offersWallet,
                  self.walletFillOffer == nil, !self.dismissedWalletPages.contains(page) else { return }
            self.vaultSignInOffer = nil
            self.walletFillOffer = BrowserWalletFillOffer(which: which, page: page)
        }
    }

    func dismissWalletFillOffer() {
        guard let offer = walletFillOffer else { return }
        walletFillOffer = nil
        dismissedWalletPages.insert(offer.page)
    }

    private func cardSent(_ fields: [String: String], on tab: BrowserTab) {
        guard vault.offersWallet, let number = fields["number"], VaultCard.isCardNumber(number),
              let month = Int(fields["month"] ?? ""), (1...12).contains(month), let year = Int(fields["year"] ?? "") else { return }
        let card = VaultCard(name: (fields["name"] ?? "").trimmingCharacters(in: .whitespaces), number: number,
                             expiryMonth: month, expiryYear: year)
        MacAgentToolService.shared.broker.noteVaultValues(card.spellings)
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet else { return }
            guard var saved = wallet.cards.first(where: { $0.number == card.number }) else {
                walletSaveOffer = BrowserWalletSaveOffer(card: card)
                return
            }
            guard saved.expiryMonth != card.expiryMonth || saved.expiryYear != card.expiryYear
                    || !card.name.isEmpty && saved.name != card.name else { return }
            saved.expiryMonth = card.expiryMonth
            saved.expiryYear = card.expiryYear
            if !card.name.isEmpty { saved.name = card.name }
            walletSaveOffer = BrowserWalletSaveOffer(card: saved, updates: true)
        }
    }

    private func addressSent(_ json: String, on tab: BrowserTab) {
        guard vault.offersWallet, let values = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
              let address = VaultAddress(values: values) else { return }
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet, !wallet.addresses.contains(where: { $0.isSame(as: address) }) else { return }
            walletSaveOffer = BrowserWalletSaveOffer(address: address)
        }
    }

    func acceptWalletOffer(_ presented: BrowserWalletSaveOffer? = nil) async {
        guard let offer = walletSaveOffer, presented == nil || presented == offer else { return }
        walletSaveOffer = nil
        do {
            if let card = offer.card { try await vault.saveCard(card) }
            if let address = offer.address { try await vault.saveAddress(address) }
        } catch {
            showVaultNotice(error.localizedDescription)
        }
    }

    func fillWallet(address: VaultAddress) {
        fillWallet(values: address.values, card: nil)
    }

    func fillWallet(card: VaultCard) {
        fillWallet(values: card.values, card: card)
    }

    private func fillWallet(values: [String: String], card: VaultCard?) {
        walletFillOffer = nil
        guard let tab, vault.offersWallet else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            if let card {
                guard await self.vault.confirmPerson(L10n.format("fill the card %@", card.label)) else { return }
                MacAgentToolService.shared.broker.noteVaultValues(card.spellings)
                tab.send(.guardFilledValues(tab: tab.id, values: card.spellings.filter { $0.count >= 12 }))
            }
            let kinds = await VaultPageScripts.fillWallet(tab.devTools, frame: frame, fills: tab.vaultFills, values: values,
                                                          secret: card != nil)
            if kinds?.isEmpty != false { self.showVaultNotice(L10n.string("This page has no field to fill.")) }
        }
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
        guard !codes, let tab else {
            vaultPickerKind = codes ? .code : nil
            isVaultPickerShown = true
            return
        }
        Task { @MainActor [weak self] in
            let sites = self?.vaultItemsForPage(tab.currentURL).flatMap(\.sites) ?? []
            let kind = await VaultPageScripts.personFieldKind(tab.devTools, sites: sites, timeout: .milliseconds(500))
            guard let self, self.tab === tab else { return }
            self.vaultPickerKind = kind
            self.isVaultPickerShown = true
        }
    }

    func fillForPerson(_ item: VaultItem) {
        let item = vault.items.first { $0.id == item.id } ?? item
        let codes = vaultPickerKind == .code
        vaultPickerKind = nil
        isVaultPickerShown = false
        vaultPickerQuery = ""
        if codes { vaultCodeOffer = nil }
        if !codes, !item.hasPassword, item.hasPasskey { return signInWithPasskey(item) }
        fill(item, codeOnly: codes || !item.hasPassword && item.hasOneTimeCode)
    }

    private func signInWithPasskey(_ item: VaultItem) {
        guard let tab else { return }
        passkeySignIn.disarm()
        passkeySignInTask?.cancel()
        passkeySignInTask = Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            let passkey: VaultPasskey
            switch await self.vault.passkeyForPerson(item, origin: frame.origin) {
            case .passkey(let found): passkey = found
            case .otherSite:
                return self.showVaultNotice(L10n.format("The passkey in “%@” is not for %@.", item.name, VaultSite.host(of: frame.origin)))
            case .unavailable: return
            }
            guard !Task.isCancelled, self.tab === tab else { return }
            self.passkeySignIn.arm(passkey, origin: frame.origin, on: tab.devTools, window: BrowserAgentTools.passkeyWindow,
                                   currentOrigin: { (try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)))?.origin },
                                   isLive: { [weak self] in self?.tab === tab && !tab.isClosed && self?.vault.isEnabled == true },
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
                                           if self?.tab === tab { self?.showVaultNotice(message) }
                                       case .stopped, .unused:
                                           break
                                       }
                                   })
        }
    }

    func copyPasswordForPerson(_ item: VaultItem) {
        isVaultPickerShown = false
        Task { @MainActor in
            guard let password = await vault.passwordForCopy(of: item.id) else {
                return showVaultNotice(L10n.string("Password was not copied."))
            }
            MacAgentToolService.shared.broker.noteVaultValues([password])
            VaultClipboard.copy(password, to: vaultPasteboard)
            showVaultNotice(L10n.string("Password copied. It will be cleared from the clipboard in 90 seconds."))
        }
    }

    func acceptVaultLinkOffer(_ presented: BrowserVaultLinkOffer? = nil) async {
        guard let offer = vaultLinkOffer, presented == nil || presented == offer else { return }
        vaultLinkOffer = nil
        if await vault.link(offer.item.id, to: offer.site) == nil {
            showVaultNotice(L10n.string("Yardlet could not read this sign-in from the keychain."))
        }
    }

    func fillCodeForPerson(_ item: VaultItem) {
        let offer = vaultCodeOffer
        vaultCodeOffer = nil
        fill(item, codeOnly: true, linking: offer?.items.contains { $0.id == item.id } == true ? offer?.newSite : nil)
    }

    private func fill(_ item: VaultItem, codeOnly: Bool, linking site: String? = nil) {
        guard let tab else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            var item = item
            if let site, VaultSite.matches(site, origin: frame.origin) { item = await self.vault.link(item.id, to: site) ?? item }
            guard let grant = await self.vault.valuesForPerson(item, origin: frame.origin, codeOnly: codeOnly) else { return }
            guard self.tab === tab, self.vault.isEnabled else { return }
            let secrets = [grant.password] + (grant.secretFields ?? []).map(\.value)
            MacAgentToolService.shared.broker.noteVaultValues(secrets + [grant.code])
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
                if codeOnly, let code = grant.code {
                    VaultClipboard.copy(code, to: self.vaultPasteboard)
                    return self.showVaultNotice(L10n.format(
                        "This page has no code field, so the code from “%@” is copied. It is cleared from the clipboard in 90 seconds.",
                        item.name))
                }
                return self.showVaultNotice(codeOnly ? L10n.string("This page has no code field to fill.")
                                                     : L10n.string("This page has no sign-in field to fill."))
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

    private func codeFieldShown(on tab: BrowserTab, page: String) {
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
                VaultQRCodeReader.setups(in: image.map(VaultQRCodeReader.messages(in:)) ?? [])
            }.value
            guard let self else { return }
            self.isScanningForCodes = false
            self.setupsFound(found, on: tab, page: page ?? tab.currentURL ?? "", asked: asked)
        }
    }

    private func setupsFound(_ found: (setups: [OneTimeCodeSetup], unsupported: Int), on tab: BrowserTab, page: String,
                             asked: Bool) {
        guard vault.isAllowedBuild, vault.isEnabled else { return }
        keepSetupKeysFromAgents(found.setups, on: tab)

        Task { @MainActor [weak self] in
            guard let self else { return }
            var new: [OneTimeCodeSetup] = []
            for setup in found.setups where asked || !dismissedSetups.contains(setup.secret.key) {
                if await !vault.holds(setup.secret) { new.append(setup) }
            }
            guard self.tab === tab, vault.isEnabled else { return }
            guard !new.isEmpty else {
                if asked {
                    showVaultNotice(found.setups.isEmpty
                        ? L10n.string("No two-factor QR code is on the screen.")
                        : L10n.string("The two-factor code on the screen is already saved."))
                }
                return
            }
            guard let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  self.tab === tab, await VaultPageScripts.shows(page, tab.devTools),
                  tab.vaultSetupAsk.map({ $0.answer != nil }) ?? true else { return }
            let site = new.count == 1 ? VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) : nil
            self.vaultCodeOffer = nil
            self.vaultSetupOffer = BrowserVaultSetupOffer(
                origin: frame.origin, site: site, page: page, setups: new, unsupported: found.unsupported,
                target: site == nil ? nil : self.vault.oneTimeCodeTarget(for: new[0], origin: frame.origin),
                choices: site == nil ? [] : self.vault.items(for: frame.origin))
        }
    }

    private func keepSetupKeysFromAgents(_ setups: [OneTimeCodeSetup], on tab: BrowserTab) {
        let spellings = setups.flatMap { VaultPageScripts.spellings(ofSetupKey: $0.secret.key) }
        guard !spellings.isEmpty else { return }
        MacAgentToolService.shared.broker.noteVaultValues(spellings)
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
        vaultSetupOffer = nil
        guard let site = offer.site, !offer.isImport else {
            let count = await vault.importOneTimeCodes(offer.setups)
            showVaultNotice(offer.unsupported > 0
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
        let sourceTab = tab
        let saved: VaultItem
        do {
            saved = try await vault.saveOneTimeCode(offer.setups[0], site: site, into: target)
        } catch {
            return showVaultNotice(error.localizedDescription)
        }
        showVaultNotice(L10n.format("Saved the two-factor code in “%@”.", saved.name))
        guard let tab = sourceTab, self.tab === tab else { return }
        Task { @MainActor [weak self] in
            guard await VaultPageScripts.hasCodeField(tab.devTools), await VaultPageScripts.shows(offer.page, tab.devTools),
                  let self, self.tab === tab, self.vault.isEnabled else { return }
            self.fillCodeForPerson(saved)
        }
    }

    func dismissSetupOffer() {
        guard let offer = vaultSetupOffer else { return }
        vaultSetupOffer = nil
        offer.setups.forEach { dismissedSetups.insert($0.secret.key) }
        if let ask = offer.ask, tab?.vaultSetupAsk?.id == ask { tab?.answerSetupAsk(.declined) }
    }

    func contextMenuItems(for menu: BrowserContextMenu) -> BrowserPanelMenuItems {
        var items = pageMenuItems(for: menu)
        items.trailing = vaultMenuItems(on: menu) + loginImportMenuItems()
        let point = BrowserPoint(x: menu.x, y: menu.y)
        items.last = [BrowserPanelMenuItem(L10n.string("Inspect Element")) { [weak self] in self?.openDevTools(inspecting: point) }]
        return items
    }

    private func vaultMenuItems(on menu: BrowserContextMenu?) -> [BrowserPanelMenuItem] {
        guard vault.isAllowedBuild, vault.isEnabled, let address = tab?.currentURL else { return [] }
        var items: [BrowserPanelMenuItem] = []
        if VaultSite.suggestion(for: address, suffixes: vault.suffixes) != nil {
            if focusedPasswordPage != nil || (menu?.isEditable == true && view?.isPasswordFieldFocused == true) {
                items.append(BrowserPanelMenuItem(L10n.string("Use Strong Password")) { [weak self] in self?.useStrongPassword() })
            }
            let saved = vault.pickerItems(for: VaultSite.origin(of: address), matching: "", kind: .signIn).here
            if !saved.isEmpty {
                items.append(BrowserPanelMenuItem(L10n.string("Fill Saved Sign-In"), children: saved.prefix(10).map { item in
                    BrowserPanelMenuItem(item.accountTitle) { [weak self] in self?.fillForPerson(item) }
                }))
            }
            items.append(BrowserPanelMenuItem(L10n.string("Add to Password Manager…")) { [weak self] in self?.startVaultDraft() })
            if !isMakingPasskey {
                items.append(BrowserPanelMenuItem(L10n.string("Make a Yardlet Passkey")) { [weak self] in self?.makeVaultPasskey() })
            }
        }
        items.append(BrowserPanelMenuItem(L10n.string("Add Two-Factor Code from QR Code")) { [weak self] in
            self?.scanForCodes(asked: true)
        })
        return items
    }

#if DEBUG
    var pageMenuItemsForQA: [BrowserPanelMenuItem] { vaultMenuItems(on: nil) + loginImportMenuItems() }
#endif

    private func startVaultDraft() {
        guard let tab, let address = tab.currentURL, let site = VaultSite.suggestion(for: address, suffixes: vault.suffixes) else { return }
        Task { @MainActor [weak self] in
            let username = await VaultPageScripts.typedUsername(tab.devTools)
            self?.vaultDraft = BrowserVaultDraft(sites: [site], username: username)
        }
    }

    private func makeVaultPasskey() {
        guard let tab, let address = tab.currentURL else { return }
        isMakingPasskey = true
        showVaultNotice(L10n.string("The next passkey this site makes is saved in the password manager."), for: .seconds(120))
        passkeyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await VaultPasskeyEnrollment.enroll(on: tab.devTools, pageAddress: address, vault: self.vault) {
                Task.isCancelled
            }
            self.isMakingPasskey = false
            switch outcome {
            case .saved(let name): self.showVaultNotice(L10n.format("Saved the passkey in “%@”.", name))
            case .timedOut: self.showVaultNotice(L10n.string("No passkey was made, so none was saved."))
            case .failed(let message): self.showVaultNotice(message)
            }
        }
    }

    private func vaultFilled(tab filledTab: BrowserTabID?) {
        guard let filledTab, filledTab == tab?.id else { return }
        isVaultFilling = true
        vaultIndicatorTask?.cancel()
        vaultIndicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.isVaultFilling = false
        }
    }
}
