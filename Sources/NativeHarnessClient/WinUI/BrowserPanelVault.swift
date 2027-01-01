import Foundation
import Observation
import WinUI

struct BrowserPanelWallet {
    var said: @MainActor ([String: String], BrowserTab) -> Void = { _, _ in }
    var isOffered: @MainActor () -> Bool = { false }
    var pageMoved: @MainActor (String) -> Void = { _ in }
    var pageLeft: @MainActor () -> Void = {}
}

@MainActor
@Observable
final class BrowserPanelVault: BrowserVaultPanel {
    var vaultOffer: BrowserVaultSaveOffer?
    var vaultCodeOffer: BrowserVaultCodeOffer?
    var vaultSetupOffer: BrowserVaultSetupOffer?
    var vaultPasswordOffer: BrowserVaultPasswordOffer?
    var vaultSignInOffer: BrowserVaultSignInOffer?
    var vaultLinkOffer: BrowserVaultLinkOffer?
    var vaultDraft: BrowserVaultDraft?
    var isVaultPickerShown = false
    var isVaultFilling = false
    @ObservationIgnored var vaultPickerKind: VaultPickerKind?
    @ObservationIgnored var vaultPickerQuery = ""
    @ObservationIgnored var vaultPickerOrigin: String?

    @ObservationIgnored var focusedPasswordPage: String?
    @ObservationIgnored var offeredPasswordPages: Set<String> = []
    @ObservationIgnored var dismissedSignInPages: Set<String> = []
    @ObservationIgnored var dismissedSetups: Set<Data> = []
    @ObservationIgnored var madePassword: BrowserVaultMadePassword?
    @ObservationIgnored var signInStep: BrowserVaultSignInStep?
    @ObservationIgnored var signInPageAccount: BrowserVaultPageAccount?
    @ObservationIgnored var isScanningForCodes = false
    @ObservationIgnored var vaultWatch: (tab: BrowserTabID, token: UUID)?
    @ObservationIgnored var vaultFillObserver: (any NSObjectProtocol)?
    @ObservationIgnored var vaultIndicatorTask: Task<Void, Never>?
    @ObservationIgnored var isMakingPasskey = false
    @ObservationIgnored var passkeyTask: Task<Void, Never>?
    @ObservationIgnored var passkeySignInTask: Task<Void, Never>?
    @ObservationIgnored let passkeySignIn = VaultPersonPasskeySignIn()

    @ObservationIgnored let session: UUID
    @ObservationIgnored let vault: VaultCenter
    @ObservationIgnored let bars = StackPanel()
    @ObservationIgnored let key = BrowserPanelParts.tool(PasswordParts.key, L10n.string("Fill a saved sign-in"))
    @ObservationIgnored let indicator = ConversationStyle.row([
        ComposerParts.glyph(PasswordParts.key, size: 12, color: WindowsTheme.accent),
        ComposerParts.label(L10n.string("Passwords"), size: 12, color: WindowsTheme.accentWords, weight: 600)
    ])
    @ObservationIgnored var wallet = BrowserPanelWallet()
    @ObservationIgnored var showNotice: @MainActor (String, Duration) -> Void = { _, _ in }
    @ObservationIgnored var endNotice: @MainActor () -> Void = {}
    @ObservationIgnored var focusPage: @MainActor () -> Void = {}
    @ObservationIgnored var showsStartPage = true
    @ObservationIgnored private(set) var tab: BrowserTab?
    @ObservationIgnored let log: QAEventLog
    @ObservationIgnored private let owner: FrameworkElement
    @ObservationIgnored private lazy var picker = PasswordPicker(panel: self)
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private(set) var isNarrow = false
    @ObservationIgnored private var drawn = BrowserPanelVaultBars()
    @ObservationIgnored private var openDraft: UUID?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var isStopped = false

