import Foundation

@MainActor
protocol BrowserVaultPanel: AnyObject, Sendable {
    var session: UUID { get }
    var tab: BrowserTab? { get }
    var vault: VaultCenter { get }
    var showsStartPage: Bool { get }
    var isWalletOffered: Bool { get }

    var vaultOffer: BrowserVaultSaveOffer? { get set }
    var vaultCodeOffer: BrowserVaultCodeOffer? { get set }
    var vaultSetupOffer: BrowserVaultSetupOffer? { get set }
    var vaultPasswordOffer: BrowserVaultPasswordOffer? { get set }
    var vaultSignInOffer: BrowserVaultSignInOffer? { get set }
    var vaultLinkOffer: BrowserVaultLinkOffer? { get set }
    var vaultDraft: BrowserVaultDraft? { get set }
    var isVaultPickerShown: Bool { get set }
    var vaultPickerKind: VaultPickerKind? { get set }
    var vaultPickerQuery: String { get set }
    var vaultPickerOrigin: String? { get set }
    var isVaultFilling: Bool { get set }

    var focusedPasswordPage: String? { get set }
    var offeredPasswordPages: Set<String> { get set }
    var dismissedSignInPages: Set<String> { get set }
    var dismissedSetups: Set<Data> { get set }
    var madePassword: BrowserVaultMadePassword? { get set }
    var signInStep: BrowserVaultSignInStep? { get set }
    var signInPageAccount: BrowserVaultPageAccount? { get set }
    var isScanningForCodes: Bool { get set }
    var vaultWatch: (tab: BrowserTabID, token: UUID)? { get set }
    var vaultFillObserver: (any NSObjectProtocol)? { get set }
    var vaultIndicatorTask: Task<Void, Never>? { get set }
    var isMakingPasskey: Bool { get set }
    var passkeyTask: Task<Void, Never>? { get set }
    var passkeySignInTask: Task<Void, Never>? { get set }
    var passkeySignIn: VaultPersonPasskeySignIn { get }

    func showVaultNotice(_ text: String, for duration: Duration)
    func closeNotice()
    func noteVaultValues(_ values: [String?])
    func copyVaultValue(_ value: String) -> Bool
    func signInWithPasskey(_ item: VaultItem)
    func keepsPasskey(of item: UUID?, on tab: BrowserTab, from address: String) -> Bool
    func tellsPasskey(of tab: BrowserTab) -> Bool
    func walletSaid(_ fields: [String: String], on tab: BrowserTab)
    nonisolated static func codeSetups(inPicture png: Data) async -> (setups: [OneTimeCodeSetup], unsupported: Int)
}

extension BrowserVaultPanel {
    static var neverSaveKey: String { "Yardlet.vault.neverSave" }

    var canWatchForVault: Bool { vault.isAllowedBuild && (vault.isEnabled || vault.isWalletEnabled) }

    func vaultSays(_ text: String) { showVaultNotice(text, for: .seconds(6)) }

    static var unansweredWords: String { L10n.string("The page changed or didn't answer, so nothing was filled.") }

    static var untrustedWords: String {
        L10n.string("This page's certificate isn't trusted, so the password manager doesn't work on it.")
    }

