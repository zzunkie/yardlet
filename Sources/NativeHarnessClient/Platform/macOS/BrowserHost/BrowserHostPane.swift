import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class BrowserHostPaneController {
    let session: UUID
    @ObservationIgnored let workspace: TaskWorkspaceState
    private(set) var key: UUID
    var addressInput = ""
    var isEditingAddress = false
    var preparedVault: VaultCenter?
    @ObservationIgnored var vaultIfPrepared: @MainActor () -> VaultCenter? = { MacAgentToolService.ifPrepared?.vault }
    @ObservationIgnored var vaultOncePrepared: @MainActor () async -> VaultCenter = { await MacAgentToolService.prepared().vault }
    @ObservationIgnored var vaultAdoptionWhenPrepared: Task<Void, Never>?
    @ObservationIgnored private var placedAddress = ""
    @ObservationIgnored private(set) lazy var autocomplete = BrowserAddressAutocomplete(
        history: { MacBrowserHost.shared.addressHistory }, service: MacBrowserHost.shared.searchSuggest)
    @ObservationIgnored private var placedFieldText: String?
    @ObservationIgnored private var selectionBeforeEdit: NSRange?
    private(set) var title = ""
    private(set) var isLoading = false
    private(set) var isBlankPage = true
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var errorAddress: String?
    @ObservationIgnored private var pendingError: (address: String, message: String)?
    private(set) var notice: String?
    private(set) var isUnresponsive = false
    private(set) var crash: BrowserTabCrash?
    private(set) var isAgentDriving = false
    private(set) var isAgentHolding = false
    private(set) var heldPresses = 0
    private(set) var emulation: BrowserViewportEmulation?
    private(set) var handoff: BrowserHandoff?
    private(set) var permissionPrompt: BrowserPermissionPrompt?
    private(set) var externalAppQuestion: BrowserExternalAppQuestion?
    var alwaysAllowExternalApp = false
    private(set) var javaScriptDialog: BrowserJavaScriptDialog?
    var dialogText = ""
    private(set) var dialogTakesKeyboard = false
    private(set) var fileDialog: BrowserFileDialog?
    private(set) var fileDialogByAgent = false
    @ObservationIgnored var fileChooser: any BrowserFileChooserPresenting = BrowserFileChooserPanel()
    private(set) var blockedPopupRequests: [BrowserBlockedPopup] = []
    var blockedPopups: [String] { blockedPopupRequests.map(\.url) }
    private(set) var popupsAllowed = false
    var vaultOffer: BrowserVaultSaveOffer?
    var isVaultFilling = false
    var isMakingPasskey = false
    var vaultDraft: BrowserVaultDraft?
    var loginImport: BrowserLoginImportRequest?
    var vaultCodeOffer: BrowserVaultCodeOffer?
    var vaultSetupOffer: BrowserVaultSetupOffer?
    var vaultPasswordOffer: BrowserVaultPasswordOffer?
    @ObservationIgnored var focusedPasswordPage: String?
    @ObservationIgnored var offeredPasswordPages: Set<String> = []
    var vaultSignInOffer: BrowserVaultSignInOffer?
    @ObservationIgnored var dismissedSignInPages: Set<String> = []
    @ObservationIgnored var madePassword: BrowserVaultMadePassword?
    @ObservationIgnored var signInStep: BrowserVaultSignInStep?
    @ObservationIgnored var signInPageAccount: BrowserVaultPageAccount?
    var walletFillOffer: BrowserWalletFillOffer?
    @ObservationIgnored var dismissedWalletPages: Set<String> = []
    var walletSaveOffer: BrowserWalletSaveOffer?
    @ObservationIgnored var isScanningForCodes = false
    var isVaultPickerShown = false
    var vaultPickerKind: VaultPickerKind?
    var vaultPickerQuery = ""
    var vaultLinkOffer: BrowserVaultLinkOffer?
    @ObservationIgnored var vaultPasteboard: NSPasteboard = .general
    @ObservationIgnored var dismissedSetups: Set<Data> = []
    @ObservationIgnored var vaultWatch: (tab: BrowserTabID, token: UUID)?
    @ObservationIgnored var vaultFillObserver: (any NSObjectProtocol)?
    @ObservationIgnored var vaultIndicatorTask: Task<Void, Never>?
    @ObservationIgnored var passkeyTask: Task<Void, Never>?
    @ObservationIgnored var passkeySignInTask: Task<Void, Never>?
    @ObservationIgnored let passkeySignIn = VaultPersonPasskeySignIn()
    private(set) var isPickingElement = false
    @ObservationIgnored private var picker: BrowserElementPicker?
    @ObservationIgnored var onPickElement: ((BrowserComment) -> Void)?
    var isFindVisible = false
    var findText = ""
    @ObservationIgnored var isPanelControlFocused = false
    var findMatchesCase = false
    private(set) var findResult: BrowserFindResult?
    private(set) var statusText: String?
    private(set) var zoomPercent = 100
    private(set) var hasDevToolsWindow = false
    private(set) var downloads: [BrowserDownload] = []
    @ObservationIgnored private(set) var tab: BrowserTab?
    @ObservationIgnored private var tabsObserver: UUID?
    @ObservationIgnored private var panelFollow: UUID?
    @ObservationIgnored var onNewTab: (() -> Void)?
    @ObservationIgnored var onCloseTab: ((UUID) -> Void)?
    @ObservationIgnored var onShowTab: ((UUID) -> Void)?
    @ObservationIgnored private(set) var accessibility: BrowserAccessibilityBridge?
    @ObservationIgnored private(set) weak var view: BrowserHostView?
    @ObservationIgnored private var isPanelOccluded = false
    @ObservationIgnored private var isPanelParked = false
    @ObservationIgnored private var agentIndicatorTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored var eventObserver: ((BrowserHostEvent) -> Void)?
    @ObservationIgnored var frameObserver: (@Sendable (BrowserFrame, Double) -> Void)? {
        didSet { view?.frameDisplay.setObserver(frameObserver) }
    }
#if DEBUG
    @ObservationIgnored var fileDialogOverride = false
#endif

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

    var showsStartPage: Bool { isBlankPage && errorMessage == nil && crash == nil && !isUnresponsive }

    static func isBlank(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return true }
        return address == "about:blank"
    }

    var favicon: Data? { workspace.browserTabs.tab(key)?.favicon }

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
        view.onKeyboardChange = { [weak self] hasKeyboard in
            guard let self, let tab = self.tab, tab.panel === self else { return }
            self.client.setPanelKeyboard(hasKeyboard, on: tab)
        }
        view.onWindowChange = { [weak self, weak view] in
            guard let self, let view else { return }
            guard let tab = self.tab else {
                if view.window != nil { self.open() }
                return
            }
            self.panelWindowChanged(tab)
            if !self.isPanelParked { self.showFileDialog(of: tab) }
        }
        if tabsObserver == nil {
            tabsObserver = client.addTabsObserver(forSession: session) { [weak self] in self?.tabsChanged() }
        }
        open()
        let follow = UUID()
        panelFollow = follow
        followPanel(follow)
    }

    private func followPanel(_ follow: UUID) {
        guard panelFollow == follow else { return }
        let shown = withObservationTracking {
            BrowserPopOutWindows.shownKey(in: workspace)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followPanel(follow) }
        }
        if let shown { show(shown) }
    }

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

    private func open() {
        guard let view else { return }
        guard view.window != nil else { return tabsChanged() }
        do {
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

    private func tabsChanged() {
        let current = client.tab(key: key, forSession: session)
        let unresponsive = current?.unresponsive != nil
        if unresponsive != isUnresponsive { isUnresponsive = unresponsive }
        if current?.crash != crash { crash = current?.crash }
        guard current !== tab else { return }
        if let tab { release(tab) }
        if let current { adopt(current) } else { view?.clear() }
    }

    func detach() {
        if let tabsObserver { client.removeTabsObserver(tabsObserver, forSession: session) }
        tabsObserver = nil
        panelFollow = nil
        if let tab { release(tab) }
        agentIndicatorTask?.cancel()
    }

    private func release(_ tab: BrowserTab) {
        stopShowing(tab)
        isPanelParked = false
        self.tab = nil
        title = ""
        isLoading = false
        hasDevToolsWindow = false
        permissionPrompt = nil
        externalAppQuestion = nil
        blockedPopupRequests = []
        popupsAllowed = false
    }

    private func stopShowing(_ tab: BrowserTab) {
        statusText = nil
        guard !isPanelParked else { return }
        stopPickingElement()
        javaScriptDialog = nil
        fileDialog = nil
        fileChooser.dismiss()
        let owns = tab.panel === self
        if owns {
            client.setPanelKeyboard(false, on: tab)
            if view?.hasKeyboardFocus == true { tab.send(.focus(tab: tab.id, isFocused: false)) }
            tab.panel = nil
            tab.eventHandler = nil
            tab.onAgentActivity = nil
            tab.onAgentCue = nil
            tab.onEmulationChange = nil
            tab.onHandoffChange = nil
            tab.onVaultSetupAskChange = nil
            tab.onHoldChange = nil
        }
        stopAccessibility(sendingDisable: owns)
        view?.agentCursor?.hide()
        if let view {
            MacBrowserHost.shared.stopShowingFrames(of: tab.id, in: view.frameDisplay)
            MacBrowserHost.shared.panelStopsShowing(tab.id, in: view)
        }
        client.detachPanel(from: tab, occluded: isPanelOccluded)
        showHold(false)
        emulation = nil
        handoff = nil
        releaseVault(tab, owns: owns)
        isPanelOccluded = false
        view?.tabID = nil
        view?.sendCommand = nil
        view?.setEmulation(size: nil, scale: nil)
        view?.setPopup(nil)
    }

    func retry() {
        clearError()
        if let tab, tab.openFailure != nil {
            reopen(tab)
        } else if let tab {
            tab.send(.navigation(tab: tab.id, action: .reload))
        } else {
            view?.clear()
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

    private func present(_ tab: BrowserTab, in view: BrowserHostView) {
        tab.panel = self
        if let failure = tab.openFailure { errorMessage = Self.message(for: failure) }
        title = tab.title
        isLoading = tab.isLoading
        canGoBack = tab.canGoBack
        canGoForward = tab.canGoForward
        zoomPercent = tab.zoomPercent
        hasDevToolsWindow = tab.hasDevToolsWindow
        statusText = nil
        permissionPrompt = tab.permissionPrompt
        externalAppQuestion = tab.externalAppQuestion
        blockedPopupRequests = tab.blockedPopupRequests
        popupsAllowed = tab.popupsAllowed
        tab.eventHandler = { [weak self] event in self?.handle(event) }
        tab.onAgentActivity = { [weak self] in self?.agentUsedBrowser() }
        tab.onAgentCue = { [weak self, weak tab] cue in
            guard let self, let tab, self.tab === tab else { return }
            self.view?.showAgentCue(cue, zoom: Double(self.zoomPercent) / 100)
        }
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
        isPanelOccluded = view.isOccluded
        client.attachPanel(to: tab, occluded: isPanelOccluded)
        if view.hasKeyboardFocus { tab.send(.focus(tab: tab.id, isFocused: true)) }
        startAccessibility(tab: tab, view: view)
        MacBrowserHost.shared.panelShows(tab.id, in: view)
        view.resendViewport()
        client.setPanelKeyboard(view.hasKeyboardFocus && view.window?.isKeyWindow == true, on: tab)
        showAddress(tab.currentURL ?? workspace.browserTabs.tab(key)?.address ?? "")
        isBlankPage = Self.isBlank(tab.currentURL ?? workspace.browserTabs.tab(key)?.address)
        showJavaScriptDialog(tab.javaScriptDialog)
        showFileDialog(of: tab)
    }

    private func showEmulation(of tab: BrowserTab) {
        emulation = tab.emulation
        view?.setEmulation(size: tab.emulation.map { CGSize(width: $0.width, height: $0.height) },
                           scale: tab.emulation?.mobile == true ? 2 : nil)
    }

    func setViewport(_ preset: BrowserViewportEmulation.Preset?) {
        guard let tab else { return }
        Task { try? await tab.emulate(preset.map { BrowserViewportEmulation($0, owner: .person) }) }
    }

    private func showHandoff(of tab: BrowserTab) {
        handoff = tab.handoff?.answer == nil ? tab.handoff : nil
    }

    func answerHandoff(_ answer: BrowserHandoff.Answer) {
        guard let tab, let handoff = tab.handoff else { return }
        tab.answerHandoff(answer)
        MacAgentToolService.shared.broker.handoffs?.handoffEnded(notice: BrowserAgentTools.handoffNotice(handoff.id))
    }

    static func isPageInput(_ command: BrowserHostCommand) -> Bool {
        switch command {
        case .mouse, .wheel, .key, .composition, .drag, .contextMenuResult: true
        case .edit(_, let action): action != .copy
        default: false
        }
    }

    private func heldInput(_ command: BrowserHostCommand) {
        if case .mouse(_, let input) = command, input.kind == .down { heldPresses &+= 1 }
    }

    private func showHold(_ held: Bool) {
        if isAgentHolding != held { isAgentHolding = held }
        view?.isInputHeld = held
        if !held, heldPresses != 0 { heldPresses = 0 }
    }

    func takeControl() {
        guard let tab, tab.isAgentHolding else { return }
        tab.takeControl()
        if let view { view.window?.makeFirstResponder(view) }
    }

    static func status(isUnresponsive: Bool, isCrashed: Bool = false, hasError: Bool, isLoading: Bool,
                       hasTab: Bool) -> String? {
        if isUnresponsive { return L10n.string("Not responding") }
        if isCrashed { return L10n.string("Crashed") }
        if hasError { return L10n.string("Unavailable") }
        if isLoading { return L10n.string("Loading") }
        return hasTab ? L10n.string("Ready") : nil
    }

    func waitForUnresponsivePage() {
        guard let tab else { return }
        client.waitForPage(tab)
    }

    func reloadUnresponsivePage() {
        guard let tab else { return }
        reopen(tab)
    }

    private func reopen(_ tab: BrowserTab, at url: String? = nil) {
        let address = url ?? tab.lastPageURL ?? workspace.browserTabs.tab(key)?.address ?? "about:blank"
        do {
            try client.replace(tab, url: address.isEmpty ? "about:blank" : address)
        } catch {
            errorMessage = L10n.format("Chromium could not start: %@", error.localizedDescription)
        }
    }

    private var browserKeys: [UUID] { TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels) }

    func showAdjacentTab(_ offset: Int) {
        let keys = browserKeys
        guard keys.count > 1, let index = keys.firstIndex(of: key) else { return }
        onShowTab?(keys[(index + offset + keys.count) % keys.count])
    }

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

    private func panelOcclusionChanged(_ occluded: Bool) {
        guard let tab, occluded != isPanelOccluded else { return }
        isPanelOccluded = occluded
        if !isPanelParked { client.setPanelOccluded(occluded, on: tab) }
        MacBrowserHost.shared.chromiumWindows.present()
        if !occluded { showFileDialog(of: tab) }
    }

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

    func submitAddress() {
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
                workspace.browserTabs.setAddress(url, for: key)
                open()
            }
            if let view { view.window?.makeFirstResponder(view) }
        } catch {
            showNotice(Self.message(for: error))
        }
    }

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

    func addressSelectionChanged(in textView: Any?) {
        guard let editor = addressEditor, (textView as AnyObject?) === editor, editor.string == addressInput else { return }
        selectionBeforeEdit = editor.selectedRange()
    }

    func addressFocusChanged(_ focused: Bool) {
        isEditingAddress = focused
        selectionBeforeEdit = nil
        if !focused { autocomplete.close() }
    }

    func moveSuggestion(by offset: Int) -> Bool {
        guard autocomplete.isOpen, addressEditor?.hasMarkedText() != true else { return false }
        autocomplete.move(by: offset)
        showSelectedSuggestion()
        return true
    }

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

    @discardableResult
    func removeSuggestion(at index: Int? = nil) -> Bool {
        guard autocomplete.isOpen else { return false }
        if let index { autocomplete.select(index) }
        guard autocomplete.removeSelected() else { return false }
        if autocomplete.isOpen { showSelectedSuggestion() } else { setFieldText(autocomplete.typed, selecting: nil) }
        return true
    }

    func openSuggestion(at index: Int) {
        autocomplete.select(index)
        submitAddress()
    }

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

    func toggleDevTools() {
        guard let tab else { return }
        if tab.hasDevToolsWindow { closeDevTools() } else { openDevTools(inspecting: nil) }
    }

    func openDevTools(inspecting point: BrowserPoint?) {
        guard let tab, tab.openFailure == nil, tab.pendingAddress == nil else { return }
        let over = view?.window.map { window in
            BrowserRect(x: window.frame.minX, y: window.frame.minY, width: window.frame.width, height: window.frame.height)
        }
        tab.send(.showDevTools(tab: tab.id, inspect: point, over: over))
    }

    func closeDevTools() {
        guard let tab else { return }
        tab.send(.closeDevTools(tab: tab.id))
    }

    func printPage() {
        guard let tab else { return }
        tab.notePersonInput()
        tab.send(.print(tab: tab.id))
    }

    func resetZoom() {
        guard let tab else { return }
        tab.send(.zoom(tab: tab.id, action: .reset))
    }

    func openExternally() {
        guard let url = BrowserTabMenuActions.externalURL(tab?.currentURL ?? workspace.browserTabs.tab(key)?.address) else { return }
        OutsideBrowser.open(url)
    }

    static let statusTextLength = 2048

    static func statusText(_ text: String?, carriesFilledValue: (String) -> Bool) -> String? {
        guard let text, !text.isEmpty, !carriesFilledValue(text) else { return nil }
        return String(text.prefix(statusTextLength))
    }

    func pageMenuItems(for menu: BrowserContextMenu) -> BrowserPanelMenuItems {
        var items = BrowserPanelMenuItems()
        for action in BrowserPageMenuAction.actions(for: menu, pageURL: tab?.currentURL) {
            let item = BrowserPanelMenuItem(action.title) { [weak self] in self?.perform(action) }
            if case .searchWeb = action { items.following.append(item) } else { items.leading.append(item) }
        }
        return items
    }

    private func perform(_ action: BrowserPageMenuAction) {
        guard let tab, action.mayRun(from: tab.currentURL) else { return }
        guard !client.carriesFilledValue(action.value) else {
            return showNotice(L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        }
        tab.notePersonInput()
        switch action {
        case .openLinkInNewTab(let url), .openImageInNewTab(let url):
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
        case .devTools: toggleDevTools()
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

    private func picked(_ node: Int64, on tab: BrowserTab, by picker: BrowserElementPicker) {
        guard self.picker === picker else { return }
        self.picker = nil
        isPickingElement = false
        Task { @MainActor [weak self] in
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

    func find(backward: Bool = false) {
        guard let tab, !findText.isEmpty else { return }
        tab.send(.find(tab: tab.id, text: findText, forward: !backward, matchCase: findMatchesCase, findNext: findResult != nil))
    }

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

    func cancelDownload(_ download: BrowserDownload) {
        tab?.send(.cancelDownload(tab: tab?.id ?? 0, download: download.id))
    }

    func dismissDownload(_ download: BrowserDownload) {
        downloads.removeAll { $0.id == download.id }
    }

    func revealDownload(_ download: BrowserDownload) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: download.path)])
    }

    private func handle(_ event: BrowserHostEvent) {
        switch event {
        case .devToolsWindow(_, let isOpen):
            hasDevToolsWindow = isOpen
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
                clearError()
            }
        case .title(_, let title):
            self.title = title
        case .loading(_, let isLoading, let canGoBack, let canGoForward):
            self.isLoading = isLoading
            self.canGoBack = canGoBack
            self.canGoForward = canGoForward
            if !isLoading, let url = tab?.currentURL { isBlankPage = Self.isBlank(url) }
            if isLoading {
                pendingError = nil
            } else if let pending = pendingError {
                pendingError = nil
                showNotice(L10n.format("Could not open %@.", Self.shortAddress(pending.address)))
            }
        case .loadError(_, let url, let code, let message) where code != -3 && !Self.isCertificateError(code):
            let text = "\(message) (\(code))\n\(url)"
            if BrowserURLPolicy.sameAddress(tab?.currentURL, url) {
                showError(text, at: url)
            } else if isLoading {
                pendingError = (url, text)
            }
        case .loadEnd(_, let url, let status):
            if status == 0, let pending = pendingError, BrowserURLPolicy.sameAddress(url, pending.address) {
                pendingError = nil
                showError(pending.message, at: url)
            } else if status > 0 || (errorAddress.map { !BrowserURLPolicy.sameAddress(url, $0) } ?? false && !url.hasPrefix("chrome-error:")) {
                clearError()
            }
        case .navigationBlocked(_, let url):
            showNotice(L10n.format("Blocked %@: only http, https, file, about and data addresses open here.", url))
        case .filledValueBlocked:
            showNotice(L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        case .pageCrashed:
            statusText = nil
            blockedPopupRequests = []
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

    static func shortAddress(_ address: String) -> String {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty else { return address }
        return host
    }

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

    func showVaultNotice(_ text: String, for duration: Duration = .seconds(6)) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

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

    func answerPermission(_ result: BrowserPermissionResult) {
        tab?.answerPermission(result)
        permissionPrompt = nil
    }

    func answerExternalApp(open: Bool) {
        tab?.answerExternalApp(open: open, alwaysAllow: alwaysAllowExternalApp)
        externalAppQuestion = nil
        alwaysAllowExternalApp = false
    }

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

    static func externalAppText(_ question: BrowserExternalAppQuestion) -> (title: String, message: String, alwaysAllow: String) {
        let site = URL(string: question.origin).map { url in
            (url.scheme == "https" ? "" : (url.scheme ?? "") + "://") + (url.host() ?? question.origin) + (url.port.map { ":\($0)" } ?? "")
        } ?? question.origin
        return (L10n.format("Open %@?", question.app),
                question.origin.isEmpty ? L10n.string("A website wants to open this application.")
                    : L10n.format("%@ wants to open this application.", question.origin),
                L10n.format("Always allow %@ to open links of this type in the associated app", site))
    }

    static func isCertificateError(_ code: Int) -> Bool {
        (code <= -200 && code > -220) || code == -150
    }

    private func showJavaScriptDialog(_ dialog: BrowserJavaScriptDialog?) {
        guard dialog != javaScriptDialog else { return }
        javaScriptDialog = dialog
        dialogText = dialog?.defaultPrompt ?? ""
        dialogTakesKeyboard = dialog != nil && view?.hasKeyboardFocus == true
    }

    func answerJavaScriptDialog(accept: Bool) {
        guard let tab, let dialog = javaScriptDialog else { return }
        let hadKeyboard = dialogTakesKeyboard
        tab.send(.javaScriptDialogResult(tab: tab.id, dialog: dialog.id, accepted: accept,
                                         text: dialog.kind == .prompt ? dialogText : nil))
        showJavaScriptDialog(tab.javaScriptDialog)
        if hadKeyboard, let view { view.window?.makeFirstResponder(view) }
    }

    static func dialogTitle(_ dialog: BrowserJavaScriptDialog) -> String {
        if dialog.kind == .beforeUnload {
            return dialog.isReload ? L10n.string("Reload site?") : L10n.string("Leave site?")
        }
        let host = URL(string: dialog.origin)?.host() ?? ""
        return host.isEmpty ? L10n.string("This page says") : L10n.format("%@ says", host)
    }

    private func showFileDialog(of tab: BrowserTab) {
        if fileDialog != tab.fileDialog { fileDialog = tab.fileDialog }
        if fileDialogByAgent != tab.fileDialogByAgent { fileDialogByAgent = tab.fileDialogByAgent }
        guard let dialog = tab.fileDialog else { return fileChooser.dismiss() }
        if fileChooser.presented != dialog.id, !tab.fileDialogByAgent { chooseFile() }
    }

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

    func cancelFileDialog() {
        guard let tab, let dialog = tab.fileDialog else { return }
        tab.send(.fileDialogResult(tab: tab.id, dialog: dialog.id, paths: nil))
    }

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

struct BrowserHostPane: View {
    let workspaceURL: URL
    let onNewTab: () -> Void
    let onCloseTab: (UUID) -> Void
    let onShowTab: (UUID) -> Void
    let onPickElement: ((BrowserComment) -> Void)?
    let onPopOut: ((BrowserPopOutStyle) -> Void)?
    let onDock: (() -> Void)?
    @State private var controller: BrowserHostPaneController
    @FocusState private var isAddressFocused: Bool
    @FocusState private var isFindFocused: Bool
    @AppStorage(BrowserPageSuggestionPreference.key) private var suggestsPages = true
    @Environment(\.openSettings) private var openSettings
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletColorTheme) private var colorTheme
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var startPageRevision = 0
    @State private var isCreatingProfile = false

    init(session: UUID, key: UUID, workspace: TaskWorkspaceState, client: BrowserHostClient, workspaceURL: URL,
         onNewTab: @escaping () -> Void, onCloseTab: @escaping (UUID) -> Void, onShowTab: @escaping (UUID) -> Void,
         onPickElement: ((BrowserComment) -> Void)? = nil, onPopOut: ((BrowserPopOutStyle) -> Void)? = nil,
         onDock: (() -> Void)? = nil) {
        self.workspaceURL = workspaceURL
        self.onPopOut = onPopOut
        self.onDock = onDock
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
                showsPanelControls: onDock == nil,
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
                if let profiles = controller.taskProfiles, BrowserProfilePill.isShown(profiles, session: controller.session) {
                    BrowserProfilePill(profiles: profiles, session: controller.session,
                                       choose: { controller.chooseProfile($0) }, newProfile: { isCreatingProfile = true })
                }
                if controller.hasTab {
                    settingsMenu
                    ParityIconButton(systemName: "arrow.up.forward.app", help: L10n.string("Open externally")) {
                        controller.openExternally()
                    }
                }
                if let onDock {
                    ParityIconButton(systemName: "rectangle.righthalf.inset.filled", help: L10n.string("Dock Back into Panel"),
                                     action: onDock)
                } else if onPopOut != nil {
                    ParityIconButton(systemName: "macwindow.on.rectangle", help: L10n.string("Open in Separate Window"),
                                     action: popOut)
                }
            }
            toolbar
            if controller.isFindVisible { findBar }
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
                        if let offer = controller.walletFillOffer, let vault = controller.preparedVault {
                            BrowserObservedVault(vault: vault) { vault in
                                BrowserWalletFillBar(offer: offer, wallet: vault.wallet, fillAddress: controller.fillWallet(address:),
                                                     fillCard: controller.fillWallet(card:), dismiss: controller.dismissWalletFillOffer)
                            }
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
            if let vault = controller.preparedVault {
                VaultItemSheet(vault: vault, item: nil, draftSites: draft.sites, draftUsername: draft.username) {
                    controller.vaultDraft = nil
                }
            }
        }
        .sheet(isPresented: $isCreatingProfile) {
            BrowserProfileNameSheet(title: L10n.string("New Browser Profile"), action: L10n.string("Create"), showsPasskeys: true,
                                    onSave: { name, passkeys in
                                        controller.createProfile(name: name, passkeys: passkeys)
                                        isCreatingProfile = false
                                    }, onCancel: { isCreatingProfile = false })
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

    private func popOut() {
        onPopOut?(BrowserPopOutStyle(interfaceScale: interfaceScale, colorTheme: colorTheme, codeFont: codeFont,
                                     dynamicTypeSize: dynamicTypeSize, openSettings: openSettings))
    }

    private var settingsMenu: some View {
        ParityHeaderMenu(systemName: "ellipsis", help: L10n.string("Browser settings")) {
            Button(controller.hasDevToolsWindow ? L10n.string("Close Developer Tools") : L10n.string("Open Developer Tools")) {
                controller.toggleDevTools()
            }
            if let onDock {
                Button(L10n.string("Dock Back into Panel"), action: onDock)
            } else if onPopOut != nil {
                Button(L10n.string("Open in Separate Window"), action: popOut)
            }
            Divider()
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
            if let profiles = controller.taskProfiles, !BrowserProfilePill.isShown(profiles, session: controller.session) {
                Menu(L10n.string("Profile")) {
                    BrowserProfileMenuContent(profiles: profiles, session: controller.session,
                                              choose: { controller.chooseProfile($0) }, newProfile: { isCreatingProfile = true })
                }
            }
            Divider()
            Button(L10n.string("Import from Another Browser…")) { controller.startLoginImport() }
            if let openSettings {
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

    private func handoffBar(_ handoff: BrowserHandoff) -> some View {
        BrowserHandoffBar(reason: handoff.reason, decline: { controller.answerHandoff(.declined) },
                          done: { controller.answerHandoff(.done) })
    }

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
                    controller.addressTextChanged(from: previous, to: text)
                }))
                .focused($isAddressFocused)
                .textFieldStyle(.plain)
                .font(.callout.monospaced())
                .onSubmit { controller.submitAddress() }
                .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                    controller.addressSelectionChanged(in: note.object)
                }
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
            if let vault = controller.preparedVault {
                BrowserObservedVault(vault: vault) { vault in
                    if controller.showsVaultKey(for: controller.tab?.currentURL, in: vault) { vaultKeyButton(vault) }
                }
            }
            if onPickElement != nil { pickElementButton }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(ParityTheme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .task { await controller.prepareVault() }
    }

    private func vaultKeyButton(_ vault: VaultCenter) -> some View {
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

    private func vaultOfferBar(_ offer: BrowserVaultSaveOffer) -> some View {
        BrowserVaultSaveBar(offer: offer, neverSave: controller.neverSaveHere, accept: { choice in
            Task { await controller.acceptVaultOffer(offer, into: choice) }
        }) {
            controller.vaultOffer = nil
        }
    }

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
        DispatchQueue.main.async { controller.attach(view) }
        return view
    }

    func updateNSView(_ nsView: BrowserHostView, context: Context) {}

    static func dismantleNSView(_ nsView: BrowserHostView, coordinator: BrowserHostPaneController) {
        coordinator.detach()
    }
}

struct BrowserPanelBarsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let needed = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let bars = min(needed.rounded(.up), (bounds.height / 2).rounded(.down))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bars))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + bars),
                          proposal: ProposedViewSize(width: bounds.width, height: bounds.height - bars))
    }
}

struct BrowserVaultSaveBar: View {
    let offer: BrowserVaultSaveOffer
    let neverSave: () -> Void
    let accept: (BrowserVaultTarget?) -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key").foregroundStyle(.secondary)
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
        let targetLabel = target.username.isEmpty ? target.name : "\(target.name) \u{00B7} \(target.username)"
        if target.hasOneTimeCode {
            return offer.ask == nil ? L10n.format("Replace the two-factor code in “%@” with this one?", targetLabel)
                : L10n.format("Replace the two-factor code in “%@” with the one the agent set up?", targetLabel)
        }
        return offer.ask == nil ? L10n.format("Save the two-factor code for %@ in “%@”?", host, targetLabel)
            : L10n.format("Save the two-factor code the agent set up for %@ in “%@”?", host, targetLabel)
    }
}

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

private struct BrowserObservedVault<Content: View>: View {
    @ObservedObject var vault: VaultCenter
    @ViewBuilder let content: (VaultCenter) -> Content

    var body: some View { content(vault) }
}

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
