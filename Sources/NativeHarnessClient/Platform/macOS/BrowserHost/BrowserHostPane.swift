import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The pane of one of a task's side-panel browser tabs. It shows that tab of the shared browser host
/// (see `BrowserHostClient` for when the tab and the host live and end), opening it when the host has
/// none for it yet, and routes the tab's dialogs, downloads and find results to native UI. The pane
/// stays while the panel goes from one browser tab to another, and shows the next (`followPanel(_:)`).
@MainActor
@Observable
final class BrowserHostPaneController {
    let session: UUID
    /// The task's workspace, whose side panel holds the tab and which opens it in the host.
    @ObservationIgnored let workspace: TaskWorkspaceState
    /// The side-panel tab this pane shows.
    private(set) var key: UUID
    var addressInput = ""
    var isEditingAddress = false
    /// What the pane last put in the address field; while the field still holds it, the person has
    /// not typed there.
    @ObservationIgnored private var placedAddress = ""
    /// The address field's suggestions while the person types (`BrowserAddressAutocomplete`).
    @ObservationIgnored private(set) lazy var autocomplete = BrowserAddressAutocomplete(
        history: { MacBrowserHost.shared.addressHistory }, service: MacBrowserHost.shared.searchSuggest)
    /// The text the pane itself last put in the address field for a suggestion, which is no typing.
    @ObservationIgnored private var placedFieldText: String?
    /// The address field's selection before its last edit, which tells a deletion from typing.
    @ObservationIgnored private var selectionBeforeEdit: NSRange?
    private(set) var title = ""
    private(set) var isLoading = false
    /// The tab shows no page and the person has not asked for one: its start page lies over it (`showsStartPage`).
    private(set) var isBlankPage = true
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// What the error card and "Unavailable" say: the shown tab's page failed to load (it shows the
    /// failed address), its renderer crashed, or the tab could not be created.
    private(set) var errorMessage: String?
    /// The address `errorMessage` failed at; a page committing at another address clears it.
    @ObservationIgnored private var errorAddress: String?
    /// A load error whose page has not committed yet: it becomes the card when the failed address
    /// commits, and a notice when loading ends with the earlier page still shown.
    @ObservationIgnored private var pendingError: (address: String, message: String)?
    private(set) var notice: String?
    /// The tab's page does not respond (`BrowserTab.unresponsive`): Chrome's "Page Unresponsive" with
    /// Wait and Reload.
    private(set) var isUnresponsive = false
    /// The tab's renderer ended (`BrowserTab.crash`): the Codex app's "This page crashed" with Chrome's
    /// error code, until the page loads again.
    private(set) var crash: BrowserTabCrash?
    private(set) var isAgentDriving = false
    /// The agent holds the shown tab (`BrowserTab.isAgentHolding`): the page keeps the person's clicks, keys and
    /// scrolls out, and a glow and a Take control pill lie over it (`BrowserAgentHoldOverlay`).
    private(set) var isAgentHolding = false
    /// Counts the person's presses and keys the hold kept from the page, for the pill to answer them.
    private(set) var heldPresses = 0
    /// The screen size the shown tab's page is emulated at, and who chose it (`BrowserTab.emulation`), for the
    /// Viewport menu.
    private(set) var emulation: BrowserViewportEmulation?
    /// The agent handed the shown tab to the person and waits for their answer (`BrowserTab.handoff`): a bar above
    /// the page with its reason, Done and Decline.
    private(set) var handoff: BrowserHandoff?
    /// What the shown tab's page asks permission for (`BrowserTab.permissionPrompt`): Chrome's permission
    /// bubble, as a bar above the page.
    private(set) var permissionPrompt: BrowserPermissionPrompt?
    /// Another app's address the page asked to open (`BrowserTab.externalAppQuestion`): Chrome's "Open ‹app›?",
    /// as a bar above the page, with its "Always allow" box.
    private(set) var externalAppQuestion: BrowserExternalAppQuestion?
    var alwaysAllowExternalApp = false
    /// The shown tab's JavaScript dialog (`BrowserTab.javaScriptDialog`), drawn over the page as Chrome draws a tab's
    /// dialog over its tab: only this tab waits on it, the rest of the window stays the person's, and it stays with the
    /// tab while another is shown.
    private(set) var javaScriptDialog: BrowserJavaScriptDialog?
    /// What a prompt's field holds.
    var dialogText = ""
    /// The dialog takes the keyboard: the page had it when the dialog came, as a tab's dialog takes its page's focus.
    private(set) var dialogTakesKeyboard = false
    /// The shown tab's file chooser (`BrowserTab.fileDialog`). One the person's input opened opens over the panel;
    /// one the agent's input opened waits in a bar, for the agent (`browser_file_upload`) or for the person to open,
    /// so it takes no keyboard from what the person is doing.
    private(set) var fileDialog: BrowserFileDialog?
    private(set) var fileDialogByAgent = false
    /// Shows a file chooser over the panel (the system's open and save panels; QA fixtures put their own).
    @ObservationIgnored var fileChooser: any BrowserFileChooserPresenting = BrowserFileChooserPanel()
    /// Pop-ups the page opened without a click, which the browser blocked (`BrowserTab.blockedPopups`): Chrome's
    /// "Pop-ups blocked" in the address field, from which the person opens one.
    private(set) var blockedPopupRequests: [BrowserBlockedPopup] = []
    var blockedPopups: [String] { blockedPopupRequests.map(\.url) }
    private(set) var popupsAllowed = false
    /// The vault (docs/BROWSER_VAULT_DESIGN.md §8): what the person signed in with, offered for saving;
    /// the vault filling this tab for an agent (the header says so); a passkey being made; a new item's draft.
    var vaultOffer: BrowserVaultSaveOffer?
    var isVaultFilling = false
    var isMakingPasskey = false
    var vaultDraft: BrowserVaultDraft?
    /// "Import from Another Browser…" from the page's menu, while its sheet is open.
    var loginImport: BrowserLoginImportRequest?
    /// Two-factor codes (§14): a code field to fill the current code into; a setup QR code to save.
    var vaultCodeOffer: BrowserVaultCodeOffer?
    var vaultSetupOffer: BrowserVaultSetupOffer?
    /// Strong passwords (§15): an empty new-password field to suggest one for; the page whose password field
    /// has the focus (the page menu offers one there); the pages the bar showed on, where it does not show
    /// again; the item a password made in a tab was presaved in, which submitting the form completes.
    var vaultPasswordOffer: BrowserVaultPasswordOffer?
    @ObservationIgnored var focusedPasswordPage: String?
    @ObservationIgnored var offeredPasswordPages: Set<String> = []
    /// Sign-in focus (§6.1): a bar beside the page offering a saved account at an empty username or password field,
    /// as Chrome's and Safari's at-the-field suggestion does. Clicking Fill is what fills; focus alone never fills.
    /// The pages the person dismissed with Not Now, so the bar does not keep reappearing on the same page.
    var vaultSignInOffer: BrowserVaultSignInOffer?
    @ObservationIgnored var dismissedSignInPages: Set<String> = []
    @ObservationIgnored var madePassword: BrowserVaultMadePassword?
    /// A sign-in's earlier step in a tab (§17): the username typed or the item filled there, for the password step.
    @ObservationIgnored var signInStep: BrowserVaultSignInStep?
    /// The account a password step's page names, which the key button's list puts first on that page.
    @ObservationIgnored var signInPageAccount: BrowserVaultPageAccount?
    /// Addresses and cards (§18): the saved ones offered at an empty field of their form, the pages where the person
    /// said not now, and one the person sent, offered for saving.
    var walletFillOffer: BrowserWalletFillOffer?
    @ObservationIgnored var dismissedWalletPages: Set<String> = []
    var walletSaveOffer: BrowserWalletSaveOffer?
    @ObservationIgnored var isScanningForCodes = false
    /// The key button's list (§16): whether it is open, what it offers (the page's field's kind, or codes from the code
    /// bar), and what its search holds; and an item it filled on a site it is not saved for, offered that site.
    var isVaultPickerShown = false
    var vaultPickerKind: VaultPickerKind?
    var vaultPickerQuery = ""
    var vaultLinkOffer: BrowserVaultLinkOffer?
    /// The pasteboard for passwords and codes copied from the picker. QA supplies its own.
    @ObservationIgnored var vaultPasteboard: NSPasteboard = .general
    /// Setup codes the person said no to, not offered again while the tab is shown.
    @ObservationIgnored var dismissedSetups: Set<Data> = []
    @ObservationIgnored var vaultWatch: (tab: BrowserTabID, token: UUID)?
    @ObservationIgnored var vaultFillObserver: (any NSObjectProtocol)?
    @ObservationIgnored var vaultIndicatorTask: Task<Void, Never>?
    @ObservationIgnored var passkeyTask: Task<Void, Never>?
    /// The person's sign-in with a passkey from the vault, while its authenticator waits for the page's request.
    @ObservationIgnored var passkeySignInTask: Task<Void, Never>?
    @ObservationIgnored let passkeySignIn = VaultPersonPasskeySignIn()
    /// The panel picks an element of the page for the task's next message (`BrowserElementPicker`):
    /// the toolbar's button turns it on and off, Escape and a pick end it.
    private(set) var isPickingElement = false
    @ObservationIgnored private var picker: BrowserElementPicker?
    /// Where a picked element goes: the task's composer. Nil leaves the panel without the button.
    @ObservationIgnored var onPickElement: ((BrowserComment) -> Void)?
    var isFindVisible = false
    var findText = ""
    /// The address field or the find bar has the keyboard (the panel's SwiftUI focus), for `BrowserHostView`'s keys.
    @ObservationIgnored var isPanelControlFocused = false
    /// The find bar's "Match Case", off by default as in Chrome and Safari.
    var findMatchesCase = false
    private(set) var findResult: BrowserFindResult?
    /// The address of the link under the pointer (Chromium's status text), shown at the page's lower left.
    private(set) var statusText: String?
    /// The shown tab's page zoom as a percentage (`BrowserTab.zoomPercent`); the address field shows it when it is not 100.
    private(set) var zoomPercent = 100
    private(set) var downloads: [BrowserDownload] = []
    /// The host's tab for `key`, once it is open.
    @ObservationIgnored private(set) var tab: BrowserTab?
    @ObservationIgnored private var tabsObserver: UUID?
    /// While attached, the pane follows the browser tab the panel shows (`followPanel(_:)`); each attach
    /// starts its own follow, and detaching ends it.
    @ObservationIgnored private var panelFollow: UUID?
    /// The side panel's own actions for the page's keys: a new tab (⌘T), closing this one (⌘W), and
    /// showing another of the task's browser tabs (⌃Tab, ⌘1…⌘9).
    @ObservationIgnored var onNewTab: (() -> Void)?
    @ObservationIgnored var onCloseTab: ((UUID) -> Void)?
    @ObservationIgnored var onShowTab: ((UUID) -> Void)?
    /// The page's accessibility for VoiceOver; exists while a tab is shown.
    @ObservationIgnored private(set) var accessibility: BrowserAccessibilityBridge?
    @ObservationIgnored private(set) weak var view: BrowserHostView?
    /// The panel told the lifetime manager it is off screen (`BrowserHostClient.setPanelOccluded`).
    @ObservationIgnored private var isPanelOccluded = false
    /// The view is in no window: its task's views are kept while another task, or a split view's pane with this task,
    /// shows (`TaskSurfaceHostings`). The panel keeps its tab but does not show it, leaving the tab's frames and events
    /// to a panel in a window, until the view is in a window again (`panelWindowChanged`).
    @ObservationIgnored private var isPanelParked = false
    @ObservationIgnored private var agentIndicatorTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// Called for every event of the attached tab (QA fixtures record them).
    @ObservationIgnored var eventObserver: ((BrowserHostEvent) -> Void)?
    /// Called for every page frame placed on screen, on the thread that placed it, with its
    /// paint-to-display latency in milliseconds.
    @ObservationIgnored var frameObserver: (@Sendable (BrowserFrame, Double) -> Void)? {
        didSet { view?.frameDisplay.setObserver(frameObserver) }
    }
#if DEBUG
    /// QA fixtures answer file dialogs themselves instead of showing the open panel.
    @ObservationIgnored var fileDialogOverride = false
#endif

    /// The most recently attached controller, for DEBUG QA fixtures.
    @ObservationIgnored static weak var current: BrowserHostPaneController?

    let client: BrowserHostClient