    func tellsUntrusted(_ tab: BrowserTab, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: timeout),
              VaultSite.isUntrusted(frame.origin) else { return false }
        if self.tab === tab { vaultSays(Self.untrustedWords) }
        return true
    }

    func watchVault(_ tab: BrowserTab) {
        if vaultFillObserver == nil {
            vaultFillObserver = NotificationCenter.default.addObserver(
                forName: .vaultFilled, object: nil, queue: .main
            ) { [weak self] note in
                let filledTab = note.userInfo?[VaultFillNotice.tabKey] as? BrowserTabID
                MainActor.assumeIsolated { self?.vaultFilled(tab: filledTab) }
            }
        }
        guard canWatchForVault else { return }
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

    func leaveVaultPage(of tab: BrowserTab, owns: Bool) {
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
        dismissedSetups = []
    }

    func forgetVaultOffers(awayFrom address: String) {
        if isVaultPickerShown, vaultPickerOrigin != VaultSite.origin(of: address) { isVaultPickerShown = false }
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
    }

    func pageSaid(_ payload: String, session: String?, on tab: BrowserTab) {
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

    func isSameSiteOOPIF(session: String, on tab: BrowserTab) async -> Bool {
        guard let frames = try? await VaultPageScripts.frames(tab.devTools, timeout: .seconds(5)),
              let main = frames.first,
              let sessionFrame = frames.first(where: { $0.session == session }),
              let around = VaultPageScripts.origins(around: sessionFrame, in: frames),
              let site = VaultSite.suggestion(for: main.origin, suffixes: vault.suffixes) else { return false }
        return VaultSite.matches([site], origins: [sessionFrame.origin] + around)
    }

    func handleWatchFields(_ fields: [String: String], on tab: BrowserTab) {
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
        case "walletFocus", "card", "address": walletFieldsSaid(fields, on: tab)
        default: personSignedIn(fields, on: tab)
        }
    }

    private func walletFieldsSaid(_ fields: [String: String], on tab: BrowserTab) {
        guard vault.offersWallet else { return }
        if fields["kind"] == "card", let card = BrowserWalletSaveOffer.sentCard(fields) { noteVaultValues(card.spellings) }
        Task { @MainActor [weak self] in
            guard let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  !VaultSite.isUntrusted(frame.origin), let self, self.tab === tab else { return }
            self.walletSaid(fields, on: tab)
        }
    }

    func personSignedIn(_ fields: [String: String], on tab: BrowserTab) {
        let made = fields["made"] == "1"
        guard made || !(fields["password"] ?? "").isEmpty else { return }
        let secrets = made ? [] : Self.formFields(fields["secrets"])
        noteVaultValues([fields["password"]] + secrets.map(\.value))
        let typedUsername = (fields["username"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let others = Self.formFields(fields["fields"])
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) else { return }
            guard self.vault.isAllowedBuild, self.vault.isEnabled else { return }
            let step = self.signInStep.flatMap { $0.holds(tab.id, origin: frame.origin) ? $0 : nil }
            let username = typedUsername.isEmpty ? step?.username ?? "" : typedUsername
            if made {
                return await self.madePasswordSubmitted(username: username, fields: others, origin: frame.origin,
                                                        site: site, on: tab)
            }
            guard let password = fields["password"] else { return }
            let never = UserDefaults.yardlet.stringArray(forKey: Self.neverSaveKey) ?? []
            guard !never.contains(site) else { return }
            @MainActor func holds(_ item: VaultItem) async -> Bool {
                guard !self.vault.isClosed, let secret = await self.vault.secret(of: item.id),
                      secret.password == password else { return false }
                return Set(secret.fields?.merging(secrets) ?? secrets) == Set(secret.fields ?? [])
            }
            if username.isEmpty {
                let update = await self.vault.update(forUnnamed: password, origin: frame.origin, fields: others)
                if update.holdsIt, let item = update.item, await holds(item) {
                    guard self.tab === tab, self.vault.isEnabled,
                          Set(item.merging(others) ?? []) != Set(item.fields ?? []) else { return }
                    self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                            password: password, updates: item, fields: others,
                                                            secretFields: secrets, addsAccount: true)
                    return
                }
                guard self.tab === tab, self.vault.isEnabled else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                        password: password, updates: update.item, fields: others,
                                                        secretFields: secrets, choices: update.choices)
                return
            }
            let here = self.vault.items(for: frame.origin)
            if let same = here.first(where: { $0.username == username && $0.admits(others) }) {
                let held = await holds(same)
                guard self.tab === tab, self.vault.isEnabled,
                      !held || Set(same.merging(others) ?? []) != Set(same.fields ?? []) else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                        password: password, updates: same, fields: others,
                                                        secretFields: secrets, addsAccount: held)
                return
            }
            for blank in here where blank.username.isEmpty && blank.admits(others) {
                guard await holds(blank) else { continue }
                guard self.tab === tab, self.vault.isEnabled else { return }
                self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                        password: password, updates: blank, fields: others,
                                                        secretFields: secrets, addsAccount: true)
                return
            }
            guard self.tab === tab, self.vault.isEnabled else { return }
            self.vaultOffer = BrowserVaultSaveOffer(origin: frame.origin, site: site, username: username,
                                                    password: password, updates: nil, fields: others, secretFields: secrets)
        }
    }

    private static func formFields(_ json: String?) -> [VaultFormField] {
        json.flatMap { try? JSONDecoder().decode([VaultFormField].self, from: Data($0.utf8)) } ?? []
    }

    func usernameStepTyped(_ username: String, on tab: BrowserTab) {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, vault.isAllowedBuild, vault.isEnabled else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)),
                  let site = VaultSite.suggestion(for: frame.origin, suffixes: self.vault.suffixes) else { return }
            let item = self.signInStep.flatMap {
                $0.holds(tab.id, origin: frame.origin) && $0.username == username ? $0.item : nil
            }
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

    func personTypedSecret(on tab: BrowserTab) {
        guard vault.isAllowedBuild, vault.isEnabled || vault.isWalletEnabled, let used = tab.lastPersonUse,
              ContinuousClock.now - used < .seconds(5) else { return }
        Task { await VaultPageScripts.noteSecretsShown([], on: tab.devTools, fills: tab.vaultFills) }
    }

    func acceptVaultOffer(_ presented: BrowserVaultSaveOffer? = nil, into choice: BrowserVaultTarget? = nil) async {
        guard var offer = vaultOffer, presented == nil || presented == offer else { return }
        let source = tab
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
                        offer.updates = nil
                        return ask(again: offer, on: source, HostWords.passwordUnreadable)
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
            ask(again: offer, on: source, error.localizedDescription)
        }
    }

    private func ask(again offer: BrowserVaultSaveOffer, on source: BrowserTab?, _ refusal: String) {
        if vaultOffer == nil, tab === source, vault.isEnabled { vaultOffer = offer }
        vaultSays(refusal)
    }

    func neverSaveHere() {
        guard let offer = vaultOffer else { return }
        vaultOffer = nil
        var never = UserDefaults.yardlet.stringArray(forKey: Self.neverSaveKey) ?? []
        if !never.contains(offer.site) { never.append(offer.site) }
        UserDefaults.yardlet.set(never, forKey: Self.neverSaveKey)
    }

    func vaultFilled(tab filledTab: BrowserTabID?) {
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