    init(session: UUID, vault: VaultCenter, owner: FrameworkElement, log: QAEventLog) {
        self.session = session
        self.vault = vault
        self.owner = owner
        self.log = log
        bars.sizeChanged.addHandler { [weak self] _, args in self?.fit(Double(args?.newSize.width ?? 0)) }
        key.visibility = .collapsed
        key.click.addHandler { [weak self] _, _ in self?.togglePicker() }
        indicator.visibility = .collapsed
        indicator.verticalAlignment = .center
        let help = L10n.string("Yardlet's password manager filled a sign-in for the agent")
        try? AutomationProperties.setName(indicator, help)
        try? ToolTipService.setToolTip(indicator, help)
        for name in [VaultCenter.itemsDidChangeNotification, VaultCenter.didChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: vault, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in self?.vaultChanged() }
            })
        }
        follow()
    }

    func stop() {
        isStopped = true
        (observers + [vaultFillObserver].compactMap { $0 }).forEach(NotificationCenter.default.removeObserver)
        observers = []
        vaultFillObserver = nil
        vaultIndicatorTask?.cancel()
        leavePasskeys()
        picker.close()
    }

    func adopt(_ tab: BrowserTab) {
        self.tab = tab
        watchVault(tab)
        tab.onVaultSetupAskChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.showSetupAsk(of: tab)
        }
        showSetupAsk(of: tab)
    }

    func leave(_ tab: BrowserTab, owns: Bool) {
        if owns { tab.onVaultSetupAskChange = nil }
        leavePasskeys()
        leaveVaultPage(of: tab, owns: owns)
        wallet.pageLeft()
        self.tab = nil
        drawKey()
    }

    func pageMoved(to address: String) {
        passkeySignIn.pageMoved(to: address)
        forgetVaultOffers(awayFrom: address)
        wallet.pageMoved(address)
        drawKey()
    }

    func drawKey() {
        let isShown = showsVaultKey(for: tab?.currentURL, in: vault)
        if !isShown, tab != nil, key.focusState != .unfocused { focusPage() }
        key.visibility = isShown ? .visible : .collapsed
        if !isShown { isVaultPickerShown = false }
    }

    private func vaultChanged() {
        guard !isStopped else { return }
        if let tab, vaultWatch == nil, canWatchForVault { watchVault(tab) }
        if !vault.isAllowedBuild || !vault.isEnabled {
            vaultOffer = nil
            vaultCodeOffer = nil
            vaultPasswordOffer = nil
            vaultSignInOffer = nil
            vaultLinkOffer = nil
        }
        drawKey()
        picker.vaultChanged()
    }

    private func fit(_ width: Double) {
        guard width > 0, isNarrow != (width < BrowserPanelParts.narrowBar) else { return }
        isNarrow.toggle()
        if !drawn.kinds.isEmpty { drawn.draw(for: self, after: drawn) }
    }

    private func togglePicker() {
        if isVaultPickerShown { isVaultPickerShown = false } else { openVaultPicker() }
    }

    private func follow() {
        guard !isStopped else { return }
        reads += 1
        let read = reads
        let (next, isPickerShown, isFilling, draft) = withObservationTracking {
            (BrowserPanelVaultBars(self), isVaultPickerShown, isVaultFilling, vaultDraft)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        if next != drawn {
            let old = drawn
            drawn = next
            next.draw(for: self, after: old)
        }
        if isPickerShown { picker.open(over: key) } else { picker.close() }
        indicator.visibility = isFilling ? .visible : .collapsed
        if let draft { open(draft) }
    }

    private func open(_ draft: BrowserVaultDraft) {
        guard openDraft != draft.id else { return }
        openDraft = draft.id
        vaultDraft = nil
        PasswordItemDialog(vault: vault, item: nil, sites: draft.sites, username: draft.username).open(over: owner) { _ in }
        log.write("browser passwords: new item asked")
    }

    func showVaultNotice(_ text: String, for duration: Duration) { showNotice(text, duration) }

    func closeNotice() { endNotice() }

    func noteVaultValues(_ values: [String?]) {
        WindowsAgentToolService.shared.broker.noteVaultValues(values)
    }

    func copyVaultValue(_ value: String) -> Bool {
        QABackground.holds("copying a password or code") || WindowsPasswordClipboard.copy(value)
    }

    func keepsPasskey(of item: UUID?, on tab: BrowserTab, from address: String) -> Bool {
        BrowserPanelPasskeyRule.keeps(
            isVaultOn: vault.isAllowedBuild && vault.isEnabled,
            hasItem: item.map { id in vault.items.contains { $0.id == id && $0.hasPasskey } } ?? true,
            isCrashed: tab.crash != nil,
            isSameSite: item != nil || BrowserPanelPasskeyRule.isSameSite(tab.currentURL, as: address, suffixes: vault.suffixes))
    }

    func tellsPasskey(of tab: BrowserTab) -> Bool { !isStopped && self.tab === tab }

    var isWalletOffered: Bool { wallet.isOffered() }

    func walletSaid(_ fields: [String: String], on tab: BrowserTab) { wallet.said(fields, tab) }

    nonisolated static func codeSetups(inPicture png: Data) async -> (setups: [OneTimeCodeSetup], unsupported: Int) {
        OneTimeCodeSetup.setups(in: await VaultQRCodeReader.messages(in: png))
    }
}

extension BrowserPanelVault {
    func menuOffers(isEditable: Bool) -> [WebPageMenu.Offer] {
        guard vault.isAllowedBuild, vault.isEnabled, let address = tab?.currentURL else { return [] }
        var offers: [WebPageMenu.Offer] = []
        func offer(_ title: String, _ choose: @escaping @MainActor (BrowserPanelVault) -> Void) {
            offers.append(WebPageMenu.Offer(place: .last, title: title) { [weak self] in
                if let self { choose(self) }
            })
        }
        if VaultSite.suggestion(for: address, suffixes: vault.suffixes) != nil {
            if isEditable, focusedPasswordPage != nil { offer(L10n.string("Use Strong Password")) { $0.useStrongPassword() } }
            let saved = vault.pickerItems(for: VaultSite.origin(of: address), matching: "", kind: .signIn).here
            if !saved.isEmpty {
                let fills = saved.prefix(10).flatMap { item in
                    let fill = WebPageMenu.Offer(place: .last, title: item.menuTitle) { [weak self] in
                        self?.fillFromMenu(item, on: address)
                    }
                    guard item.hasPasskeyBesidePassword else { return [fill] }
                    return [fill, WebPageMenu.Offer(place: .last, title: item.passkeyTitle) { [weak self] in
                        self?.usePasskeyForPerson(item)
                    }]
                }
                offers.append(WebPageMenu.Offer(place: .last, title: L10n.string("Fill Saved Sign-In"), children: fills))
            }
            offer(L10n.string("Add to Password Manager…")) { $0.startVaultDraft() }
            if !isMakingPasskey { offer(L10n.string("Make a Yardlet Passkey")) { $0.makeVaultPasskey() } }
        }
        offer(L10n.string("Add Two-Factor Code from QR Code")) { $0.scanForCodes(asked: true) }
        return offers
    }
}