    init(session: UUID, key: UUID, workspace: TaskWorkspaceState, client: BrowserHostClient) {
        self.session = session
        self.key = key
        self.workspace = workspace
        self.client = client
        placeAddress(workspace.browserTabs.tab(key)?.address ?? "")
        isBlankPage = Self.isBlank(workspace.browserTabs.tab(key)?.address)
    }

    var hasTab: Bool { tab != nil }

    /// A new tab's start page (`BrowserStartPage`), drawn over the tab's blank page until the person or the agent
    /// opens a page in it, or the page fails.
    var showsStartPage: Bool { isBlankPage && errorMessage == nil && crash == nil && !isUnresponsive }

    static func isBlank(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return true }
        return address == "about:blank"
    }

    /// The page's icon, as its side-panel tab shows it.
    var favicon: Data? { workspace.browserTabs.tab(key)?.favicon }

    // MARK: Lifecycle

    func attach(_ view: BrowserHostView) {
        self.view = view
        Self.current = self
        view.surfaceProvider = { MacBrowserHost.shared.surface(for: $0) }
        view.frameDisplay.setObserver(frameObserver)
        view.onOcclusionChange = { [weak self] occluded in self?.panelOcclusionChanged(occluded) }
        view.onShortcut = { [weak self] shortcut in self?.perform(shortcut) }
        view.panelControlHasKeyboard = { [weak self] in self?.isPanelControlFocused == true }
        view.onEscape = { [weak self] in
            guard let self, self.isPickingElement else { return false }
            self.stopPickingElement()
            return true
        }
        // Whether the person is using the shown tab: their keyboard is in its page (`BrowserHostClient.personUse`).
        view.onKeyboardChange = { [weak self] hasKeyboard in
            guard let self, let tab = self.tab, tab.panel === self else { return }
            self.client.setPanelKeyboard(hasKeyboard, on: tab)
        }
        // Back in a window, the panel shows its tab again, or opens it when it has none (the host ended meanwhile, or
        // the panel followed a tab while out of the window); a chooser the person asked for opens then.
        view.onWindowChange = { [weak self, weak view] in
            guard let self, let view else { return }
            guard let tab = self.tab else {
                if view.window != nil { self.open() }
                return
            }
            self.panelWindowChanged(tab)
            if !self.isPanelParked { self.showFileDialog(of: tab) }
        }
        // The pane follows its tab whoever opens, fronts or closes tabs.
        if tabsObserver == nil {
            tabsObserver = client.addTabsObserver(forSession: session) { [weak self] in self?.tabsChanged() }
        }
        open()
        let follow = UUID()
        panelFollow = follow
        followPanel(follow)
    }

    /// Shows the browser tab the side panel shows, now and whenever the panel changes, until the pane
    /// detaches. The pane follows the workspace itself: SwiftUI runs an `onChange(of:)` action once a
    /// frame, so the panel changing tabs twice before the window drew again (the agent fronting and
    /// closing a tab, ⌘W twice, a busy main thread, a window not drawn at all) left the pane on a tab the
    /// panel no longer showed.
    private func followPanel(_ follow: UUID) {
        guard panelFollow == follow else { return }
        let shown = withObservationTracking {
            TaskSurfaceNavigationProjection.browserKey(inTab: workspace.panels.trailingSurfaceID)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followPanel(follow) }
        }
        if let shown { show(shown) }
    }

    /// The panel went to another of the task's browser tabs.
    private func show(_ key: UUID) {
        guard key != self.key else { return }
        self.key = key
        if let tab { release(tab) }
        errorMessage = nil
        isEditingAddress = false
        autocomplete.close()
        placeAddress(workspace.browserTabs.tab(key)?.address ?? "")
        isBlankPage = Self.isBlank(workspace.browserTabs.tab(key)?.address)
        open()
    }

    /// Shows the host's tab for `key`, opening it when the host has none: a tab saved before Yardlet
    /// restarted or lost with the host opens at its page (with the task's other such tabs), a new tab at
    /// its address or blank, with the address field ready.
    private func open() {
        guard let view else { return }
        // Out of every window the panel opens nothing: another panel of the task in a window opens the tab at its size,
        // with its address field ready, and this one takes the tab once it is in a window.
        guard view.window != nil else { return tabsChanged() }
        do {
            // Only a blank tab opened here waits for an address; a tab the agent or a page opened is
            // already on its way to its page.
            let existed = client.tab(key: key, forSession: session) != nil
            let opened = try workspace.openBrowserEngineTab(key, viewport: view.viewport)
            if !existed, let opened, opened.lastPageURL == nil, workspace.browserTabs.tab(key)?.address.isEmpty ?? true {
                placeAddress("")
                isEditingAddress = true
            }
        } catch is BrowserTabLimitError {
            errorMessage = L10n.string("Tab limit reached. Close a tab to open a new one.")
        } catch {
            errorMessage = L10n.format("Chromium could not start: %@", error.localizedDescription)
        }
        tabsChanged()
    }

    /// The task's tabs changed: the pane shows the host's tab for its key, and lets go of one closed.
    private func tabsChanged() {
        let current = client.tab(key: key, forSession: session)
        let unresponsive = current?.unresponsive != nil
        if unresponsive != isUnresponsive { isUnresponsive = unresponsive }
        if current?.crash != crash { crash = current?.crash }
        guard current !== tab else { return }
        if let tab { release(tab) }
        // The next tab's first frame replaces the last one shown; with none, the page area empties.
        if let current { adopt(current) } else { view?.clear() }
    }

    /// The panel left the screen. The tabs stay for the agent and for a quick return, until they are
    /// closed.
    func detach() {
        if let tabsObserver { client.removeTabsObserver(tabsObserver, forSession: session) }
        tabsObserver = nil
        panelFollow = nil
        if let tab { release(tab) }
        agentIndicatorTask?.cancel()
    }

    /// Lets go of a tab: stops showing it, and the panel's own state of it is cleared.
    private func release(_ tab: BrowserTab) {
        stopShowing(tab)
        isPanelParked = false
        self.tab = nil
        title = ""
        isLoading = false
        permissionPrompt = nil
        externalAppQuestion = nil
        blockedPopupRequests = []
        popupsAllowed = false
    }

    /// Stops showing the tab: its dialogs, accessibility, frames and events go back to nobody, unless another panel
    /// took them since (`BrowserTab.panel`).
    private func stopShowing(_ tab: BrowserTab) {
        statusText = nil
        guard !isPanelParked else { return }
        stopPickingElement()
        // The tab's dialog and file chooser stay with it, waiting for the next panel that shows it.
        javaScriptDialog = nil
        fileDialog = nil
        fileChooser.dismiss()
        let owns = tab.panel === self
        if owns {
            client.setPanelKeyboard(false, on: tab)
            // The keyboard focus stays with the view for the next tab; this page no longer has it.
            if view?.hasKeyboardFocus == true { tab.send(.focus(tab: tab.id, isFocused: false)) }
            tab.panel = nil
            tab.eventHandler = nil
            tab.onAgentActivity = nil
            tab.onEmulationChange = nil
            tab.onHandoffChange = nil
            tab.onVaultSetupAskChange = nil
            tab.onHoldChange = nil
        }
        stopAccessibility(sendingDisable: owns)
        if let view {
            MacBrowserHost.shared.stopShowingFrames(of: tab.id, in: view.frameDisplay)
            MacBrowserHost.shared.panelStopsShowing(tab.id, in: view)
        }
        client.detachPanel(from: tab, occluded: isPanelOccluded)
        showHold(false)
        emulation = nil
        handoff = nil
        releaseVault(tab)
        isPanelOccluded = false
        // Disconnect the view from this tab before clearing emulation so `emulatedSize`'s `didSet` cannot send a
        // host-panel resize that overwrites an active remote or agent viewport; a view coming back to a window
        // reports its size before the panel shows the tab again.
        view?.tabID = nil
        view?.sendCommand = nil
        view?.setEmulation(size: nil, scale: nil)
        view?.setPopup(nil)
    }

    func retry() {
        clearError()
        if let tab, tab.openFailure != nil {
            // The host could not open the tab: it opens again in its place.
            reopen(tab)
        } else if let tab {
            tab.send(.navigation(tab: tab.id, action: .reload))
        } else {
            view?.clear()
            // The tabs the host lost come back together, this one in front.
            open()
        }
    }

    private func adopt(_ tab: BrowserTab) {
        guard let view else { return }
        self.tab = tab
        clearError()
        findResult = nil
        isFindVisible = false
        alwaysAllowExternalApp = false
        isPanelParked = view.window == nil
        if !isPanelParked { present(tab, in: view) }
    }

    /// Shows the tab in the view, in a window: the tab's frames, events and Chromium's windows over it come to this
    /// panel, also from another panel that showed it before (`BrowserTab.panel`).
    private func present(_ tab: BrowserTab, in view: BrowserHostView) {
        tab.panel = self
        // A tab the host could not open says why, though it failed before this panel showed it.
        if let failure = tab.openFailure { errorMessage = Self.message(for: failure) }
        // What the header and toolbar show come from the tab, which kept them while another was shown.
        title = tab.title
        isLoading = tab.isLoading
        canGoBack = tab.canGoBack
        canGoForward = tab.canGoForward
        zoomPercent = tab.zoomPercent
        statusText = nil
        permissionPrompt = tab.permissionPrompt
        externalAppQuestion = tab.externalAppQuestion
        blockedPopupRequests = tab.blockedPopupRequests
        popupsAllowed = tab.popupsAllowed
        tab.eventHandler = { [weak self] event in self?.handle(event) }
        tab.onAgentActivity = { [weak self] in self?.agentUsedBrowser() }
        tab.onEmulationChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.showEmulation(of: tab)
        }
        showEmulation(of: tab)
        tab.onHandoffChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.showHandoff(of: tab)
        }
        showHandoff(of: tab)
        tab.onHoldChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.showHold(tab.isAgentHolding)
        }
        view.onHeldKey = { [weak self] in self?.heldPresses &+= 1 }
        showHold(tab.isAgentHolding)
        adoptVault(tab, in: view)
        tab.onVaultSetupAskChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.showSetupAsk(of: tab)
        }
        showSetupAsk(of: tab)
        view.tabID = tab.id
        view.isPasswordFieldFocused = tab.isPasswordFieldFocused
        view.sendCommand = { [weak self, weak tab] command in
            guard let tab else { return }
            if tab.isAgentHolding, Self.isPageInput(command) {
                self?.heldInput(command)
                return
            }
            tab.send(command)
        }
        MacBrowserHost.shared.showFrames(of: tab.id, in: view.frameDisplay)
        // Attaching shows the tab to its engine and asks for a fresh frame, so a tab adopted from an
        // earlier panel (or opened by the agent) paints again now. A panel off screen attaches as one:
        // the tab neither paints nor counts as seen by the person (the memory saver).
        isPanelOccluded = view.isOccluded
        client.attachPanel(to: tab, occluded: isPanelOccluded)
        // A tab shown in a view that has the keyboard focus (another browser tab, one opened again or
        // replaced) gets it, as when the view becomes first responder; before, only that sent it.
        if view.hasKeyboardFocus { tab.send(.focus(tab: tab.id, isFocused: true)) }
        startAccessibility(tab: tab, view: view)
        // Chromium's window over this tab (a passkey dialog) shows over this panel.
        MacBrowserHost.shared.panelShows(tab.id, in: view)
        view.resendViewport()
        client.setPanelKeyboard(view.hasKeyboardFocus && view.window?.isKeyWindow == true, on: tab)
        // A tab opened again shows the page it opens before the page reports its address.
        showAddress(tab.currentURL ?? workspace.browserTabs.tab(key)?.address ?? "")
        isBlankPage = Self.isBlank(tab.currentURL ?? workspace.browserTabs.tab(key)?.address)
        // What the page waits on shows now, also what it asked while another tab or task was shown (a "Leave site?"
        // the person's close brought this tab forward for, among them).
        showJavaScriptDialog(tab.javaScriptDialog)
        showFileDialog(of: tab)
    }

    // MARK: Screen sizes

    /// The view draws the tab at its emulated size, or at the view's own.
    private func showEmulation(of tab: BrowserTab) {
        emulation = tab.emulation
        view?.setEmulation(size: tab.emulation.map { CGSize(width: $0.width, height: $0.height) },
                           scale: tab.emulation?.mobile == true ? 2 : nil)
    }

    /// The person's Viewport menu: a size the page is shown at until they or the agent change it, or the panel's own
    /// size again (Responsive, nil).
    func setViewport(_ preset: BrowserViewportEmulation.Preset?) {
        guard let tab else { return }
        Task { try? await tab.emulate(preset.map { BrowserViewportEmulation($0, owner: .person) }) }
    }

    // MARK: Handing the tab to the person

    private func showHandoff(of tab: BrowserTab) {
        handoff = tab.handoff?.answer == nil ? tab.handoff : nil
    }

    /// The person's Done or Decline in the handoff bar: the agent's wait reads it, and the notification goes.
    func answerHandoff(_ answer: BrowserHandoff.Answer) {
        guard let tab, let handoff = tab.handoff else { return }
        tab.answerHandoff(answer)
        MacAgentToolService.shared.broker.handoffs?.handoffEnded(notice: BrowserAgentTools.handoffNotice(handoff.id))
    }

    // MARK: The tab the agent holds

    /// The person's own input to the page, which a tab the agent holds keeps out: pointer, wheel, keys, text, drags,
    /// edits but Copy, and a choice from the page's context menu. Focus, size, zoom and the toolbar's commands pass.
    static func isPageInput(_ command: BrowserHostCommand) -> Bool {
        switch command {
        case .mouse, .wheel, .key, .composition, .drag, .contextMenuResult: true
        case .edit(_, let action): action != .copy
        default: false
        }
    }

    /// A press the hold kept from the page; a key press arrives through the view's `onHeldKey`, so a modifier held
    /// for a shortcut is none.
    private func heldInput(_ command: BrowserHostCommand) {
        if case .mouse(_, let input) = command, input.kind == .down { heldPresses &+= 1 }
    }

    /// The hold starts or ends on the shown tab; presses counted while it lasted go with it, so the pill does not
    /// answer them when it shows again.
    private func showHold(_ held: Bool) {
        if isAgentHolding != held { isAgentHolding = held }
        view?.isInputHeld = held
        if !held, heldPresses != 0 { heldPresses = 0 }
    }

    /// The pill's Take control: the page takes the person's input again, with the keyboard in it, and the agent's tools
    /// say the person is using the tab.
    func takeControl() {
        guard let tab, tab.isAgentHolding else { return }
        tab.takeControl()
        if let view { view.window?.makeFirstResponder(view) }
    }

    // MARK: A page that does not respond

    /// The header's one line for the tab's state, the first that holds: not responding (the renderer
    /// is there but busy), crashed (the renderer ended), unavailable (a move that failed), loading, ready.
    static func status(isUnresponsive: Bool, isCrashed: Bool = false, hasError: Bool, isLoading: Bool,
                       hasTab: Bool) -> String? {
        if isUnresponsive { return L10n.string("Not responding") }
        if isCrashed { return L10n.string("Crashed") }
        if hasError { return L10n.string("Unavailable") }
        if isLoading { return L10n.string("Loading") }
        return hasTab ? L10n.string("Ready") : nil
    }

    /// Waits for the page, as Chrome's Wait does.
    func waitForUnresponsivePage() {
        guard let tab else { return }
        client.waitForPage(tab)
    }

    /// Opens the page again in place of the stuck one (its renderer ended first when Chromium holds it).
    func reloadUnresponsivePage() {
        guard let tab else { return }
        reopen(tab)
    }

    /// Opens the tab again in its place, under the same side-panel tab, at `url` or its page: a stuck page,
    /// or a tab the host could not open.
    private func reopen(_ tab: BrowserTab, at url: String? = nil) {
        let address = url ?? tab.lastPageURL ?? workspace.browserTabs.tab(key)?.address ?? "about:blank"
        do {
            try client.replace(tab, url: address.isEmpty ? "about:blank" : address)
        } catch {
            errorMessage = L10n.format("Chromium could not start: %@", error.localizedDescription)
        }
    }

    // MARK: The task's other browser tabs (keys on the page)

    /// The task's browser tabs in the panel's order, which is the host's.
    private var browserKeys: [UUID] { TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels) }

    /// The next or previous of the task's browser tabs, wrapping around (⌃Tab, ⌃⇧Tab).
    func showAdjacentTab(_ offset: Int) {
        let keys = browserKeys
        guard keys.count > 1, let index = keys.firstIndex(of: key) else { return }
        onShowTab?(keys[(index + offset + keys.count) % keys.count])
    }

    /// ⌘1…⌘8 show that browser tab; ⌘9 the last, as browsers do.
    func showTab(atShortcut number: Int) {
        let keys = browserKeys
        guard !keys.isEmpty else { return }
        let index = number == 9 ? keys.count - 1 : number - 1
        if keys.indices.contains(index) { onShowTab?(keys[index]) }
    }

    func reopenClosedTab() {
        guard let view else { return }
        do {
            try workspace.reopenClosedBrowserTab(viewport: view.viewport)
        } catch is BrowserTabLimitError {
            showNotice(L10n.string("Tab limit reached. Close a tab to open a new one."))
        } catch {
            errorMessage = L10n.format("Chromium could not start: %@", error.localizedDescription)
        }
    }

    /// The panel left or came back on screen (window miniaturized, covered, on another space, app
    /// hidden). Off screen, the tab stops painting like a panel-less one.
    private func panelOcclusionChanged(_ occluded: Bool) {
        guard let tab, occluded != isPanelOccluded else { return }
        isPanelOccluded = occluded
        if !isPanelParked { client.setPanelOccluded(occluded, on: tab) }
        MacBrowserHost.shared.chromiumWindows.present()
        // A chooser the person asked for opens once the panel is on screen (a window that was not drawn yet).
        if !occluded { showFileDialog(of: tab) }
    }

    /// The view left every window, its task's views kept while another task shows, or is in one again. Out of every
    /// window the panel shows nothing, as when its task's views were let go: the tab goes on as one no panel shows,
    /// hidden and discarded in the memory saver's time (an off-screen panel in a window keeps it, as Chrome keeps a
    /// window's front tab), or another panel of the task shows it; back in a window the panel takes it again, its page
    /// loading again if it was discarded.
    private func panelWindowChanged(_ tab: BrowserTab) {
        guard let view, (view.window == nil) != isPanelParked else { return }
        if isPanelParked {
            isPanelParked = false
            present(tab, in: view)
        } else {
            stopShowing(tab)
            isPanelParked = true
        }
    }

    // MARK: Navigation

    func submitAddress() {
        // Return opens the selected suggestion, as in Chrome; the first row only when it can be first.
        let chosen = autocomplete.selected.flatMap { autocomplete.selection > 0 || $0.canBeDefault ? $0 : nil }
        autocomplete.close()
        isEditingAddress = false
        do {
            let url = try chosen?.destination ?? BrowserURLPolicy.addressFieldURL(addressInput)
            errorMessage = nil
            isBlankPage = false
            if let tab, tab.openFailure != nil {
                reopen(tab, at: url)
            } else if let tab {
                tab.notePersonInput()
                tab.noteTypedNavigation()
                tab.send(.navigate(tab: tab.id, url: url))
            } else {
                // The host could not open the tab before; it opens at the address.
                workspace.browserTabs.setAddress(url, for: key)
                open()
            }
            // As in Chrome (`SetInitialFocus` after a navigation the person starts), the page takes the
            // keyboard from the address field, so its autofocused field shows the caret and takes typing.
            if let view { view.window?.makeFirstResponder(view) }
        } catch {
            showNotice(Self.message(for: error))
        }
    }

    // MARK: Address suggestions (docs/BROWSER_HOST.md, "Address suggestions")

    /// The address field's text changed. What the person types updates the suggestions, and while they type at the
    /// end, not right after deleting and not while an input method composes, the first row's completion follows the
    /// caret, selected (Chrome's inline autocompletion). Deleting is Chrome's `just_deleted_text`: the text got
    /// shorter and the caret is not past where the selection before the edit began.
    func addressTextChanged(from old: String, to text: String) {
        if text == placedFieldText { return }
        placedFieldText = nil
        guard isEditingAddress, text != placedAddress else { return autocomplete.close() }
        let editor = addressEditor
        let length = (text as NSString).length
        let caret = editor.map { $0.string == text ? $0.selectedRange() : NSRange(location: length, length: 0) }
            ?? NSRange(location: length, length: 0)
        let deleted = (old as NSString).length > length && selectionBeforeEdit.map { caret.location <= $0.location } == true
        let atEnd = caret == NSRange(location: length, length: 0)
        autocomplete.update(typed: text, allowsInline: atEnd && !deleted && editor?.hasMarkedText() != true)
        if autocomplete.rows.first?.inlineCompletion.isEmpty == false { showSelectedSuggestion() }
        selectionBeforeEdit = editor?.selectedRange()
    }

    /// A text view's selection changed: the address field's, while it still holds the text the pane knows (not in the
    /// middle of an edit), is the selection the next edit starts from.
    func addressSelectionChanged(in textView: Any?) {
        guard let editor = addressEditor, (textView as AnyObject?) === editor, editor.string == addressInput else { return }
        selectionBeforeEdit = editor.selectedRange()
    }

    /// The address field gained or lost the keyboard; the suggestions close with it.
    func addressFocusChanged(_ focused: Bool) {
        isEditingAddress = focused
        selectionBeforeEdit = nil
        if !focused { autocomplete.close() }
    }

    /// ↑ ↓ Tab ⇧Tab while the suggestions are open: the next or previous row, wrapping around.
    func moveSuggestion(by offset: Int) -> Bool {
        guard autocomplete.isOpen, addressEditor?.hasMarkedText() != true else { return false }
        autocomplete.move(by: offset)
        showSelectedSuggestion()
        return true
    }

    /// Escape, as Chrome's `OnEscapeKeyPressed`: a row the person moved to goes back to the first, open
    /// suggestions close, then the field shows the page's address again all selected, and once it does the page
    /// takes the keyboard.
    func escapeAddress() {
        if autocomplete.isOpen, autocomplete.selection != 0 {
            autocomplete.select(0)
            showSelectedSuggestion()
        } else if autocomplete.isOpen {
            autocomplete.close()
        } else if addressInput != placedAddress {
            let shown = Self.shownAddress(tab?.currentURL ?? workspace.browserTabs.tab(key)?.address ?? "")
            placedAddress = shown
            setFieldText(shown, selecting: NSRange(location: 0, length: (shown as NSString).length))
        } else if let view, hasTab {
            view.window?.makeFirstResponder(view)
        }
    }

    /// Shift-Delete (⇧fn⌫) on a row from the history, or its remove button: Chrome deletes the page or search.
    @discardableResult
    func removeSuggestion(at index: Int? = nil) -> Bool {
        guard autocomplete.isOpen else { return false }
        if let index { autocomplete.select(index) }
        guard autocomplete.removeSelected() else { return false }
        if autocomplete.isOpen { showSelectedSuggestion() } else { setFieldText(autocomplete.typed, selecting: nil) }
        return true
    }

    /// A click on a row opens it.
    func openSuggestion(at index: Int) {
        autocomplete.select(index)
        submitAddress()
    }

    /// A page or site chosen on the start page opens in this tab, as a Chrome tile opens in its tab, and the page takes
    /// the keyboard as after an address the person entered.
    func openStartPage(_ address: String) {
        autocomplete.close()
        isEditingAddress = false
        clearError()
        isBlankPage = false
        placeAddress(address)
        if let tab, tab.openFailure != nil {
            reopen(tab, at: address)
        } else if let tab {
            tab.notePersonInput()
            tab.send(.navigate(tab: tab.id, url: address))
        } else {
            workspace.browserTabs.setAddress(address, for: key)
            open()
        }
        if let view { view.window?.makeFirstResponder(view) }
    }

    /// The field shows the selected row: what was typed and the first row's completion selected after the caret,
    /// or another row's text with the caret at its end (Chrome's temporary text).
    private func showSelectedSuggestion() {
        guard let row = autocomplete.selected else { return }
        if autocomplete.selection == 0 {
            let typed = autocomplete.typed
            setFieldText(typed + row.inlineCompletion, selecting: NSRange(
                location: (typed as NSString).length, length: (row.inlineCompletion as NSString).length))
        } else {
            setFieldText(row.fill, selecting: nil)
        }
    }

    /// Puts `text` in the address field through its field editor, changing only what differs, so the caret and
    /// selection land where `range` says (the end when nil).
    private func setFieldText(_ text: String, selecting range: NSRange?) {
        placedFieldText = text
        if let editor = addressEditor {
            let old = editor.string as NSString, new = text as NSString
            var start = 0
            while start < old.length, start < new.length, old.character(at: start) == new.character(at: start) { start += 1 }
            if start > 0, start < old.length, CFStringIsSurrogateLowCharacter(old.character(at: start)) { start -= 1 }
            let changed = NSRange(location: start, length: old.length - start)
            let replacement = new.substring(from: start)
            if changed.length > 0 || !replacement.isEmpty, editor.shouldChangeText(in: changed, replacementString: replacement) {
                editor.replaceCharacters(in: changed, with: replacement)
                editor.didChangeText()
            }
            editor.setSelectedRange(range ?? NSRange(location: new.length, length: 0))
        }
        addressInput = text
        selectionBeforeEdit = range ?? NSRange(location: (text as NSString).length, length: 0)
    }

    /// The address field's field editor while the field has the keyboard.
    private var addressEditor: NSTextView? {
        guard isEditingAddress, let editor = view?.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    func navigate(_ action: BrowserNavigationAction) {
        guard let tab else { return }
        let reloads = action == .reload || action == .reloadIgnoringCache
        if reloads, tab.openFailure != nil { return retry() }
        tab.notePersonInput()
        if reloads { errorMessage = nil }
        tab.send(.navigation(tab: tab.id, action: action))
    }

    /// The system's print dialog for the page (⌘P), as Chrome's File > Print.
    func printPage() {
        guard let tab else { return }
        tab.notePersonInput()
        tab.send(.print(tab: tab.id))
    }

    /// The address field's zoom button: the page goes back to 100%.
    func resetZoom() {
        guard let tab else { return }
        tab.send(.zoom(tab: tab.id, action: .reset))
    }

    func openExternally() {
        guard let url = BrowserTabMenuActions.externalURL(tab?.currentURL ?? workspace.browserTabs.tab(key)?.address) else { return }
        OutsideBrowser.open(url)
    }

    /// The longest link address the status bubble shows; the bubble cuts it to one line anyway.
    static let statusTextLength = 2048

    /// What the status bubble shows of the host's status text: nothing for one that carries a value the vault filled,
    /// as a title that carries one is not kept (`BrowserTab`), and at most `statusTextLength` characters.
    static func statusText(_ text: String?, carriesFilledValue: (String) -> Bool) -> String? {
        guard let text, !text.isEmpty, !carriesFilledValue(text) else { return nil }
        return String(text.prefix(statusTextLength))
    }

    // MARK: The page's context menu

    /// Chrome's items for what the menu is on (`BrowserHostView.contextMenuItems`): a link's and an image's before the
    /// page's own items, and a search for the selected text after them.
    func pageMenuItems(for menu: BrowserContextMenu) -> BrowserPanelMenuItems {
        var items = BrowserPanelMenuItems()
        for action in BrowserPageMenuAction.actions(for: menu, pageURL: tab?.currentURL) {
            let item = BrowserPanelMenuItem(action.title) { [weak self] in self?.perform(action) }
            if case .searchWeb = action { items.following.append(item) } else { items.leading.append(item) }
        }
        return items
    }

    private func perform(_ action: BrowserPageMenuAction) {
        // The page may have moved since the menu opened: the action runs only where it is still offered, and nothing
        // that carries a value the vault filled leaves the page (a link or a search that holds the password).
        guard let tab, action.mayRun(from: tab.currentURL) else { return }
        guard !client.carriesFilledValue(action.value) else {
            return showNotice(L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        }
        tab.notePersonInput()
        switch action {
        case .openLinkInNewTab(let url), .openImageInNewTab(let url):
            // Behind, as Chrome opens a link from its menu.
            client.openFromPage(url, in: tab, background: true)
        case .copyLinkAddress(let url):
            NSPasteboard.general.declareTypes([.string, .URL], owner: nil)
            NSPasteboard.general.setString(url, forType: .string)
            NSPasteboard.general.setString(url, forType: .URL)
        case .copyImage(let url):
            tab.send(.copyImage(tab: tab.id, url: url))
        case .saveImage(let url):
            tab.send(.saveURL(tab: tab.id, url: url))
        case .searchWeb(let text):
            // In front, as Chrome opens its "Search Google for …".
            guard let url = try? BrowserURLPolicy.search(text) else { return }
            client.openFromPage(url, in: tab, background: false)
        }
    }

    private func perform(_ shortcut: BrowserPanelShortcut) {
        if shortcut == .newTab, TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels).count
            >= BrowserHostClient.maxTabsPerSession {
            return showNotice(L10n.string("Tab limit reached. Close a tab to open a new one."))
        }
        switch shortcut {
        case .find: isFindVisible = true
        case .findNext: findAgain(backward: false)
        case .findPrevious: findAgain(backward: true)
        case .reloadIgnoringCache: navigate(.reloadIgnoringCache)
        case .print: printPage()
        case .focusAddress: isEditingAddress = true
        case .reload: navigate(.reload)
        case .back: navigate(.back)
        case .forward: navigate(.forward)
        case .newTab: onNewTab?()
        case .closeTab: onCloseTab?(key)
        case .reopenClosedTab: reopenClosedTab()
        case .nextTab: showAdjacentTab(1)
        case .previousTab: showAdjacentTab(-1)
        case .selectTab(let number): showTab(atShortcut: number)
        }
    }

    // MARK: Picking an element

    /// The toolbar's button: picking starts (the page takes the keyboard, so Escape reaches the panel)
    /// or stops.
    func togglePickingElement() {
        if isPickingElement { return stopPickingElement() }
        guard let tab, onPickElement != nil else { return }
        let picker = BrowserElementPicker(devTools: tab.devTools)
        self.picker = picker
        isPickingElement = true
        picker.onPick = { [weak self, weak tab, weak picker] node in
            guard let self, let tab, let picker else { return }
            self.picked(node, on: tab, by: picker)
        }
        picker.onCancel = { [weak self] in self?.stopPickingElement() }
        if let view { view.window?.makeFirstResponder(view) }
        Task { @MainActor [weak self] in
            do {
                try await picker.start()
            } catch {
                guard let self, self.picker === picker else { return }
                self.picker = nil
                self.isPickingElement = false
                self.showNotice(L10n.string("This page cannot pick an element."))
            }
        }
    }

    func stopPickingElement() {
        guard let picker else { return }
        self.picker = nil
        isPickingElement = false
        Task { await picker.stop() }
    }

    /// One pick a time, as DevTools' "Select an element": the mode ends, then the element's context
    /// and capture go to the task's composer.
    private func picked(_ node: Int64, on tab: BrowserTab, by picker: BrowserElementPicker) {
        // A second click before the mode is off (a double click) picks nothing more.
        guard self.picker === picker else { return }
        self.picker = nil
        isPickingElement = false
        Task { @MainActor [weak self] in
            // The outline leaves the page before the capture.
            await picker.stop()
            do {
                let found = try await BrowserElementPicker.describe(
                    node, pageURL: tab.currentURL ?? "", on: tab.devTools,
                    scrub: MacAgentToolService.shared.broker.scrubPageText,
                    hidesCredentials: MacAgentToolService.shared.broker.hidesCredentials)
                var comment = found.comment
                if let png = found.png {
                    comment.image = await Task.detached(priority: .userInitiated) {
                        try? ComposerAttachmentIntake.storePastedImage(png, fileExtension: "png")
                    }.value
                }
                self?.onPickElement?(comment)
            } catch {
                self?.showNotice(L10n.string("The element could not be attached."))
            }
        }
    }

    // MARK: Find

    func find(backward: Bool = false) {
        guard let tab, !findText.isEmpty else { return }
        tab.send(.find(tab: tab.id, text: findText, forward: !backward, matchCase: findMatchesCase, findNext: findResult != nil))
    }

    /// ⌘G and ⇧⌘G, as in Chrome and Safari: the next or previous match of the find bar's text, opening the bar again
    /// (or for the first search) where it is closed.
    func findAgain(backward: Bool) {
        isFindVisible = true
        find(backward: backward)
    }

    func toggleFindMatchesCase() {
        findMatchesCase.toggle()
        findTextChanged()
    }

    func closeFind() {
        isFindVisible = false
        findResult = nil
        if let tab { tab.send(.stopFinding(tab: tab.id, clearSelection: true)) }
        if let view { view.window?.makeFirstResponder(view) }
    }

    func findTextChanged() {
        findResult = nil
        guard let tab else { return }
        if findText.isEmpty {
            tab.send(.stopFinding(tab: tab.id, clearSelection: true))
        } else {
            tab.send(.find(tab: tab.id, text: findText, forward: true, matchCase: findMatchesCase, findNext: false))
        }
    }

    // MARK: Downloads

    func cancelDownload(_ download: BrowserDownload) {
        tab?.send(.cancelDownload(tab: tab?.id ?? 0, download: download.id))
    }

    func dismissDownload(_ download: BrowserDownload) {
        downloads.removeAll { $0.id == download.id }
    }

    func revealDownload(_ download: BrowserDownload) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: download.path)])
    }

    // MARK: Events

    private func handle(_ event: BrowserHostEvent) {
        switch event {
        case .frame(_, let frame):
            view?.show(frame)
        case .popup(_, let rect):
            view?.setPopup(rect)
        case .cursor(_, let cursor):
            view?.setCursor(cursor)
        case .tooltip(_, let text):
            view?.setTooltip(text)
        case .statusText(_, let text):
            statusText = Self.statusText(text, carriesFilledValue: client.carriesFilledValue)
        case .zoomLevel(_, let percent):
            zoomPercent = percent
        case .contextMenu(_, let menu):
            view?.showContextMenu(menu)
        case .compositionBounds(_, let rects):
            view?.setCompositionBounds(rects)
        case .dragOperation(_, let operations):
            view?.setDragOperations(operations)
        case .passwordField(_, let isFocused):
            view?.isPasswordFieldFocused = isFocused
        case .address(_, let url):
            statusText = nil
            showAddress(url)
            isBlankPage = Self.isBlank(url)
            vaultPageMoved(to: url)
            if let pending = pendingError, BrowserURLPolicy.sameAddress(url, pending.address) {
                pendingError = nil
                showError(pending.message, at: url)
            } else if let errorAddress, !BrowserURLPolicy.sameAddress(url, errorAddress), !url.hasPrefix("chrome-error:") {
                // A page committed (a move, history.pushState): the failure was another page's.
                clearError()
            }
        case .title(_, let title):
            self.title = title
        case .loading(_, let isLoading, let canGoBack, let canGoForward):
            self.isLoading = isLoading
            self.canGoBack = canGoBack
            self.canGoForward = canGoForward
            // An address that opened no page (a download, a refused scheme) leaves the start page over the blank tab.
            if !isLoading, let url = tab?.currentURL { isBlankPage = Self.isBlank(url) }
            if isLoading {
                // A failure is only another move's once a page commits (below): the error page's own
                // follow-up load (`loading` → -3 → done) keeps it. What waited of an earlier move goes.
                pendingError = nil
            } else if let pending = pendingError {
                // The move failed before it committed and the earlier page is still shown (a 204, a
                // download, a refused scheme): no card over a page that works.
                pendingError = nil
                showNotice(L10n.format("Could not open %@.", Self.shortAddress(pending.address)))
            }
        case .loadError(_, let url, let code, let message) where code != -3 && !Self.isCertificateError(code):
            // A certificate error is left to Chromium's own warning page, as in Chrome: it says what is
            // wrong and, where the error allows, lets the person go on (Advanced, then Proceed).
            let text = "\(message) (\(code))\n\(url)"
            if BrowserURLPolicy.sameAddress(tab?.currentURL, url) {
                showError(text, at: url)
            } else if isLoading {
                pendingError = (url, text)
            }
            // A failure reported once nothing loads belongs to a move already replaced: it is dropped.
        case .loadEnd(_, let url, let status):
            if status == 0, let pending = pendingError, BrowserURLPolicy.sameAddress(url, pending.address) {
                // Chromium committed its error page for the failed address (it reports no address
                // change for it, only this load end with no HTTP status).
                pendingError = nil
                showError(pending.message, at: url)
            } else if status > 0 || (errorAddress.map { !BrowserURLPolicy.sameAddress(url, $0) } ?? false && !url.hasPrefix("chrome-error:")) {
                // A page answered (a reload that worked, another page): it is no longer unavailable.
                clearError()
            }
        case .navigationBlocked(_, let url):
            showNotice(L10n.format("Blocked %@: only http, https, file, about and data addresses open here.", url))
        case .filledValueBlocked:
            showNotice(L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        case .pageCrashed:
            statusText = nil
            blockedPopupRequests = []
            // The crash shows instead (`crash`); a load error before it was the ended page's.
            clearError()
        case .discarded:
            statusText = nil
            accessibility?.handle(event)
            blockedPopupRequests = []
        case .javaScriptDialog, .javaScriptDialogReset, .fileDialog, .dialogClosed:
            if let tab {
                showJavaScriptDialog(tab.javaScriptDialog)
                showFileDialog(of: tab)
            }
        case .permissionPrompt, .permissionPromptDismissed:
            permissionPrompt = tab?.permissionPrompt
        case .externalAppHandled, .newDocument, .newWindow, .blockedPopup, .blockedPopupRemoved, .popupPermission, .openedTab:
            if externalAppQuestion != tab?.externalAppQuestion {
                externalAppQuestion = tab?.externalAppQuestion
                alwaysAllowExternalApp = false
            }
            blockedPopupRequests = tab?.blockedPopupRequests ?? []
            popupsAllowed = tab?.popupsAllowed ?? false
        case .download(_, let download):
            record(download)
        case .remoteDownloadStopped(_, let name):
            showNotice(L10n.format("%@ was not downloaded: it started after this tab was used from another device. Download it here to keep it.", name))
        case .findResult(_, let result):
            findResult = result
        case .accessibilityTree, .accessibilityLocations, .scrollOffset:
            accessibility?.handle(event)
        case .failed(let message, let failed, let limit):
            // The tab could not open (Try again opens it again in its place), or the host failed as a whole.
            errorMessage = failed == nil ? message : Self.message(for: BrowserTabOpenFailure(message: message, limit: limit))
            errorAddress = nil
        case .terminated(let reason):
            statusText = nil
            picker = nil
            isPickingElement = false
            javaScriptDialog = nil
            fileDialog = nil
            fileChooser.dismiss()
            stopAccessibility(sendingDisable: false)
            tab = nil
            view?.tabID = nil
            view?.clear()
            isLoading = false
            permissionPrompt = nil
            externalAppQuestion = nil
            blockedPopupRequests = []
            popupsAllowed = false
            errorMessage = L10n.format("The browser process ended (%@).", reason)
        default:
            break
        }
        eventObserver?(event)
    }

    // MARK: Accessibility

    private func startAccessibility(tab: BrowserTab, view: BrowserHostView) {
        stopAccessibility(sendingDisable: true)
        let bridge = BrowserAccessibilityBridge(tab: tab, view: view, idleTimeout: Self.accessibilityIdleTimeout)
        accessibility = bridge
        view.accessibilitySource = bridge
        bridge.start()
    }

    private func stopAccessibility(sendingDisable: Bool) {
        accessibility?.stop(sendingDisable: sendingDisable)
        if view?.accessibilitySource === accessibility { view?.accessibilitySource = nil }
        accessibility = nil
    }

    /// How long the page's accessibility tree stays on after the last accessibility query while
    /// VoiceOver is off.
    static var accessibilityIdleTimeout: Duration {
#if DEBUG
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-accessibility-idle=") }),
           let seconds = Double(argument.dropFirst("--ui-fixture-browser-accessibility-idle=".count)) {
            return .milliseconds(Int(seconds * 1000))
        }
#endif
        return .seconds(60)
    }

    private func showError(_ message: String, at address: String) {
        errorMessage = message
        errorAddress = address
    }

    private func clearError() {
        errorMessage = nil
        errorAddress = nil
        pendingError = nil
    }

    /// An address as a notice names it: a web page's host, else the whole address.
    static func shortAddress(_ address: String) -> String {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty else { return address }
        return host
    }

    /// As Chrome's address field: one the person is typing in keeps what they typed; one only focused
    /// (a new tab waiting for an address) follows the page.
    private func showAddress(_ url: String) {
        guard !isEditingAddress || addressInput == placedAddress else { return }
        placeAddress(url)
    }

    private func placeAddress(_ url: String) {
        addressInput = Self.shownAddress(url)
        placedAddress = addressInput
    }

    private static func shownAddress(_ url: String) -> String {
        url == "about:blank" ? "" : url
    }

    private func showNotice(_ text: String) {
        showVaultNotice(text)
    }

    /// The notice above the page, for a while (the vault's words use it too).
    func showVaultNotice(_ text: String, for duration: Duration = .seconds(6)) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// The notice's ✕: it takes the page's room until it goes.
    func closeNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    private func agentUsedBrowser() {
        isAgentDriving = true
        agentIndicatorTask?.cancel()
        agentIndicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: BrowserTab.agentDrivingWindow)
            guard !Task.isCancelled else { return }
            self?.isAgentDriving = false
        }
    }

    private func record(_ download: BrowserDownload) {
        if let index = downloads.firstIndex(where: { $0.id == download.id }) {
            downloads[index] = download
        } else {
            downloads.append(download)
            if downloads.count > 3 { downloads.removeFirst(downloads.count - 3) }
        }
        MacBrowserHost.shared.downloadFinished(download)
    }

    // MARK: Dialogs

    /// Answers the page's permission prompt: Chromium keeps an allow or a block for the site.
    func answerPermission(_ result: BrowserPermissionResult) {
        tab?.answerPermission(result)
        permissionPrompt = nil
    }

    /// The person's answer to "Open ‹app›?": Open opens the app (and keeps "Always allow" when checked), Cancel
    /// does nothing.
    func answerExternalApp(open: Bool) {
        tab?.answerExternalApp(open: open, alwaysAllow: alwaysAllowExternalApp)
        externalAppQuestion = nil
        alwaysAllowExternalApp = false
    }

    /// Opens a blocked pop-up from Chrome's list: another tab of the task, in front.
    func openBlockedPopup(_ url: String) {
        guard let tab else { return }
        client.openBlockedPopup(url, from: tab)
        blockedPopupRequests = tab.blockedPopupRequests
        popupsAllowed = tab.popupsAllowed
    }

    func openBlockedPopup(_ popup: BrowserBlockedPopup) {
        guard let tab else { return }
        client.openBlockedPopup(popup, from: tab)
        blockedPopupRequests = tab.blockedPopupRequests
    }

    func setPopupsAllowed(_ allowed: Bool) {
        guard let tab else { return }
        client.setPopupsAllowed(allowed, for: tab)
    }

    /// "Open ‹app›?" in Chrome's words: who asks, and what the box would allow.
    static func externalAppText(_ question: BrowserExternalAppQuestion) -> (title: String, message: String, alwaysAllow: String) {
        let site = URL(string: question.origin).map { url in
            (url.scheme == "https" ? "" : (url.scheme ?? "") + "://") + (url.host() ?? question.origin) + (url.port.map { ":\($0)" } ?? "")
        } ?? question.origin
        return (L10n.format("Open %@?", question.app),
                question.origin.isEmpty ? L10n.string("A website wants to open this application.")
                    : L10n.format("%@ wants to open this application.", question.origin),
                L10n.format("Always allow %@ to open links of this type in the associated app", site))
    }

    /// Chromium's certificate errors (`net::IsCertificateError`: ERR_CERT_COMMON_NAME_INVALID -200 down to
    /// ERR_CERT_END -220, exclusive, and ERR_SSL_PINNED_KEY_NOT_IN_CERT_CHAIN -150), for which it shows its
    /// "Your connection is not private" page.
    static func isCertificateError(_ code: Int) -> Bool {
        (code <= -200 && code > -220) || code == -150
    }

    /// Shows the tab's JavaScript dialog over the page, or none.
    private func showJavaScriptDialog(_ dialog: BrowserJavaScriptDialog?) {
        guard dialog != javaScriptDialog else { return }
        javaScriptDialog = dialog
        dialogText = dialog?.defaultPrompt ?? ""
        dialogTakesKeyboard = dialog != nil && view?.hasKeyboardFocus == true
    }

    /// The person's answer to the dialog over the page: OK (Leave, Reload), or Cancel.
    func answerJavaScriptDialog(accept: Bool) {
        guard let tab, let dialog = javaScriptDialog else { return }
        let hadKeyboard = dialogTakesKeyboard
        tab.send(.javaScriptDialogResult(tab: tab.id, dialog: dialog.id, accepted: accept,
                                         text: dialog.kind == .prompt ? dialogText : nil))
        showJavaScriptDialog(tab.javaScriptDialog)
        // The page has the keyboard again, as when Chrome's dialog closes.
        if hadKeyboard, let view { view.window?.makeFirstResponder(view) }
    }

    /// The dialog's title, in Chrome's words, with the asking page's host so a page cannot pose as Yardlet; a page with
    /// no host (a `data:` or `file:` page) is "This page", as Chrome names it, rather than its whole address.
    static func dialogTitle(_ dialog: BrowserJavaScriptDialog) -> String {
        if dialog.kind == .beforeUnload {
            return dialog.isReload ? L10n.string("Reload site?") : L10n.string("Leave site?")
        }
        let host = URL(string: dialog.origin)?.host() ?? ""
        return host.isEmpty ? L10n.string("This page says") : L10n.format("%@ says", host)
    }

    /// Shows the tab's file chooser: one the person's input opened opens over the panel, one the agent's waits in a bar.
    private func showFileDialog(of tab: BrowserTab) {
        if fileDialog != tab.fileDialog { fileDialog = tab.fileDialog }
        if fileDialogByAgent != tab.fileDialogByAgent { fileDialogByAgent = tab.fileDialogByAgent }
        guard let dialog = tab.fileDialog else { return fileChooser.dismiss() }
        if fileChooser.presented != dialog.id, !tab.fileDialogByAgent { chooseFile() }
    }

    /// Opens the page's waiting file chooser over this panel; the person's files, or Cancel, go back to the page.
    func chooseFile() {
        guard let tab, let dialog = tab.fileDialog, let view, view.window != nil, !isPanelOccluded else { return }
#if DEBUG
        if fileDialogOverride { return }
#endif
        let tabID = tab.id
        fileChooser.present(dialog, over: view) { [weak tab] paths in
            guard let tab, tab.fileDialog?.id == dialog.id else { return }
            tab.send(.fileDialogResult(tab: tabID, dialog: dialog.id, paths: paths))
        }
    }

    /// The bar's Cancel for a chooser the agent's input opened: the page hears Cancel.
    func cancelFileDialog() {
        guard let tab, let dialog = tab.fileDialog else { return }
        tab.send(.fileDialogResult(tab: tab.id, dialog: dialog.id, paths: nil))
    }

    /// What the error card says of a tab the host could not open.
    static func message(for failure: BrowserTabOpenFailure) -> String {
        failure.limit != nil
            ? L10n.string("The browser has too many tabs open. Close a tab in this or another task, then try again.")
            : L10n.format("This tab could not open: %@", failure.message)
    }

    private static func message(for error: Error) -> String {
        switch error as? BrowserURLPolicy.AddressError {
        case .blockedScheme(let scheme):
            L10n.format("Blocked %@: only http, https, file, about and data addresses open here.", scheme + ":")
        case .empty, .invalid, .none:
            L10n.string("Enter a valid address.")
        }
    }
}

/// One of a task's side-panel browser tabs. The pane stays while the panel moves between browser tabs:
/// its controller shows the next tab in the same view, so the page keeps the keyboard.
struct BrowserHostPane: View {
    let workspaceURL: URL
    /// The side panel's actions: a new browser tab, closing one (this tab's ✕ and ⌘W), showing one.
    let onNewTab: () -> Void
    let onCloseTab: (UUID) -> Void
    let onShowTab: (UUID) -> Void
    /// The task's composer takes a picked element; nil leaves the toolbar without the picking button.
    let onPickElement: ((BrowserComment) -> Void)?
    @State private var controller: BrowserHostPaneController
    @FocusState private var isAddressFocused: Bool
    @FocusState private var isFindFocused: Bool
    /// The key button and the save offer follow the vault's items.
    @ObservedObject private var vault = MacAgentToolService.shared.vault
    @AppStorage(BrowserPageSuggestionPreference.key) private var suggestsPages = true
    @Environment(\.openSettings) private var openSettings
    /// Changes when the start page removed a site from the history, which it reads again.
    @State private var startPageRevision = 0

    init(session: UUID, key: UUID, workspace: TaskWorkspaceState, client: BrowserHostClient, workspaceURL: URL,
         onNewTab: @escaping () -> Void, onCloseTab: @escaping (UUID) -> Void, onShowTab: @escaping (UUID) -> Void,
         onPickElement: ((BrowserComment) -> Void)? = nil) {
        self.workspaceURL = workspaceURL
        self.onNewTab = onNewTab
        self.onCloseTab = onCloseTab
        self.onShowTab = onShowTab
        self.onPickElement = onPickElement
        _controller = State(initialValue: BrowserHostPaneController(session: session, key: key, workspace: workspace,
                                                                    client: client))
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(
                title: BrowserTabTitle.make(
                    pageTitle: controller.title.isEmpty
                        ? controller.workspace.browserTabs.tab(controller.key)?.title ?? "" : controller.title,
                    address: controller.tab?.currentURL ?? controller.workspace.browserTabs.tab(controller.key)?.address),
                systemName: "globe",
                favicon: controller.favicon,
                isLoading: controller.isLoading,
                workspaceURL: workspaceURL,
                status: statusText,
                statusTint: controller.errorMessage == nil && !controller.isUnresponsive && controller.crash == nil
                    ? .secondary : .red,
                onClose: { onCloseTab(controller.key) }
            ) {
                if controller.isVaultFilling {
                    Label(L10n.string("Passwords"), systemImage: "key.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .help(L10n.string("Yardlet's password manager filled a sign-in for the agent"))
                        .accessibilityLabel(L10n.string("Yardlet's password manager filled a sign-in for the agent"))
                } else if controller.isAgentDriving {
                    Label(L10n.string("Agent"), systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .help(L10n.string("The agent is using this browser"))
                        .accessibilityLabel(L10n.string("The agent is using this browser"))
                }
                if controller.hasTab {
                    settingsMenu
                    ParityIconButton(systemName: "arrow.up.forward.app", help: L10n.string("Open externally")) {
                        controller.openExternally()
                    }
                }
            }
            toolbar
            if controller.isFindVisible { findBar }
            // The bars sit above the page and take their room from it, as Chrome's infobars do, so none hides the top of
            // the page, such as a sign-in button or a dialog's fields (`BrowserPanelBarsLayout`). Loading changes no
            // size, since each resize lays the page out again: it shows on the tab and the Stop button, as in Chrome and
            // the Codex app.
            BrowserPanelBarsLayout {
                ScrollView {
                    VStack(spacing: 0) {
                        if let handoff = controller.handoff { handoffBar(handoff) }
                        if controller.isUnresponsive { unresponsiveBar }
                        if let prompt = controller.permissionPrompt {
                            BrowserPermissionBar(text: BrowserPermissionBar.text(prompt)) { controller.answerPermission($0) }
                        }
                        if let question = controller.externalAppQuestion { externalAppBar(question) }
                        if let chooser = controller.fileDialog, controller.fileDialogByAgent { fileChooserBar(chooser) }
                        if let offer = controller.vaultOffer { vaultOfferBar(offer) }
                        if let offer = controller.vaultSetupOffer {
                            BrowserVaultSetupBar(offer: offer, dismiss: { controller.dismissSetupOffer() },
                                                 accept: { choice in
                                                     Task { await controller.acceptSetupOffer(offer, into: choice) }
                                                 })
                        }
                        if let offer = controller.vaultCodeOffer { vaultCodeBar(offer) }
                        if let offer = controller.vaultPasswordOffer { vaultPasswordBar(offer) }
                        if let offer = controller.vaultSignInOffer { vaultSignInBar(offer) }
                        if let offer = controller.vaultLinkOffer { vaultLinkBar(offer) }
                        if let offer = controller.walletSaveOffer {
                            BrowserWalletSaveBar(offer: offer, accept: { Task { await controller.acceptWalletOffer(offer) } }) {
                                controller.walletSaveOffer = nil
                            }
                        }
                        if let offer = controller.walletFillOffer {
                            BrowserWalletFillBar(offer: offer, wallet: vault.wallet, fillAddress: controller.fillWallet(address:),
                                                 fillCard: controller.fillWallet(card:), dismiss: controller.dismissWalletFillOffer)
                        }
                        if let notice = controller.notice { noticeBar(notice) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                ZStack(alignment: .top) {
                    BrowserHostViewRepresentable(controller: controller)
                    if controller.showsStartPage {
                        startPage
                    } else if !controller.hasTab, controller.errorMessage == nil {
                        emptyState
                    }
                    if controller.isUnresponsive {
                        // Its bar above the page says so; the page stays.
                    } else if let crash = controller.crash {
                        errorState(title: L10n.string("This page crashed"),
                                   message: L10n.format("%@ ended unexpectedly. Error code: %@",
                                                        BrowserHostPaneController.shortAddress(controller.tab?.currentURL ?? ""),
                                                        crash.errorCode),
                                   action: L10n.string("Reload"))
                    } else if let errorMessage = controller.errorMessage {
                        errorState(title: L10n.string("Page unavailable"), message: errorMessage, action: L10n.string("Try again"))
                    }
                    if controller.isAgentHolding {
                        BrowserAgentHoldOverlay(heldPresses: controller.heldPresses) { controller.takeControl() }
                    }
                    if let dialog = controller.javaScriptDialog {
                        BrowserJavaScriptDialogView(dialog: dialog, controller: controller)
                            .id(dialog.id)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let status = controller.statusText, !controller.showsStartPage { BrowserStatusBubble(text: status) }
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
            if !controller.downloads.isEmpty { downloadList }
        }
        .taskFocus(.browser, isFocused: $isAddressFocused)
        .onChange(of: controller.isEditingAddress) { _, editing in
            if editing { isAddressFocused = true }
        }
        .onChange(of: isAddressFocused) { _, focused in
            controller.addressFocusChanged(focused)
            controller.isPanelControlFocused = focused || isFindFocused
        }
        .onChange(of: isFindFocused) { _, focused in controller.isPanelControlFocused = focused || isAddressFocused }
        .overlayPreferenceValue(BrowserAddressFieldBounds.self) { field in
            // Chrome's dropdown, under the address field and over the page, from the field's start to the panel's
            // edge so that a narrow panel still shows titles and addresses.
            if let field, isAddressFocused, controller.autocomplete.isOpen {
                GeometryReader { proxy in
                    let bounds = proxy[field]
                    BrowserAddressSuggestionList(autocomplete: controller.autocomplete,
                                                 onOpen: { controller.openSuggestion(at: $0) },
                                                 onRemove: { controller.removeSuggestion(at: $0) })
                        .frame(width: max(bounds.width, proxy.size.width - bounds.minX - 10))
                        .offset(x: bounds.minX, y: bounds.maxY + 4)
                }
            }
        }
        .onChange(of: controller.isFindVisible) { _, visible in if visible { isFindFocused = true } }
        .sheet(item: $controller.vaultDraft) { draft in
            // "Add to Password Manager…" from the page's menu: a new item for this site.
            VaultItemSheet(vault: vault, item: nil, draftSites: draft.sites, draftUsername: draft.username) {
                controller.vaultDraft = nil
            }
        }
        .sheet(item: $controller.loginImport) { request in
            BrowserLoginImportSheet(request: request) { profile, sites, history in
                try await controller.importLogins(from: profile, sites: sites, history: history)
            } onDone: {
                controller.loginImport = nil
            }
        }
        .onAppear {
            controller.onNewTab = onNewTab
            controller.onCloseTab = onCloseTab
            controller.onShowTab = onShowTab
            controller.onPickElement = onPickElement
        }
    }

    /// The Claude app's Browser pane settings menu and its Viewport submenu: the panel's own size (Responsive), two
    /// desktop sizes, a phone and a tablet, and the size in use when it is none of them; one the agent set says so.
    /// Then "Import from Another Browser…", where Chrome's and Safari's menus keep their import.
    private var settingsMenu: some View {
        ParityHeaderMenu(systemName: "ellipsis", help: L10n.string("Browser settings")) {
            Menu(L10n.string("Viewport")) {
                Picker(L10n.string("Viewport"), selection: viewportSelection) {
                    Text(viewportTitle(L10n.string("Responsive"), id: "responsive")).tag("responsive")
                    ForEach(Self.viewportPresets, id: \.preset.id) { item in
                        Text(viewportTitle(item.title, id: item.preset.id)).tag(item.preset.id)
                    }
                    if let emulation = controller.emulation, emulation.preset == nil {
                        Text(viewportTitle(L10n.format("Custom (%@)", Self.size(emulation.width, emulation.height)), id: "custom"))
                            .tag("custom")
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button(L10n.string("Import from Another Browser…")) { controller.startLoginImport() }
            if let openSettings {
                // The rest of the browser's settings, and the sign-ins agents fill here, as the Claude app's Browser
                // pane menu leads to its settings.
                Divider()
                Button(L10n.string("All Browser Settings…")) { openSettings(SettingsDestination(.browser)) }
                Button(L10n.string("Passwords…")) { openSettings(SettingsDestination(.vault)) }
            }
        }
    }

    private static let viewportPresets: [(title: String, preset: BrowserViewportEmulation.Preset)] = [
        (size(1280, 800), BrowserViewportEmulation.laptop),
        (size(1024, 768), BrowserViewportEmulation.computer),
        (L10n.format("Mobile (%@)", size(375, 812)), BrowserViewportEmulation.mobile),
        (L10n.format("Tablet (%@)", size(768, 1024)), BrowserViewportEmulation.tablet)
    ]

    private static func size(_ width: Int, _ height: Int) -> String {
        L10n.format("%@ × %@", String(width), String(height))
    }

    /// The selected row says when the agent chose it, as the Claude app's "Set by Claude".
    private func viewportTitle(_ title: String, id: String) -> String {
        guard controller.emulation?.owner == .agent, viewportSelection.wrappedValue == id else { return title }
        return L10n.format("%@ · Set by the agent", title)
    }

    private var viewportSelection: Binding<String> {
        Binding {
            guard let emulation = controller.emulation else { return "responsive" }
            return emulation.preset?.id ?? "custom"
        } set: { id in
            guard id != "custom" else { return }
            controller.setViewport(Self.viewportPresets.first { $0.preset.id == id }?.preset)
        }
    }

    /// The agent handed this tab to the person (`browser_handoff`): what it asks, and the answers it waits for.
    private func handoffBar(_ handoff: BrowserHandoff) -> some View {
        BrowserHandoffBar(reason: handoff.reason, decline: { controller.answerHandoff(.declined) },
                          done: { controller.answerHandoff(.done) })
    }

    /// Chrome's "Page Unresponsive", with its Wait and a Reload in place of Exit pages.
    private var unresponsiveBar: some View {
        HStack(spacing: 8) {
            Label(L10n.string("Page Unresponsive"), systemImage: "hourglass")
                .font(.callout.weight(.semibold))
            Spacer(minLength: 4)
            Button(L10n.string("Wait")) { controller.waitForUnresponsivePage() }
                .controlSize(.small).parityPointer()
            Button(L10n.string("Reload")) { controller.reloadUnresponsivePage() }
                .controlSize(.small).parityPointer()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    /// The panel's notice, for a while or until the person closes it (`showVaultNotice`).
    private func noticeBar(_ notice: String) -> some View {
        HStack(spacing: 8) {
            Label(notice, systemImage: "hand.raised")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            ParityIconButton(systemName: "xmark", help: L10n.string("Close")) { controller.closeNotice() }
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ParityIconButton(systemName: "chevron.left", help: L10n.string("Back")) { controller.navigate(.back) }
                    .disabled(!controller.canGoBack)
                ParityIconButton(systemName: "chevron.right", help: L10n.string("Forward")) { controller.navigate(.forward) }
                    .disabled(!controller.canGoForward)
                ParityIconButton(
                    systemName: controller.isLoading ? "xmark" : "arrow.clockwise",
                    help: controller.isLoading ? L10n.string("Stop") : L10n.string("Reload")
                ) {
                    controller.navigate(controller.isLoading ? .stop : .reload)
                }
                .disabled(!controller.hasTab)
            }
            TextField(L10n.string("Search Google or type a URL"), text: Binding(
                get: { controller.addressInput },
                set: { text in
                    let previous = controller.addressInput
                    guard text != previous else { return }
                    controller.addressInput = text
                    // Inline completion changes the field too. Handle the edit at its source,
                    // before SwiftUI observes the completed text in this frame.
                    controller.addressTextChanged(from: previous, to: text)
                }))
                .focused($isAddressFocused)
                .textFieldStyle(.plain)
                .font(.callout.monospaced())
                // Submitting gives the page the keyboard (`submitAddress`); a focus change here would take
                // it back to the window.
                .onSubmit { controller.submitAddress() }
                .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                    controller.addressSelectionChanged(in: note.object)
                }
                // Chrome's keys for its dropdown; each passes on to the field while the suggestions are closed.
                .onMacKeyPress(.addressNext) { controller.moveSuggestion(by: 1) ? .handled : .ignored }
                .onMacKeyPress(.addressPrevious) { controller.moveSuggestion(by: -1) ? .handled : .ignored }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    guard MacShortcut.addressNextTab.matches(press) || MacShortcut.addressPreviousTab.matches(press) else { return .ignored }
                    let back = MacShortcut.addressPreviousTab.matches(press) ||
                        (MacShortcutPreferences.shared.snapshot.overrides[MacShortcut.addressNextTab.id] == nil && press.modifiers.contains(.shift))
                    return controller.moveSuggestion(by: back ? -1 : 1) ? .handled : .ignored
                }
                .onMacKeyPress(.addressRemove, phases: .down) { press in
                    (MacShortcutPreferences.shared.snapshot.overrides[MacShortcut.addressRemove.id] != nil || press.modifiers.contains(.shift)) && controller.removeSuggestion() ? .handled : .ignored
                }
                .onMacShortcutExit { controller.escapeAddress() }
                .padding(.leading, 10)
                .padding(.trailing, controller.zoomPercent == 100 || controller.showsStartPage ? 10 : 56)
                .frame(height: 30)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay(alignment: .trailing) {
                    // Safari's zoom in the address field, as Chrome's magnifier there: the page is not at 100%, and a
                    // click puts it back.
                    if controller.zoomPercent != 100, !controller.showsStartPage {
                        BrowserZoomButton(percent: controller.zoomPercent) { controller.resetZoom() }
                            .padding(.trailing, 4)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(ParityTheme.separator) }
                .anchorPreference(key: BrowserAddressFieldBounds.self, value: .bounds) { $0 }
            if !controller.blockedPopups.isEmpty || controller.popupsAllowed { blockedPopupsMenu }
            ParityIconButton(systemName: "arrow.right", help: L10n.string("Open")) { controller.submitAddress() }
            .disabled(controller.addressInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if controller.showsVaultKey(for: controller.tab?.currentURL) { vaultKeyButton }
            if onPickElement != nil { pickElementButton }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(ParityTheme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    /// Chrome's address-field key, opening a list as Chrome's "Select password" and 1Password's and Bitwarden's toolbar
    /// buttons do: the site's sign-ins and codes and a search over all of them, filled for the person (design §16).
    private var vaultKeyButton: some View {
        ParityIconButton(systemName: "key", help: L10n.string("Fill a saved sign-in")) {
            if controller.isVaultPickerShown { controller.isVaultPickerShown = false } else { controller.openVaultPicker() }
        }
        .popover(isPresented: $controller.isVaultPickerShown, arrowEdge: .bottom) {
            VaultPickerView(vault: vault, origin: controller.tab?.currentURL.flatMap(VaultSite.origin(of:)),
                            kind: controller.vaultPickerKind,
                            first: controller.vaultItemFromEarlierStep(on: controller.tab?.currentURL),
                            query: $controller.vaultPickerQuery, onPick: controller.fillForPerson,
                            onCopyPassword: controller.copyPasswordForPerson)
        }
    }

    /// DevTools' "Select an element", for the task's next message; lit while the panel picks.
    private var pickElementButton: some View {
        let help = controller.isPickingElement ? L10n.string("Stop selecting (Esc)")
            : L10n.string("Select an element to attach to your message")
        return Button { controller.togglePickingElement() } label: {
            Image(systemName: "cursorarrow.and.square.on.square.dashed")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .foregroundStyle(controller.isPickingElement ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .background { Circle().fill(controller.isPickingElement ? ParityTheme.selectedFill : .clear) }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(!controller.hasTab)
        .help(help)
        .accessibilityLabel(L10n.string("Select an element"))
        .accessibilityHint(help)
        .accessibilityAddTraits(controller.isPickingElement ? .isSelected : [])
    }

    /// Chrome's "Open ‹app›?" for another app's address, as a bar above the page like the permission bubble's:
    /// who asks, Chrome's "Always allow" box where Chrome offers it, Cancel and Open ‹app›.
    private func externalAppBar(_ question: BrowserExternalAppQuestion) -> some View {
        let text = BrowserHostPaneController.externalAppText(question)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(text.title).font(.callout.weight(.semibold))
                Text(text.message).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if question.offersAlwaysAllow {
                    Toggle(text.alwaysAllow, isOn: $controller.alwaysAllowExternalApp)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel")) { controller.answerExternalApp(open: false) }
                .controlSize(.small)
            Button(L10n.format("Open %@", question.app)) { controller.answerExternalApp(open: true) }
                .controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    /// A file chooser the agent's input opened, waiting in its tab: the agent answers it (`browser_file_upload`), or the
    /// person opens it here, rather than the system's panel opening over whatever the person is doing.
    private func fileChooserBar(_ chooser: BrowserFileDialog) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.badge.ellipsis").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(chooser.mode == .save ? L10n.string("The page asks where to save a file")
                                           : L10n.string("The page asks for a file"))
                    .font(.callout.weight(.semibold))
                Text(L10n.string("The agent's action opened it. The agent can answer it, or you can choose."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel")) { controller.cancelFileDialog() }
                .controlSize(.small)
            Button(chooser.mode == .save ? L10n.string("Choose Location…") : L10n.string("Choose File…")) {
                controller.chooseFile()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    /// Chrome's "Pop-ups blocked" in the address field: the pop-ups the page opened without a click, each of
    /// which opens from here.
    private var blockedPopupsMenu: some View {
        Menu {
            BrowserPopupMenuContent(controller: controller)
        } label: {
            Image(systemName: controller.popupsAllowed ? "rectangle.on.rectangle" : "rectangle.on.rectangle.slash")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.string(controller.popupsAllowed ? "Pop-ups are allowed on this site." : "Pop-ups were blocked on this page."))
        .accessibilityLabel(L10n.string(controller.popupsAllowed ? "Pop-ups are allowed on this site." : "Pop-ups were blocked on this page."))
    }

    /// Chrome's save bubble, as a bar above the page: the person just signed in with a password the vault
    /// does not have.
    private func vaultOfferBar(_ offer: BrowserVaultSaveOffer) -> some View {
        BrowserVaultSaveBar(offer: offer, neverSave: controller.neverSaveHere, accept: { choice in
            Task { await controller.acceptVaultOffer(offer, into: choice) }
        }) {
            controller.vaultOffer = nil
        }
    }

    /// The suggestion at a code field that password managers show, as a bar above the page: the site's
    /// item has a two-factor code and the page asks for one. A code with no site yet, offered by its name,
    /// says the site it keeps.
    private func vaultCodeBar(_ offer: BrowserVaultCodeOffer) -> some View {
        vaultBar(systemName: "number") {
            if let site = offer.newSite {
                Text(offer.items.count == 1
                     ? L10n.format("Fill the two-factor code from “%@” and link it to %@?", offer.items[0].name, site)
                     : L10n.format("Fill a two-factor code and link it to %@?", site))
            } else {
                Text(offer.items.count == 1
                     ? L10n.format("Fill the two-factor code from “%@”?", offer.items[0].name)
                     : L10n.format("Fill a two-factor code for %@?", VaultSite.host(of: offer.origin)))
            }
        } actions: {
            Button(L10n.string("Not Now")) { controller.vaultCodeOffer = nil }
                .controlSize(.small)
            // One code fills at once and its arrow opens the key button's list for another; several are listed first.
            if offer.items.count == 1 {
                Menu {
                    Button(L10n.string("Choose Another Code…")) { controller.openVaultPicker(codes: true) }
                } label: {
                    Text(L10n.string("Fill Code"))
                } primaryAction: {
                    controller.fillCodeForPerson(offer.items[0])
                }
                .controlSize(.small)
                .fixedSize()
            } else {
                Menu(L10n.string("Fill Code")) {
                    // Account first, as the key button's list names them.
                    ForEach(offer.items) { item in
                        Button([item.accountTitle, item.accountDetail].filter { !$0.isEmpty }.joined(separator: " · ")) {
                            controller.fillCodeForPerson(item)
                        }
                    }
                    Divider()
                    Button(L10n.string("Choose Another Code…")) { controller.openVaultPicker(codes: true) }
                }
                .controlSize(.small)
                .fixedSize()
            }
        }
    }

    /// An item the person filled from the key button's list on a site it is not saved for (design §16): saving the
    /// site makes it the site's own, offered there from then on and filled there for agents as its use allows.
    private func vaultLinkBar(_ offer: BrowserVaultLinkOffer) -> some View {
        vaultBar(systemName: "key") {
            Text(offer.item.sites.isEmpty
                 ? L10n.format("Save %@ as the site of “%@”?", offer.site, offer.item.name)
                 : L10n.format("Also save %@ in “%@”?", offer.site, offer.item.name))
        } actions: {
            Button(L10n.string("Not Now")) { controller.vaultLinkOffer = nil }
                .controlSize(.small)
            Button(L10n.string("Save")) { Task { await controller.acceptVaultLinkOffer(offer) } }
                .controlSize(.small)
        }
    }

    /// The at-the-field sign-in suggestion password managers show (Chrome's and Safari's dropdown; design §6.1), as
    /// a bar above the page. The person has to click Fill — focus alone fills nothing — and dismiss keeps the bar
    /// off that page until a navigation.
    private func vaultSignInBar(_ offer: BrowserVaultSignInOffer) -> some View {
        let host = VaultSite.host(of: offer.origin)
        return vaultBar(systemName: "person.crop.circle") {
            if offer.items.count == 1 {
                let item = offer.items[0]
                let name = item.username.isEmpty ? item.name : item.username
                Text(offer.step == .password
                     ? L10n.format("Fill the password for “%@” on %@?", name, host)
                     : L10n.format("Sign in as %@ on %@?", name, host))
            } else {
                Text(offer.step == .password
                     ? L10n.format("Fill a password for %@?", host)
                     : L10n.format("Sign in on %@ with a saved account?", host))
            }
        } actions: {
            Button(L10n.string("Not Now")) { controller.dismissSignInOffer() }
                .controlSize(.small)
            if offer.items.count == 1 {
                Button(L10n.string("Fill")) { controller.fillFromSignInOffer(offer.items[0]) }
                    .controlSize(.small)
            } else {
                Menu(L10n.string("Fill")) {
                    ForEach(offer.items) { item in
                        Button([item.accountTitle, item.accountDetail].filter { !$0.isEmpty }.joined(separator: " · ")) {
                            controller.fillFromSignInOffer(item)
                        }
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
        }
    }

    /// The strong password suggestion at a new-password field that Chrome and Safari show, as a bar above the
    /// page. The password is made when the person takes it, so the bar never holds one.
    private func vaultPasswordBar(_ offer: BrowserVaultPasswordOffer) -> some View {
        vaultBar(systemName: "key") {
            Text(L10n.format("Use a strong password for %@? The password manager saves it.", VaultSite.host(of: offer.origin)))
        } actions: {
            Button(L10n.string("Not Now")) { controller.vaultPasswordOffer = nil }
                .controlSize(.small)
            Button(L10n.string("Use Strong Password")) { controller.useStrongPassword() }
                .controlSize(.small)
        }
    }

    /// A site's two-factor setup QR code (or an authenticator app's export) on the page, offered for the
    /// vault, as Safari offers setting up a code from a QR code's image.
    private func vaultBar<Message: View, Actions: View>(systemName: String, @ViewBuilder message: () -> Message,
                                                        @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemName).foregroundStyle(.secondary)
            message()
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            actions()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    private var findBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.string("Find in page"), text: $controller.findText)
                .focused($isFindFocused)
                .textFieldStyle(.plain)
                .onSubmit {
                    // Shift-Return reaches here too if the key press handler below did not see it.
                    controller.find(backward: !MacShortcut.previousFindMatch.isCustomized
                        && NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
                }
                .onMacKeyPress(.previousFindMatch, phases: .down) { press in
                    guard MacShortcut.previousFindMatch.isCustomized || press.modifiers.contains(.shift),
                          !ComposerFieldEditor.hasMarkedText else { return .ignored }
                    controller.find(backward: true)
                    return .handled
                }
                .onChange(of: controller.findText) { _, _ in controller.findTextChanged() }
                .onMacShortcutExit { controller.closeFind() }
            if let result = controller.findResult {
                Text(verbatim: result.matches == 0 ? L10n.string("No results") : "\(result.activeMatch)/\(result.matches)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            BrowserMatchCaseToggle(isOn: controller.findMatchesCase) { controller.toggleFindMatchesCase() }
            ParityIconButton(systemName: "chevron.up", help: L10n.string("Previous")) { controller.find(backward: true) }
            ParityIconButton(systemName: "chevron.down", help: L10n.string("Next")) { controller.find() }
            ParityIconButton(systemName: "xmark", help: L10n.string("Close")) { controller.closeFind() }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(ParityTheme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    private var emptyState: some View {
        BrowserStartPage.empty
    }

    /// The start page over a blank tab: this task's pages and the sites visited most, or the empty state without them.
    @ViewBuilder
    private var startPage: some View {
        let _ = startPageRevision
        let history = controller.client.addressHistory
        let pages = TaskSidePanelTabs.visitedPageTabs(controller.workspace.browserTabs, icons: history,
                                                      limit: BrowserStartPage.pageCount)
        let sites = suggestsPages ? (history?.topSites(limit: BrowserStartPage.siteCount) ?? []).map { page in
            BrowserStartPage.Site(address: page.url, title: BrowserTabTitle.make(pageTitle: page.title, address: page.url),
                                  icon: history?.icon(of: page.url))
        } : []
        BrowserStartPage(pages: pages, sites: sites, onOpen: { controller.openStartPage($0) },
                         onRemovePage: { controller.workspace.browserTabs.removeVisited($0) },
                         onRemoveSite: { address in
                             history?.remove(site: address)
                             startPageRevision += 1
                         })
    }

    private func errorState(title: String, message: String, action: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.orange)
            Text(title)
                .font(.callout.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
            Button(action) { controller.retry() }
                .controlSize(.small)
                .parityPointer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.canvas)
    }

    private var downloadList: some View {
        VStack(spacing: 0) {
            ForEach(controller.downloads, id: \.id) { download in
                HStack(spacing: 8) {
                    Image(systemName: download.state == .completed ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(download.state == .completed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: download.fileName).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: downloadStatus(download)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    switch download.state {
                    case .started, .inProgress:
                        ParityIconButton(systemName: "xmark.circle", help: L10n.string("Cancel")) { controller.cancelDownload(download) }
                    case .completed:
                        ParityIconButton(systemName: "magnifyingglass", help: L10n.string("Show in Finder")) { controller.revealDownload(download) }
                        ParityIconButton(systemName: "xmark", help: L10n.string("Close")) { controller.dismissDownload(download) }
                    case .cancelled, .interrupted:
                        ParityIconButton(systemName: "xmark", help: L10n.string("Close")) { controller.dismissDownload(download) }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
            }
        }
        .background(ParityTheme.canvas)
        .overlay(alignment: .top) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    private func downloadStatus(_ download: BrowserDownload) -> String {
        switch download.state {
        case .started, .inProgress:
            guard download.totalBytes > 0 else {
                return ByteCountFormatter.string(fromByteCount: download.receivedBytes, countStyle: .file)
            }
            return L10n.format("%@ of %@", ByteCountFormatter.string(fromByteCount: download.receivedBytes, countStyle: .file),
                               ByteCountFormatter.string(fromByteCount: download.totalBytes, countStyle: .file))
        case .completed: return L10n.string("Saved to Downloads")
        case .cancelled: return L10n.string("Cancelled")
        case .interrupted: return L10n.string("Download failed")
        }
    }

    private var statusText: String? {
        BrowserHostPaneController.status(isUnresponsive: controller.isUnresponsive, isCrashed: controller.crash != nil,
                                         hasError: controller.errorMessage != nil,
                                         isLoading: controller.isLoading, hasTab: controller.hasTab)
    }
}

struct BrowserHostViewRepresentable: NSViewRepresentable {
    let controller: BrowserHostPaneController

    func makeCoordinator() -> BrowserHostPaneController { controller }

    func makeNSView(context: Context) -> BrowserHostView {
        let view = BrowserHostView(frame: .zero)
        // Attach after the first layout so a new tab starts at the panel's real size.
        DispatchQueue.main.async { controller.attach(view) }
        return view
    }

    func updateNSView(_ nsView: BrowserHostView, context: Context) {}

    static func dismantleNSView(_ nsView: BrowserHostView, coordinator: BrowserHostPaneController) {
        coordinator.detach()
    }
}

/// The panel's bars and the page under them: the bars take the height they need, up to half the room, and scroll past
/// it; the page takes the rest. So no bar lies over the page, and many bars in a short window still leave it half.
struct BrowserPanelBarsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let needed = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        // Whole points, so that the page is drawn on the pixel grid.
        let bars = min(needed.rounded(.up), (bounds.height / 2).rounded(.down))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bars))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + bars),
                          proposal: ProposedViewSize(width: bounds.width, height: bounds.height - bars))
    }
}

/// The save bar above the page (design §8.3, §15, §17), as Chrome's save and update bubbles: save the sign-in, update a
/// saved one (naming its account), or add the username or other fields to one; "Not for This Site", or close it for now.
/// A password sent with no username updates the item the bar names, and the arrow updates another of the site's items
/// or saves a new one, as Chrome's update bubble offers the site's saved usernames.
struct BrowserVaultSaveBar: View {
    let offer: BrowserVaultSaveOffer
    let neverSave: () -> Void
    let accept: (BrowserVaultTarget?) -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key").foregroundStyle(.secondary)
            // An update names the account, which a site with several tells apart (design §17).
            let host = VaultSite.host(of: offer.origin)
            Text(offer.updates == nil
                 ? (offer.username.isEmpty ? L10n.format("Save the password for %@?", host)
                    : L10n.format("Save the password for %@ on %@?", offer.username, host))
                 : offer.addsAccount ? L10n.format("Add %@ to the saved password for %@?", offer.account, host)
                 : L10n.format("Update the saved password of %@ for %@?", offer.account, host))
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(L10n.string("Not for This Site"), action: neverSave)
                .controlSize(.small)
            if offer.updates != nil, !offer.addsAccount, offer.choices.count > 1 {
                Menu {
                    ForEach(offer.choices) { item in
                        Button(item.identity.isEmpty ? item.name : "\(item.name) · \(item.identity)") { accept(.item(item)) }
                    }
                    Divider()
                    Button(L10n.string("New Item")) { accept(.newItem) }
                } label: {
                    Text(L10n.string("Update"))
                } primaryAction: {
                    accept(nil)
                }
                .controlSize(.small)
                .fixedSize()
            } else {
                Button(offer.updates == nil || offer.addsAccount ? L10n.string("Save") : L10n.string("Update")) { accept(nil) }
                    .controlSize(.small)
            }
            ParityIconButton(systemName: "xmark", help: L10n.string("Close"), action: close)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// The bar offering to keep a two-factor setup (design §14): one the page showed, or one the agent's code fill found and
/// asks the person to keep (§20), which says so. Not Now, and Save into the default item, whose arrow chooses another
/// of the site's items or a new one; an authenticator app's export is imported whole.
struct BrowserVaultSetupBar: View {
    let offer: BrowserVaultSetupOffer
    let dismiss: () -> Void
    let accept: (BrowserVaultTarget?) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "qrcode").foregroundStyle(.secondary)
            Text(question)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(L10n.string("Not Now"), action: dismiss)
                .controlSize(.small)
            if offer.isImport {
                Button(L10n.string("Import")) { accept(nil) }
                    .controlSize(.small)
            } else if !offer.choices.isEmpty {
                // Saves into the default target; the arrow chooses another item.
                Menu {
                    ForEach(offer.choices) { item in
                        Button(item.username.isEmpty ? item.name : "\(item.name) · \(item.username)") { accept(.item(item)) }
                    }
                    Divider()
                    Button(L10n.string("New Item")) { accept(.newItem) }
                } label: {
                    Text(L10n.string("Save"))
                } primaryAction: {
                    accept(nil)
                }
                .controlSize(.small)
                .fixedSize()
            } else {
                Button(L10n.string("Save")) { accept(nil) }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private var question: String {
        if offer.isImport {
            return offer.setups.count == 1
                ? L10n.format("Save the two-factor code for “%@”?", offer.setups[0].itemName)
                : L10n.format("Import %lld two-factor codes?", Int64(offer.setups.count))
        }
        let host = VaultSite.host(of: offer.origin)
        let account = offer.setups.first?.account ?? ""
        guard let target = offer.target else {
            if !account.isEmpty {
                return offer.ask == nil ? L10n.format("Save the two-factor code for %@ on %@?", account, host)
                    : L10n.format("Save the two-factor code the agent set up for %@ on %@?", account, host)
            }
            return offer.ask == nil ? L10n.format("Save the two-factor code for %@?", host)
                : L10n.format("Save the two-factor code the agent set up for %@?", host)
        }
        if target.hasOneTimeCode {
            return offer.ask == nil ? L10n.format("Replace the two-factor code in “%@” with this one?", target.name)
                : L10n.format("Replace the two-factor code in “%@” with the one the agent set up?", target.name)
        }
        let targetLabel = target.username.isEmpty ? target.name : "\(target.name) \u{00B7} \(target.username)"
        return offer.ask == nil ? L10n.format("Save the two-factor code for %@ in “%@”?", host, targetLabel)
            : L10n.format("Save the two-factor code the agent set up for %@ in “%@”?", host, targetLabel)
    }
}

/// The bar offering to save an address or a card the person sent (design §18), as Chrome's save bubbles: Save (or
/// Update a saved card), or close it for now.
struct BrowserWalletSaveBar: View {
    let offer: BrowserWalletSaveOffer
    let accept: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: offer.card == nil ? "house" : "creditcard").foregroundStyle(.secondary)
            Text(offer.card.map { offer.updates ? L10n.format("Update the saved card %@?", $0.label)
                                                : L10n.format("Save the card %@?", $0.label) }
                 ?? L10n.format("Save the address %@?", offer.address?.summary ?? ""))
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(offer.updates ? L10n.string("Update") : L10n.string("Save"), action: accept)
                .controlSize(.small)
            ParityIconButton(systemName: "xmark", help: L10n.string("Close"), action: close)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// The bar offering the saved addresses or cards at an empty field of their form (design §18): one is named and fills
/// with Fill; several are a menu. A card asks for Touch ID before it goes in.
struct BrowserWalletFillBar: View {
    let offer: BrowserWalletFillOffer
    let wallet: VaultWallet
    let fillAddress: (VaultAddress) -> Void
    let fillCard: (VaultCard) -> Void
    let dismiss: () -> Void

    var body: some View {
        let entries: [(label: String, fill: () -> Void)] = offer.which == .card
            ? wallet.cards.map { card in (card.label, { fillCard(card) }) }
            : wallet.addresses.map { address in (address.summary, { fillAddress(address) }) }
        HStack(spacing: 10) {
            Image(systemName: offer.which == .card ? "creditcard" : "house").foregroundStyle(.secondary)
            Text(entries.count == 1
                 ? (offer.which == .card ? L10n.format("Fill the card %@?", entries[0].label)
                                         : L10n.format("Fill the address %@?", entries[0].label))
                 : (offer.which == .card ? L10n.string("Fill a saved card?") : L10n.string("Fill a saved address?")))
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(L10n.string("Not Now"), action: dismiss)
                .controlSize(.small)
            if entries.count == 1 {
                Button(L10n.string("Fill"), action: entries[0].fill)
                    .controlSize(.small)
            } else {
                Menu(L10n.string("Fill")) {
                    ForEach(entries.indices, id: \.self) { index in
                        Button(entries[index].label, action: entries[index].fill)
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// Shared by the address-field menu and its offscreen rendering check.
struct BrowserPopupMenuContent: View {
    var controller: BrowserHostPaneController

    var body: some View {
        if !controller.blockedPopupRequests.isEmpty {
            Section(L10n.string("Pop-ups blocked")) {
                ForEach(controller.blockedPopupRequests) { popup in
                    Button(popup.url.isEmpty ? "about:blank" : popup.url) { controller.openBlockedPopup(popup) }
                }
            }
            Divider()
        }
        Button(L10n.string(controller.popupsAllowed
               ? "Stop allowing pop-ups from this site" : "Always allow pop-ups from this site")) {
            controller.setPopupsAllowed(!controller.popupsAllowed)
        }
    }
}

/// Chrome's status bubble: the address of the link under the pointer, at the page's lower left, until the pointer leaves
/// the link. It takes no clicks, so the page under it stays the person's.
struct BrowserStatusBubble: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(ParityTheme.canvas, in: UnevenRoundedRectangle(topTrailingRadius: 5))
            .overlay {
                UnevenRoundedRectangle(topTrailingRadius: 5).stroke(ParityTheme.separator)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The find bar's Match Case, as Safari's: lit while the search tells upper from lower case.
struct BrowserMatchCaseToggle: View {
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text(verbatim: "Aa")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 22)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .background(isOn ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(L10n.string("Match Case"))
        .accessibilityLabel(L10n.string("Match Case"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The page's zoom in the address field while it is not 100%; a click resets it, as Safari's does.
struct BrowserZoomButton: View {
    let percent: Int
    let reset: () -> Void

    var body: some View {
        Button(action: reset) {
            Text(verbatim: "\(percent)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(ParityTheme.canvas, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(L10n.string("Reset zoom to 100%"))
        .accessibilityLabel(L10n.format("Zoom %@", "\(percent)%"))
    }
}
