import Foundation
import Observation
import UWP
import WindowsFoundation
import WinUI

@MainActor
final class BrowserPanel {
    private struct Reference { weak var panel: BrowserPanel? }

    private static var all: [Reference] = []

    private enum Cover: Equatable {
        case elsewhere
        case start(pages: [WorkSurfaceTab], sites: [BrowserStartPageView.Site])
        case failure(title: String, message: String, action: String, unsafeSite: String? = nil)
        case noRuntime
    }

    private struct Bars: Equatable {
        var isUnresponsive = false
        var permission: BrowserPermissionPrompt?
        var app: BrowserExternalAppQuestion?
        var chooser: BrowserFileDialog?
        var handoff: BrowserHandoff?
        var notice: String?

        var questions: Bars {
            var questions = self
            questions.notice = nil
            return questions
        }
    }

    enum Place { case panel, window }

    let view = Grid()
    let place: Place
    var moveOut: (@MainActor () -> Void)? {
        didSet { if place == .panel { head.openWindow = moveOut } }
    }
    var onState: @MainActor (_ words: String?, _ isAlert: Bool) -> Void = { _, _ in }
    var headerActions: [FrameworkElement] { place == .panel ? [head.view] : [] }
    private let session: UUID
    private let workspace: TaskWorkspaceState
    private let client: BrowserHostClient
    private let log: QAEventLog
    private let strip: SidePanelStrip?
    private let head = BrowserPanelHead()
    private let address = BrowserAddressField()
    private let toolbar = Grid()
    private let back = BrowserPanelParts.tool("\u{E76B}", L10n.string("Back"))
    private let forward = BrowserPanelParts.tool("\u{E76C}", L10n.string("Forward"))
    private let reload = BrowserPanelParts.tool("\u{E72C}", L10n.string("Reload"))
    private let popups = BrowserPanelParts.tool("\u{E78B}", L10n.string("Pop-ups were blocked on this page."))
    private let submit = BrowserPanelParts.tool("\u{E72A}", L10n.string("Open"))
    private let pick = BrowserPanelParts.tool("\u{E8B0}", L10n.string("Select an element"))
    private let pickFill = Border()
    private let zoom = Button()
    private let zoomText = ConversationStyle.steady(ComposerParts.label("", size: 11, color: WindowsTheme.text, weight: 400))
    private let findRow = BrowserFindRow()
    private let barStack = StackPanel()
    private let barScroller = ScrollViewer()
    private let passwords: BrowserPanelVault?
    private let wallet: WebPageWallet?
    private let page = Grid()
    private let stage = Grid()
    private let cover = Border()
    private let hold = BrowserAgentHold()
    private let pointer = BrowserAgentPointer()
    private let bubble = Border()
    private let bubbleText = MiddleLabel(size: 11.5, offersWhole: false)
    private let dialogCard = BrowserDialogCard()
    private let signInCard = BrowserSignInCard()
    private let downloads = BrowserDownloadList()
    private var key: UUID?
    private var tab: BrowserTab?
    private var tabsObserver: UUID?
    private var downloadsObserver: UUID?
    private var reads = 0
    private var scaleReads = 0
    private var isStopped = false
    private var isCovered = false
    private var rootWatch: (root: XamlRoot, watch: EventCleanup)?
    private var focusWatch: (content: UIElement, watch: EventCleanup)?
    private var isPageElsewhere = false
    private var errorMessage: String?
    private var errorAddress: String?
    private var pendingError: (address: String, message: String)?
    private var isNewBlankPage = false
    private var isBlankPage = true
    private var notice: String?
    private var noticeTask: Task<Void, Never>?
    private var alwaysAllowsApp = false
    private var statusText: String?
    private var findResult: BrowserFindResult? {
        didSet { if findResult != oldValue { findRow.show(findResult) } }
    }
    private var drawnBars = Bars()
    private var barPlace = NewPlace()
    private var drawnCover: Cover?
    private var drawnDialog: BrowserJavaScriptDialog?
    private var drawnSignIn: WebPageSignIn?
    private var drawnState: String?
    private var drawnStage: WebPageStage?
    private var picker: BrowserElementPicker?
    private lazy var pageOffers = BrowserPageOffers(client: client) { [weak self] in self?.showNotice($0) } importSignIns: {
        [weak self] in self?.startLoginImport()
    }
    private let attach: (@MainActor (BrowserComment) -> Void)?
    var windowHandle: @MainActor () -> UInt64 = { 0 }
    var isInFront: @MainActor () -> Bool = { true }
    var isResting = false {
        didSet {
            guard isResting != oldValue, !isStopped else { return }
            if isResting { rest() } else { comeBack() }
        }
    }
    private(set) var hasPageKeyboard = false
    private(set) var hasControlKeyboard = false
    private var isKeyboardElsewhere = false
    private static var presentedChoosers: [BrowserTabID: Int] = [:]
    private static let chooserPause: Duration = .milliseconds(300)
    private var pageHere: BrowserTab? { isPageElsewhere ? nil : tab }

    init(session: UUID, workspace: TaskWorkspaceState, client: BrowserHostClient, log: QAEventLog, place: Place = .panel,
         attach: (@MainActor (BrowserComment) -> Void)?, onClose: (@MainActor () -> Void)? = nil) {
        self.place = place
        self.attach = attach
        self.session = session
        self.workspace = workspace
        self.client = client
        self.log = log
        passwords = WindowsAgentToolService.shared.vault.map { [view] in
            BrowserPanelVault(session: session, vault: $0, owner: view, log: log)
        }
        wallet = WindowsAgentToolService.shared.vault.map {
            WebPageWallet(vault: $0, broker: WindowsAgentToolService.shared.broker, log: log)
        }
        strip = onClose.map { _ in SidePanelStrip(.browserWindow) }
        if let onClose { strip?.closePanel = onClose }
        layOut()
        connect()
        tabsObserver = client.addTabsObserver(forSession: session) { [weak self] in self?.tabsChanged() }
        downloadsObserver = client.addDownloadObserver(forSession: session) { [weak self] tab, download in
            self?.record(download, of: tab)
        }
        followScale()
        TextScale.shared.follow(self) { [weak self] in self?.fitStage() }
        Self.all = Self.all.filter { $0.panel != nil } + [Reference(panel: self)]
    }

    func start() {
        follow()
    }

    func takeKeyboard() {
        follow()
        isNewBlankPage = false
        if isBlankPage { address.focus() } else { focusShown() }
    }

    func focusAddress() {
        follow()
        isNewBlankPage = false
        address.focus()
    }

    func takeNewAddress() {
        follow()
        guard isNewBlankPage, let key else { return }
        isNewBlankPage = false
        Task { [weak self] in
            guard let self, !self.isStopped, self.key == key else { return }
            self.address.focus()
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        if let tabsObserver { client.removeTabsObserver(tabsObserver, forSession: session) }
        tabsObserver = nil
        if let downloadsObserver { client.removeDownloadObserver(downloadsObserver, forSession: session) }
        downloadsObserver = nil
        noticeTask?.cancel()
        leaveRoot()
        if let tab { release(tab) }
        passwords?.stop()
        if WebPageKeys.panel === self { WebPageKeys.panel = nil }
        Self.all.removeAll { $0.panel === self }
    }

    private func rest() {
        if let tab { release(tab) }
    }

    private func comeBack() {
        follow()
        if tab == nil { open() }
    }

    func takePage() {
        guard !isStopped, !isResting, let tab, tab.panel !== self else { return }
        take(tab)
        passwords?.adopt(tab)
        wallet?.adopt(tab)
        clearError()
        showLoadError(of: tab)
        showPage(of: tab)
        if let url = tab.currentURL {
            address.show(url)
            isBlankPage = BrowserTabAddress.isBlank(url)
        }
        draw()
    }

    private func losePage(of tab: BrowserTab) {
        guard !isStopped, self.tab === tab else { return }
        isPageElsewhere = true
        stopPicking()
        passwords?.leave(tab, owns: false)
        hold.show(false)
        pointer.hide()
        if hasPageKeyboard { client.setPanelKeyboard(false, on: tab) }
        hasPageKeyboard = false
        draw()
    }

    private func followRoot() {
        leaveRoot()
        guard !isStopped, let root = view.xamlRoot else { return }
        let watch = root.changed.addHandler { [weak self] root, _ in
            if let root { self?.setCovered(!root.isHostVisible) }
        }
        rootWatch = (root, watch)
        setCovered(!root.isHostVisible)
        guard let content = root.content else { return }
        let focus = content.gotFocus.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.isKeyboardElsewhere = !self.hasControlKeyboard
        }
        focusWatch = (content, focus)
    }

    private func leaveRoot() {
        rootWatch?.watch.dispose()
        rootWatch = nil
        focusWatch?.watch.dispose()
        focusWatch = nil
    }

    private func setCovered(_ covered: Bool) {
        guard !isStopped, covered != isCovered else { return }
        isCovered = covered
        log.write("browser: the window is \(covered ? "hidden" : "shown")")
        if let tab {
            client.setPanelOccluded(covered, on: tab)
            if tab.panel === self {
                if covered { parkIfWatched(tab) } else { showPage(of: tab) }
            }
        }
        if !covered { draw() }
    }

    private func follow() {
        guard !isStopped else { return }
        reads += 1
        let read = reads
        let (shown, items) = withObservationTracking {
            _ = profiles.map { ($0.choice(for: session), $0.namedProfiles) }
            return (shownKey, stripItems())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        strip?.show(items)
        if let shown, shown != key { show(shown) }
        draw()
    }

    private var shownKey: UUID? {
        let shown = TaskSurfaceNavigationProjection.browserKey(inTab: workspace.panels.trailingSurfaceID)
        guard shown == nil, place == .window else { return shown }
        return TaskSurfaceNavigationProjection.browserKey(
            inTab: TaskSurfaceNavigationProjection.latestBrowserTab(in: workspace.panels))
    }

    private func stripItems() -> [SidePanelStrip.Item] {
        guard strip != nil else { return [] }
        let shown = shownKey
        return keys.compactMap {
            BrowserTabCommands.item(TaskSurfaceNavigationProjection.browserTabID($0), isShown: $0 == shown, in: workspace)
        }
    }

    private func show(_ key: UUID) {
        self.key = key
        isNewBlankPage = false
        closeFind(focusingPage: false)
        if let tab { release(tab) }
        clearError()
        let saved = workspace.browserTabs.tab(key)?.address ?? ""
        address.place(saved)
        isBlankPage = BrowserTabAddress.isBlank(saved)
        open()
    }

    private var viewport: BrowserViewport {
        guard page.actualWidth > 0, page.actualHeight > 0 else { return .offscreenDefault }
        let text = TextScale.shared.value.factor, scale = InterfaceScale.shared.value / text
        return BrowserViewport(width: (page.actualWidth * scale).rounded(.up),
                               height: (page.actualHeight * scale).rounded(.up),
                               scale: DisplayScale.atLeastOne(Double(page.xamlRoot?.rasterizationScale ?? 1)) * text)
    }

    private func open() {
        guard let key, !isResting else { return }
        do {
            let existed = client.tab(key: key, forSession: session) != nil
            let opened = try workspace.openBrowserEngineTab(key, viewport: viewport)
            if !existed, let opened, opened.lastPageURL == nil, isBlankPage {
                isNewBlankPage = true
            }
        } catch is BrowserTabLimitError {
            errorMessage = L10n.string("Tab limit reached. Close a tab to open a new one.")
        } catch {
            errorMessage = L10n.format("The browser could not start: %@", error.localizedDescription)
        }
        tabsChanged()
    }

    private func tabsChanged() {
        guard !isStopped else { return }
        downloads.endRunning(outside: Set(client.tabs(forSession: session).map(\.id)))
        guard let key, !isResting else { return }
        let current = client.tab(key: key, forSession: session)
        if current !== tab {
            if let tab { release(tab) }
            if let current { adopt(current) }
        }
        strip?.show(stripItems())
        draw()
    }

    private func adopt(_ tab: BrowserTab) {
        self.tab = tab
        clearError()
        showLoadError(of: tab)
        findResult = nil
        alwaysAllowsApp = false
        let takes = tab.panel == nil || isInFront()
        if takes { take(tab) } else { isPageElsewhere = true }
        client.attachPanel(to: tab, occluded: isCovered)
        head.agent.follow(tab)
        if takes {
            passwords?.adopt(tab)
            wallet?.adopt(tab)
            showPage(of: tab)
        }
        let shown = tab.currentURL ?? key.flatMap { workspace.browserTabs.tab($0)?.address } ?? ""
        address.show(shown)
        isBlankPage = BrowserTabAddress.isBlank(shown)
        log.write("browser: showing tab \(tab.id)")
    }

    private func take(_ tab: BrowserTab) {
        let former = tab.panel as? BrowserPanel
        tab.panel = self
        isPageElsewhere = false
        if let former, former !== self, former.place == place { former.losePage(of: tab) }
        if let failure = tab.openFailure { errorMessage = BrowserPanelText.message(for: failure) }
        tab.eventHandler = { [weak self, weak tab] event in
            guard let self, let tab, self.tab === tab else { return }
            self.handle(event)
            self.draw()
        }
        tab.onHandoffChange = { [weak self] in self?.draw() }
        tab.onEmulationChange = { [weak self] in self?.fitStage() }
        fitStage()
        tab.onHoldChange = { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab else { return }
            self.hold.show(tab.isAgentHolding)
        }
        tab.onAgentCue = { [weak self, weak tab] cue in
            guard let self, let tab, self.tab === tab else { return }
            self.point(cue, on: tab)
        }
        hold.show(tab.isAgentHolding)
    }

    private func showPage(of tab: BrowserTab) {
        AppBrowser.shared.host?.show(tab.id, in: stage) { [weak self, weak tab] use in
            guard let self, let tab, self.tab === tab else { return }
            self.used(use, on: tab)
        }
        parkIfWatched(tab)
        AppBrowser.shared.host?.menu(of: tab.id)?.offers = { [weak self, weak tab] menu in
            guard let self, let tab, self.tab === tab else { return [] }
            let passwords = self.passwords?.menuOffers(isEditable: menu.isEditable == true) ?? []
            self.log.write("browser page menu: \(passwords.count) password entries")
            return passwords + self.pageOffers.offers(on: menu, of: tab)
        }
    }

    private func parkIfWatched(_ tab: BrowserTab) {
        guard isCovered, tab.isRemotelyWatched else { return }
        AppBrowser.shared.host?.park(tab.id, from: stage)
    }

    private func release(_ tab: BrowserTab) {
        if tab.panel === self { closeFind(focusingPage: false) }
        stopPicking()
        passwords?.leave(tab, owns: tab.panel === self)
        if tab.panel === self {
            client.setPanelKeyboard(false, on: tab)
            tab.panel = nil
            tab.eventHandler = nil
            tab.onHandoffChange = nil
            tab.onEmulationChange = nil
            tab.onHoldChange = nil
            tab.onAgentCue = nil
        }
        client.detachPanel(from: tab, occluded: isCovered)
        head.agent.follow(nil)
        AppBrowser.shared.host?.park(tab.id, from: stage)
        self.tab = nil
        isPageElsewhere = false
        fitStage()
        hold.show(false)
        pointer.hide()
        hasPageKeyboard = false
        statusText = nil
        guard tab.panel == nil else { return }
        let others = Self.all.compactMap(\.panel).filter { $0.tab === tab }
        (others.first { $0.isInFront() } ?? others.first)?.takePage()
    }

    private func used(_ use: WebPage.Use, on tab: BrowserTab) {
        switch use {
        case .pressed:
            tab.notePersonInput()
        case .focus(let isFocused):
            hasPageKeyboard = isFocused
            if isFocused {
                WebPageKeys.panel = self
                isKeyboardElsewhere = false
            }
            client.setPanelKeyboard(isFocused, on: tab)
        }
    }

    private func point(_ cue: BrowserAgentCue?, on tab: BrowserTab) {
        guard let cue else { return pointer.yield() }
        guard drawnCover == nil else { return }
        let stage = stageFit
        pointer.show(cue.action, at: cue.x.flatMap { x in
            cue.y.map { stage.point(x: x, y: $0, zoomPercent: tab.zoomPercent) }
        })
    }

    private func answerHandoff(_ answer: BrowserHandoff.Answer) {
        guard barPlace.takesPress, let tab, let handoff = tab.handoff, handoff.id == drawnBars.handoff?.id else { return }
        tab.answerHandoff(answer)
        WindowsAgentToolService.shared.broker.handoffs?.handoffEnded(notice: BrowserAgentTools.handoffNotice(handoff.id))
    }

    func holdsKey(_ press: TerminalKeys.Press) -> Bool {
        guard let tab, tab.isAgentHolding, !BrowserPanelCommand.isModifier(press), !BrowserPanelCommand.isCopy(press) else {
            return false
        }
        hold.answer()
        return true
    }

    func typed() {
        tab?.notePersonInput(edits: true)
    }

    private func clearError() {
        errorMessage = nil
        errorAddress = nil
        pendingError = nil
    }

    private func showError(_ message: String, at address: String) {
        errorMessage = message
        errorAddress = address
    }

    private func showLoadError(of tab: BrowserTab) {
        guard let failed = tab.loadError, BrowserURLPolicy.sameAddress(tab.currentURL, failed.address) else { return }
        showError(WebPageRules.errorText(failed.message, code: failed.code, url: failed.address), at: failed.address)
    }

    private func showNotice(_ text: String, for duration: Duration = .seconds(6)) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.closeNotice()
        }
        draw()
    }

    private func closeNotice() {
        noticeTask?.cancel()
        notice = nil
        draw()
    }

    private func handle(_ event: BrowserHostEvent) {
        switch event {
        case .opened:
            if let tab { showPage(of: tab) }
        case .statusText(_, let text):
            statusText = BrowserPanelText.status(text, carriesFilledValue: client.carriesFilledValue)
        case .address(_, let url):
            statusText = nil
            address.show(url)
            isBlankPage = BrowserTabAddress.isBlank(url)
            passwords?.pageMoved(to: url)
            if let pending = pendingError, BrowserURLPolicy.sameAddress(url, pending.address) {
                pendingError = nil
                showError(pending.message, at: url)
            } else if let errorAddress, !BrowserURLPolicy.sameAddress(url, errorAddress) {
                clearError()
            }
        case .loading(_, let isLoading, _, _):
            if !isLoading, let url = tab?.currentURL { isBlankPage = BrowserTabAddress.isBlank(url) }
            if isLoading {
                pendingError = nil
            } else if let pending = pendingError {
                pendingError = nil
                showNotice(L10n.format("Could not open %@.", BrowserTabAddress.short(pending.address)))
            }
        case .loadError(_, let url, let code, let message) where code != -3:
            let text = WebPageRules.errorText(message, code: code, url: url)
            if BrowserURLPolicy.sameAddress(tab?.currentURL, url) {
                showError(text, at: url)
            } else if tab?.isLoading == true {
                pendingError = (url, text)
            }
        case .loadError:
            if errorMessage == nil, let tab { showLoadError(of: tab) }
        case .loadEnd(_, let url, let status):
            if status > 0 || tab?.loadError == nil || errorAddress.map({ !BrowserURLPolicy.sameAddress(url, $0) }) ?? false { clearError() }
        case .navigationBlocked(_, let url):
            showNotice(WebPageRules.share(of: url) == nil
                ? L10n.format("Blocked %@: only http, https, file, about and data addresses open here.", url)
                : L10n.format("Blocked %@: a page can't open another computer's files by itself. Enter the address to open it.", url))
        case .filledValueBlocked:
            showNotice(BrowserPanelText.filledValueBlocked)
        case .pageCrashed:
            statusText = nil
            clearError()
        case .externalAppHandled:
            alwaysAllowsApp = false
        case .newDocument:
            alwaysAllowsApp = false
            findResult = nil
        case .remoteDownloadStopped(_, let name):
            showNotice(L10n.format("%@ was not downloaded: it started after this tab was used from another device. Download it here to keep it.", name))
        case .findResult(_, let result):
            guard findRow.view.visibility == .visible, result.answers(findRow.text, matchCase: findRow.matchesCase) else { break }
            findResult = result
        case .failed(let message, let failed, let limit):
            errorMessage = failed == nil ? message : BrowserPanelText.message(for: BrowserTabOpenFailure(message: message, limit: limit))
            errorAddress = nil
        case .terminated(let reason):
            picker = nil
            statusText = nil
            errorMessage = L10n.format("The browser process ended (%@).", reason)
        default:
            break
        }
    }

    private func record(_ download: BrowserDownload, of tab: BrowserTab) {
        guard downloads.note(download, of: tab.id, isShown: showsDownloads(of: tab)), download.state == .completed else { return }
        AppBrowser.shared.downloadFinished(download)
    }

    private func showsDownloads(of tab: BrowserTab) -> Bool {
        guard let shown = self.tab, shown.panel === self else { return false }
        return shown === tab || shown.openedTabs.contains(tab.id) || tab.openedTabs.contains(shown.id)
    }
}

extension BrowserPanel {
    func take(_ press: TerminalKeys.Press, inPage: Bool) -> Bool {
        if picker != nil, BrowserPanelCommand.isEscape(press) {
            stopPicking()
            draw()
            return true
        }
        guard let command = BrowserPanelCommand.of(press, inPage: inPage, table: WindowsShortcutPreferences.shared.table) else { return false }
        perform(command)
        return true
    }

    func perform(_ command: BrowserPanelCommand) {
        switch command {
        case .find: openFind()
        case .findNext: findAgain(backward: false)
        case .findPrevious: findAgain(backward: true)
        case .focusAddress: address.focus()
        case .reload: navigate(.reload)
        case .reloadIgnoringCache: navigate(.reloadIgnoringCache)
        case .back: navigate(.back)
        case .forward: navigate(.forward)
        case .print:
            guard let tab else { return }
            tab.notePersonInput()
            tab.send(.print(tab: tab.id))
        case .devTools:
            guard let tab, tab.openFailure == nil, tab.pendingAddress == nil else { return }
            tab.send(.showDevTools(tab: tab.id, inspect: nil, over: nil))
        case .newTab: newTab(after: nil)
        case .closeTab: if let key { close([TaskSurfaceNavigationProjection.browserTabID(key)]) }
        case .reopenClosedTab: reopenClosedTab()
        case .nextTab: showAdjacentTab(1)
        case .previousTab: showAdjacentTab(-1)
        case .selectTab(let number):
            let keys = keys
            let index = number == 9 ? keys.count - 1 : number - 1
            if keys.indices.contains(index) {
                choose(keys[index])
                takeNewAddress()
            }
        case .zoom(let action):
            guard let tab else { return }
            tab.send(.zoom(tab: tab.id, action: action))
        }
    }

    private var keys: [UUID] { TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels) }

    private func choose(_ key: UUID) {
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.browserTabID(key),
                                                                    in: workspace.panels))
        follow()
    }

    private func showAdjacentTab(_ offset: Int) {
        let keys = keys
        guard keys.count > 1, let key, let index = keys.firstIndex(of: key) else { return }
        choose(keys[(index + offset + keys.count) % keys.count])
        takeNewAddress()
    }

    private func newTab(after key: UUID?) {
        guard workspace.openBrowserTab(after: key.map(TaskSurfaceNavigationProjection.browserTabID)) != nil else {
            return refuseTab()
        }
        takeNewAddress()
    }

    private func close(_ tabs: [String]) {
        workspace.closeSidePanelTabs(tabs)
        follow()
    }

    private func reopenClosedTab() {
        do {
            try workspace.reopenClosedBrowserTab(viewport: viewport)
        } catch is BrowserTabLimitError {
            showNotice(L10n.string("Tab limit reached. Close a tab to open a new one."))
        } catch {
            errorMessage = L10n.format("The browser could not start: %@", error.localizedDescription)
            draw()
        }
    }

    private func perform(_ action: SidePanelStrip.Action, on id: String) {
        let ids = keys.map(TaskSurfaceNavigationProjection.browserTabID)
        switch action {
        case .show: if let key = TaskSurfaceNavigationProjection.browserKey(inTab: id) { choose(key) }
        case .close: close([id])
        case .closeOthers: close(ids.filter { $0 != id })
        case .closeToTheRight: close(ids.firstIndex(of: id).map { Array(ids[($0 + 1)...]) } ?? [])
        case let .page(action, key):
            let isDone = BrowserTabCommands.perform(action, on: key, in: workspace) { [weak self] isCopied in
                guard !isCopied else { return }
                WindowsBeep.refuse()
                self?.showNotice(ConversationStyle.notCopied)
            }
            guard isDone else { return refuseTab() }
            follow()
        case .rename, .restart: break
        }
    }

    func refuseTab() {
        showNotice(L10n.string("Tab limit reached. Close a tab to open a new one."))
    }

    private func navigate(_ action: BrowserNavigationAction) {
        guard let tab else { return retry() }
        let reloads = action == .reload || action == .reloadIgnoringCache
        if reloads, tab.openFailure != nil { return retry() }
        tab.notePersonInput()
        if reloads { errorMessage = nil }
        tab.send(.navigation(tab: tab.id, action: action))
        draw()
    }

    private func retry() {
        clearError()
        if let tab, tab.openFailure != nil || tab.crash != nil {
            reopen(tab)
        } else if let tab {
            tab.send(.navigation(tab: tab.id, action: .reload))
        } else {
            open()
        }
        draw()
    }

    private func openUnsafeSite() {
        guard let tab else { return }
        clearError()
        AppBrowser.shared.host?.openUnsafeSite(in: tab.id)
        draw()
    }

    private func reopen(_ tab: BrowserTab, at url: String? = nil) {
        let address = url ?? tab.lastPageURL ?? key.flatMap { workspace.browserTabs.tab($0)?.address } ?? "about:blank"
        do {
            try client.replace(tab, url: address.isEmpty ? "about:blank" : address)
        } catch {
            errorMessage = L10n.format("The browser could not start: %@", error.localizedDescription)
        }
    }

    private func go(to destination: String?, typed text: String) {
        do {
            let url = try destination ?? BrowserURLPolicy.addressFieldURL(text)
            load(url, typed: true)
        } catch {
            showNotice(BrowserPanelText.message(for: error))
        }
    }

    private func load(_ url: String, typed: Bool) {
        clearError()
        isBlankPage = false
        if !typed { address.place(url) }
        if let tab, tab.openFailure != nil {
            reopen(tab, at: url)
        } else if let tab {
            tab.notePersonInput()
            if typed { tab.noteTypedNavigation() }
            tab.send(.navigate(tab: tab.id, url: url))
        } else if let key {
            workspace.browserTabs.setAddress(url, for: key)
            open()
        }
        draw()
        focusPage()
    }

    func focusPage() {
        guard let tab else { return }
        tab.send(.focus(tab: tab.id, isFocused: true))
    }

    private func focusShown() {
        if let drawnDialog, drawnDialog == pageHere?.javaScriptDialog { return dialogCard.focus() }
        if let drawnSignIn, drawnSignIn == pageHere.flatMap({ AppBrowser.shared.host?.signIn(of: $0.id) }) {
            return signInCard.focus()
        }
        switch nextCover() {
        case nil: focusPage()
        case .elsewhere?: return
        case .start?, .failure?, .noRuntime?: address.focus()
        }
    }

    private func leaveControl() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.leaveControl() }) else { return }
        if isPageElsewhere { address.focus() } else { focusShown() }
    }

    private func returnToPage() {
        guard !isKeyboardElsewhere, !WindowKeyboard.waits(for: view, { [weak self] in self?.returnToPage() }) else { return }
        focusShown()
    }

    private func openFind() {
        guard tab != nil else { return }
        let wasOpen = findRow.view.visibility == .visible
        findRow.open()
        if !wasOpen, !findRow.text.isEmpty { find(findRow.text, matchCase: findRow.matchesCase) }
    }

    private func findAgain(backward: Bool) {
        if findRow.view.visibility != .visible { return openFind() }
        guard let tab, !findRow.text.isEmpty else { return }
        tab.send(.find(tab: tab.id, text: findRow.text, forward: !backward, matchCase: findRow.matchesCase, findNext: findResult != nil))
    }

    private func find(_ text: String, matchCase: Bool) {
        findResult = nil
        guard let tab else { return }
        if text.isEmpty {
            tab.send(.stopFinding(tab: tab.id, clearSelection: true))
        } else {
            tab.send(.find(tab: tab.id, text: text, forward: true, matchCase: matchCase, findNext: false))
        }
        draw()
    }

    private func closeFind(focusingPage: Bool = true) {
        guard findRow.view.visibility == .visible else { return }
        findRow.hide()
        findResult = nil
        guard let tab, tab.panel === self else { return }
        tab.send(.stopFinding(tab: tab.id, clearSelection: true))
        if focusingPage { focusShown() }
    }

    private func answerDialog(_ accept: Bool, _ text: String?) {
        guard let tab, let dialog = drawnDialog else { return }
        let hadKeyboard = dialogCard.hasKeyboard
        tab.send(.javaScriptDialogResult(tab: tab.id, dialog: dialog.id, accepted: accept,
                                         text: dialog.kind == .prompt ? text : nil))
        draw()
        if hadKeyboard { focusPage() }
    }

    private func endSignIn(_ end: (WebPageHost, WebPageSignIn, BrowserTabID) -> Void) {
        guard let tab, let question = drawnSignIn, let host = AppBrowser.shared.host else { return }
        let hadKeyboard = signInCard.hasKeyboard
        tab.notePersonInput()
        end(host, question, tab.id)
        draw()
        if hadKeyboard, drawnSignIn == nil { focusPage() }
    }
}

extension BrowserPanel {
    private func layOut() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        placeToolbar()
        strip?.show(actions: [head.view])
        page.children.append(stage)
        cover.visibility = .collapsed
        page.children.append(cover)
        bubble.child = bubbleText.view
        bubbleText.hideFromScreenReaders()
        bubble.padding = Thickness(left: 7, top: 3, right: 7, bottom: 3)
        bubble.maxWidth = 480
        bubble.horizontalAlignment = .left
        bubble.verticalAlignment = .bottom
        bubble.background = WindowsTheme.elevated.brush
        bubble.borderBrush = WindowsTheme.separator.brush
        bubble.borderThickness = Thickness(left: 0, top: 1, right: 1, bottom: 0)
        bubble.cornerRadius = CornerRadius(topLeft: 0, topRight: 5, bottomRight: 0, bottomLeft: 0)
        bubble.isHitTestVisible = false
        bubble.visibility = .collapsed
        page.children.append(pointer.view)
        page.children.append(hold.view)
        page.children.append(bubble)
        page.children.append(dialogCard.view)
        page.children.append(signInCard.view)
        address.list.margin = Thickness(left: 110, top: 0, right: 10, bottom: 0)
        page.children.append(address.list)
        let bars = StackPanel()
        bars.children.append(barStack)
        if let passwords { bars.children.append(passwords.bars) }
        if let wallet { bars.children.append(wallet.view) }
        barScroller.content = bars
        barScroller.horizontalScrollBarVisibility = .disabled
        barScroller.verticalScrollBarVisibility = .auto
        let rows: [FrameworkElement] = [strip?.view ?? Border(), toolbar, findRow.view, barScroller, page, downloads.view]
        for (index, element) in rows.enumerated() {
            try? Grid.setRow(element, Int32(index))
            view.children.append(element)
        }
        page.sizeChanged.addHandler { [weak self] _, _ in
            self?.fitBars()
            self?.fitStage()
        }
        try? AutomationProperties.setName(view, L10n.string("Browser"))
    }

    private func fitBars() {
        let most = ((barScroller.actualHeight + page.actualHeight) / 2).rounded(.down)
        if most > 0, barScroller.maxHeight != most { barScroller.maxHeight = most }
    }

    private func placeToolbar() {
        toolbar.minHeight = 40
        toolbar.columnSpacing = 6
        toolbar.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        toolbar.borderBrush = WindowsTheme.separator.brush
        toolbar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        SidebarStyle.columns(toolbar, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let arrows = StackPanel()
        arrows.orientation = .horizontal
        arrows.spacing = 2
        arrows.verticalAlignment = .center
        for button in [back, forward, reload] { arrows.children.append(button) }
        toolbar.children.append(arrows)
        let box = Grid()
        box.children.append(address.field)
        ComposerParts.styleFlat(zoom, rest: WindowsTheme.canvasShade.brush)
        zoom.minHeight = 22
        zoom.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        zoom.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
        zoom.horizontalAlignment = .right
        zoom.verticalAlignment = .center
        zoom.content = zoomText
        zoom.visibility = .collapsed
        box.children.append(zoom)
        try? Grid.setColumn(box, 1)
        toolbar.children.append(box)
        let trailing = StackPanel()
        trailing.orientation = .horizontal
        trailing.spacing = 6
        trailing.verticalAlignment = .center
        toolbar.sizeChanged.addHandler { [weak self] _, args in self?.head.fit(Double(args?.newSize.width ?? 0)) }
        popups.visibility = .collapsed
        if let passwords { trailing.children.append(passwords.indicator) }
        trailing.children.append(popups)
        submit.allowFocusOnInteraction = false
        trailing.children.append(submit)
        if let passwords { trailing.children.append(passwords.key) }
        pickFill.child = pick
        pickFill.cornerRadius = ComposerParts.corners(BrowserPanelParts.toolSize / 2)
        pickFill.visibility = attach == nil ? .collapsed : .visible
        trailing.children.append(pickFill)
        try? Grid.setColumn(trailing, 2)
        toolbar.children.append(trailing)
    }

    private func connect() {
        strip?.addTab = { [weak self] in self?.newTab(after: nil) }
        strip?.perform = { [weak self] action, id in self?.perform(action, on: id) }
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            self.strip?.describeAdd(WindowsShortcut.browserNew.named(L10n.string("New Tab")))
            self.drawZoom()
            return true
        }
        ShownPreferences.shared.follow({ _ = $0.suggestsPages }) { [weak self] in
            guard let self, !self.isStopped else { return false }
            self.draw()
            return true
        }
        back.click.addHandler { [weak self] _, _ in self?.navigate(.back) }
        forward.click.addHandler { [weak self] _, _ in self?.navigate(.forward) }
        reload.click.addHandler { [weak self] _, _ in self?.navigate(self?.tab?.isLoading == true ? .stop : .reload) }
        zoom.click.addHandler { [weak self] _, _ in self?.perform(.zoom(.reset)) }
        pick.click.addHandler { [weak self] _, _ in self?.togglePicking() }
        head.menu = { [weak self] in self?.menu() ?? MenuFlyout() }
        head.profileItems = { [weak self] in self?.profileItems() ?? [] }
        head.openOutside = { [weak self] in self?.openOutside() }
        popups.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            try? self.popupMenu().showAt(self.popups)
        }
        address.open = { [weak self] destination, text in self?.go(to: destination, typed: text) }
        address.leave = { [weak self] in self?.focusShown() }
        address.onChange = { [weak self] in self?.drawSubmit() }
        submit.click.addHandler { [weak self] _, _ in self?.address.submit() }
        address.currentAddress = { [weak self] in
            guard let self else { return "" }
            return self.tab?.currentURL ?? self.key.flatMap { self.workspace.browserTabs.tab($0)?.address } ?? ""
        }
        findRow.search = { [weak self] text, matchCase in self?.find(text, matchCase: matchCase) }
        findRow.step = { [weak self] backward in self?.findAgain(backward: backward) }
        findRow.close = { [weak self] in self?.closeFind() }
        downloads.cancel = { [client] in client.send(.cancelDownload(tab: $1, download: $0)) }
        downloads.onLeave = { [weak self] in self?.focusShown() }
        hold.takeControl = { [weak self] in
            guard let self, let tab = self.tab, tab.isAgentHolding else { return }
            tab.takeControl()
            self.focusPage()
        }
        dialogCard.answer = { [weak self] accept, text in self?.answerDialog(accept, text) }
        signInCard.answer = { [weak self] name, password in
            self?.endSignIn { $0.answerSignIn($1.id, of: $2, name: name, password: password) }
        }
        signInCard.keep = { AppBrowser.shared.host?.keepSignInWords($0, for: $1) }
        signInCard.cancel = { [weak self] in self?.endSignIn { host, _, tab in host.send(.closeChromiumWindows(tabs: [tab])) } }
        passwords?.showNotice = { [weak self] in self?.showNotice($0, for: $1) }
        passwords?.endNotice = { [weak self] in self?.closeNotice() }
        passwords?.focusPage = { [weak self] in self?.focusShown() }
        wallet?.tell = { [weak self] in self?.showNotice($0) }
        wallet?.holdKeyboard = { [weak self] in self?.head.takeKeyboard() }
        wallet?.focusPage = { [weak self] in
            self?.returnToPage()
        }
        if let wallet {
            passwords?.wallet = BrowserPanelWallet(said: { [weak wallet] fields, _ in _ = wallet?.take(fields) },
                                                   isOffered: { [weak wallet] in wallet?.isOfferingFill == true },
                                                   pageMoved: { [weak wallet] in wallet?.pageMoved(to: $0) },
                                                   pageLeft: { [weak wallet] in wallet?.release() })
            wallet.willOfferFill = { [weak passwords] in passwords?.vaultSignInOffer = nil }
        }
        for part in [view as FrameworkElement] + headerActions {
            part.gotFocus.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.hasControlKeyboard = true
                WebPageKeys.panel = self
            }
            part.lostFocus.addHandler { [weak self] _, _ in self?.hasControlKeyboard = false }
        }
        view.loaded.addHandler { [weak self] _, _ in self?.followRoot() }
    }

    private func menu() -> MenuFlyout {
        let menu = MenuFlyout()
        func add(_ title: String, _ keys: String? = nil, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let entry = ComposerParts.menuItem(L10n.string(title), keys: keys, action: action)
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        let isOpen = tab != nil && tab?.openFailure == nil
        add("Find in page", WindowsShortcut.browserFind.keys, enabled: isOpen) { [weak self] in self?.perform(.find) }
        add("Print", WindowsShortcut.browserPrint.keys, enabled: isOpen) { [weak self] in self?.perform(.print) }
        menu.items.append(MenuFlyoutSeparator())
        add("Zoom In", WindowsShortcut.browserZoomIn.keys, enabled: isOpen) { [weak self] in self?.perform(.zoom(.zoomIn)) }
        add("Zoom Out", WindowsShortcut.browserZoomOut.keys, enabled: isOpen) { [weak self] in self?.perform(.zoom(.zoomOut)) }
        add("Actual Size", WindowsShortcut.browserReset.keys, enabled: isOpen) { [weak self] in self?.perform(.zoom(.reset)) }
        menu.items.append(MenuFlyoutSeparator())
        add("Open Developer Tools", WindowsShortcut.browserDevTools.keys, enabled: isOpen && tab?.pendingAddress == nil) { [weak self] in self?.perform(.devTools) }
        menu.items.append(viewportMenu(isOpen: isOpen))
        if moveOut != nil {
            add(place == .window ? "Dock Back into Panel" : "Open in Separate Window") { [weak self] in self?.moveOut?() }
        }
        if let profiles, !profiles.isPillShown(for: session) {
            let choices = MenuFlyoutSubItem()
            choices.text = L10n.string("Profile")
            profileItems().forEach { choices.items.append($0) }
            menu.items.append(choices)
        }
        if let tab, AppBrowser.shared.host?.keepsAnswers(in: tab.id) == true {
            let site = WebPageSiteChoices.origin(of: tab.currentURL ?? "")
            add("Reset This Site's Permissions") { [weak self, weak tab] in
                guard let self, let tab, self.tab === tab,
                      WebPageSiteChoices.origin(of: tab.currentURL ?? "") == site else { return }
                AppBrowser.shared.host?.forgetAnswers(in: tab.id)
                self.showNotice(L10n.string(
                    "This site asks again when it needs a permission. What it uses now stops when you reload the page."))
            }
        }
        add("Import from Another Browser…", enabled: isOpen || client.profileSummary?(session).kind != .ephemeral) { [weak self] in
            self?.startLoginImport()
        }
        add("Open in External Browser", enabled: opensOutside) { [weak self] in self?.openOutside() }
        if let openSettings = AppBrowser.shared.openSettings {
            menu.items.append(MenuFlyoutSeparator())
            add("All Browser Settings…") { openSettings(SettingsDestination(.browser)) }
            if passwords != nil { add("Passwords…") { openSettings(SettingsDestination(.vault)) } }
        }
        return menu
    }

    private var opensOutside: Bool { BrowserTabAddress.external(key.flatMap(workspace.browserTabAddress)) != nil }

    private func openOutside() {
        BrowserTabCommands.openOutside(key, in: workspace)
    }

    private func startLoginImport() {
        let request = client.loginImportRequest(forSession: session, page: tab?.currentURL, suffixes: .bundled)
        BrowserLoginImportDialog.open(request, into: client.loginImportProfiles(forSession: session), client: client,
                                      over: view) { [weak self] notice, sites in
            guard let self else { return }
            self.showNotice(notice)
            let host = self.tab?.currentURL.flatMap { URL(string: $0)?.host(percentEncoded: false) }
            if let host, sites.contains(where: { BrowserLoginImport.covers($0, host) }) { self.navigate(.reload) }
        }
    }

    private func viewportMenu(isOpen: Bool) -> MenuFlyoutSubItem {
        let menu = MenuFlyoutSubItem()
        menu.text = L10n.string("Viewport")
        menu.isEnabled = isOpen
        let current = BrowserViewportChoice.current(in: tab?.emulation)
        for choice in BrowserViewportChoice.all(for: tab?.emulation) {
            let item = RadioMenuFlyoutItem()
            item.text = choice.title
            item.groupName = "browser viewport"
            item.isChecked = choice.id == current
            item.click.addHandler { [weak self] _, _ in self?.choose(choice) }
            menu.items.append(item)
        }
        return menu
    }

    private func choose(_ choice: BrowserViewportChoice) {
        guard let tab, choice.id != BrowserViewportChoice.custom else { return }
        Task { [weak self] in
            do {
                try await tab.emulate(choice.preset.map { BrowserViewportEmulation($0, owner: .person) })
            } catch {
                self?.showNotice(error.localizedDescription)
            }
        }
    }

    private func popupMenu() -> MenuFlyout {
        let menu = MenuFlyout()
        guard let tab else { return menu }
        if !tab.blockedPopupRequests.isEmpty {
            menu.items.append(TaskActions.item(L10n.string("Pop-ups blocked"), isEnabled: false) {})
        }
        for popup in tab.blockedPopupRequests {
            menu.items.append(TaskActions.item(popup.url.isEmpty ? "about:blank" : popup.url) { [weak self] in
                guard let self, let tab = self.tab else { return }
                guard self.client.openBlockedPopup(popup, from: tab) else {
                    return self.showNotice(L10n.string("Tab limit reached. Close a tab to open a new one."))
                }
                self.draw()
            })
        }
        if !tab.blockedPopupRequests.isEmpty { menu.items.append(MenuFlyoutSeparator()) }
        let allowed = tab.popupsAllowed
        let site = WebPageSiteChoices.origin(of: tab.currentURL ?? "")
        let title = allowed ? "Stop allowing pop-ups from this site" : "Always allow pop-ups from this site"
        menu.items.append(TaskActions.item(L10n.string(title)) { [weak self, weak tab] in
            guard let self, let tab, self.tab === tab, WebPageSiteChoices.origin(of: tab.currentURL ?? "") == site else { return }
            self.client.setPopupsAllowed(!allowed, for: tab)
        })
        return menu
    }

    private func followScale() {
        guard !isStopped else { return }
        scaleReads += 1
        let read = scaleReads
        _ = withObservationTracking {
            InterfaceScale.shared.value
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.scaleReads else { return }
                self.followScale()
            }
        }
        fitStage()
    }

    private var stageFit: WebPageStage {
        WebPageStage(emulation: tab?.emulation, width: page.actualWidth, height: page.actualHeight,
                     interfaceScale: InterfaceScale.shared.value, textScale: TextScale.shared.value.factor)
    }

    private func fitStage() {
        let fit = stageFit
        guard fit != drawnStage else { return }
        if fit.size?.width != drawnStage?.size?.width || fit.size?.height != drawnStage?.size?.height {
            log.write(fit.size.map { "browser: page of \(Int($0.width)) x \(Int($0.height)) at \(Int((fit.scale * 100).rounded()))%" }
                ?? "browser: page as large as the panel")
        }
        drawnStage = fit
        stage.width = fit.size?.width ?? .nan
        stage.height = fit.size?.height ?? .nan
        stage.horizontalAlignment = fit.size == nil ? .stretch : .left
        stage.verticalAlignment = fit.size == nil ? .stretch : .top
        stage.margin = Thickness(left: fit.left, top: 0, right: fit.right, bottom: fit.bottom)
        page.background = fit.size == nil ? nil : WindowsTheme.subtleFill.brush
        let transform = ScaleTransform()
        transform.scaleX = fit.scale
        transform.scaleY = fit.scale
        stage.renderTransform = fit.scale == 1 ? nil : transform
    }

    private func draw() {
        guard !isStopped, !isResting else { return }
        let isLoading = pageHere?.isLoading ?? false
        BrowserPanelParts.enable(back, tab?.canGoBack ?? false) { [weak self] in self?.leaveControl() }
        BrowserPanelParts.enable(forward, tab?.canGoForward ?? false) { [weak self] in self?.leaveControl() }
        BrowserPanelParts.enable(reload, tab != nil) { [weak self] in self?.leaveControl() }
        drawSubmit()
        drawPick()
        let word = L10n.string(isLoading ? "Stop" : "Reload")
        (reload.content as? FontIcon)?.glyph = isLoading ? "\u{E711}" : "\u{E72C}"
        try? AutomationProperties.setName(reload, word)
        try? ToolTipService.setToolTip(reload, word)
        drawPopups()
        drawState(isLoading: isLoading)
        drawPasswordKey()
        head.show(profile: profile, opensOutside: opensOutside)
        drawZoom()
        drawBars()
        drawCover()
        let status = drawnCover == nil ? statusText : nil
        bubble.visibility = status == nil ? .collapsed : .visible
        if let status { bubbleText.show(status) }
        drawDialog()
        drawSignIn()
        if pageHere?.fileDialog != nil, tab?.fileDialogByAgent == false { chooseFile() }
    }

    private func drawSubmit() {
        BrowserPanelParts.enable(submit, !address.isEmpty)
    }

    private func drawPick() {
        BrowserPanelParts.enable(pick, tab != nil && tab?.openFailure == nil)
        pickFill.background = picker == nil ? nil : WindowsTheme.selectedFill.brush
        try? AutomationProperties.setItemStatus(pick, picker == nil ? "" : L10n.string("Selected"))
        HoverHint.show(L10n.string(picker == nil ? "Select an element to attach to your message" : "Stop selecting (Esc)"),
                       on: pick)
    }

    private func togglePicking() {
        defer { draw() }
        if picker != nil { return stopPicking() }
        guard let tab else { return }
        let picker = BrowserElementPicker(devTools: tab.devTools)
        self.picker = picker
        picker.onPick = { [weak self, weak tab, weak picker] node in
            guard let self, let tab, let picker, self.picker === picker else { return }
            self.picked(node, on: tab)
        }
        picker.onCancel = { [weak self] in
            self?.stopPicking()
            self?.draw()
        }
        focusPage()
        Task { [weak self] in
            do {
                try await picker.start()
                self?.log.write("browser: picking an element")
            } catch {
                guard let self, self.picker === picker else { return }
                self.picker = nil
                self.showNotice(L10n.string("This page cannot pick an element."))
                self.draw()
            }
        }
    }

    private func stopPicking() {
        guard let picker else { return }
        self.picker = nil
        Task { await picker.stop() }
    }

    private func picked(_ node: Int64, on tab: BrowserTab) {
        let picker = picker
        self.picker = nil
        draw()
        let broker = WindowsAgentToolService.shared.broker
        Task { [weak self, attach, log] in
            await picker?.stop()
            do {
                let found = try await BrowserElementPicker.describe(
                    node, pageURL: tab.currentURL ?? "", on: tab.devTools, scrub: broker.scrubPageText,
                    hidesCredentials: broker.hidesCredentials)
                var comment = found.comment
                if let png = found.png {
                    comment.image = await Task.detached(priority: .userInitiated) {
                        try? ComposerAttachmentIntake.storePastedImage(png)
                    }.value
                }
                attach?(comment)
                log.write("browser: picked \(QAEventLog.masked(comment.target)) with\(comment.image == nil ? "out" : "") a picture")
            } catch {
                log.write("browser: element not attached: \(QAEventLog.masked(error))")
                self?.showNotice(L10n.string("The element could not be attached."))
                self?.draw()
            }
        }
    }

    private var profiles: BrowserTaskProfiles? {
        BrowserTaskProfiles.isTaskless(session) ? nil : AppBrowser.shared.profiles
    }

    private var profile: BrowserPanelHead.Profile? {
        guard let profiles, profiles.isPillShown(for: session) else { return nil }
        let choice = profiles.choice(for: session)
        return .init(title: choice.title(in: profiles), glyph: BrowserProfileParts.glyph(of: choice), help: choice.help(in: profiles))
    }

    private func drawState(isLoading: Bool) {
        let page = pageHere, isAlert = page?.unresponsive != nil || page?.crash != nil || errorMessage != nil
        let state = BrowserPanelText.state(isUnresponsive: page?.unresponsive != nil, isCrashed: page?.crash != nil,
                                           hasError: errorMessage != nil, isLoading: isLoading, hasTab: tab != nil)
        guard state != drawnState else { return }
        drawnState = state
        strip?.show(status: state, isAlert: isAlert)
        onState(state, isAlert)
    }

    private func profileItems() -> [MenuFlyoutItemBase] {
        guard let profiles else { return [] }
        let session = session
        return BrowserProfileParts.items(profiles, session: session, choose: {
            AppBrowser.shared.chooseProfile($0, for: session)
        }, create: { [weak self] in
            BrowserProfileParts.askName(L10n.string("New Browser Profile"), action: L10n.string("Create"), explains: true,
                                        over: self?.view.xamlRoot) {
                guard let made = profiles.addNamedProfile(name: $0) else { return }
                AppBrowser.shared.chooseProfile(.named(made.id), for: session)
            }
        })
    }

    private func drawPopups() {
        let isAllowed = tab?.popupsAllowed ?? false
        popups.visibility = isAllowed || tab?.blockedPopupRequests.isEmpty == false ? .visible : .collapsed
        let name = L10n.string(isAllowed ? "Pop-ups are allowed on this site." : "Pop-ups were blocked on this page.")
        try? AutomationProperties.setName(popups, name)
        try? ToolTipService.setToolTip(popups, name)
    }

    private func drawPasswordKey() {
        passwords?.showsStartPage = isBlankPage && errorMessage == nil && tab?.crash == nil && tab?.unresponsive == nil
        passwords?.drawKey()
    }

    private func drawZoom() {
        let percent = tab?.zoomPercent ?? 100, isShown = percent != 100 && !isBlankPage
        if !isShown, zoom.focusState != .unfocused { leaveControl() }
        zoom.visibility = isShown ? .visible : .collapsed
        address.leaveRoom(isShown ? 56 : 10)
        zoomText.text = "\(percent)%"
        try? AutomationProperties.setName(zoom, L10n.string("Reset zoom") + ", \(percent)%")
        try? ToolTipService.setToolTip(zoom, WindowsShortcut.browserReset.named(L10n.string("Reset zoom")))
    }

    private func drawBars() {
        let tab = pageHere
        let next = Bars(isUnresponsive: tab?.unresponsive != nil, permission: tab?.permissionPrompt,
                        app: tab?.externalAppQuestion, chooser: tab?.fileDialogByAgent == true ? tab?.fileDialog : nil,
                        handoff: tab?.handoff.flatMap { $0.answer == nil ? $0 : nil }, notice: notice)
        guard next != drawnBars else { return }
        if next.questions != drawnBars.questions { barPlace.appear() }
        drawnBars = next
        let held = KeptKeyboard(in: barStack)
        barStack.children.clear()
        if next.isUnresponsive {
            BrowserPanelParts.append(BrowserPanelParts.bar("\u{E823}", title: L10n.string("Page Unresponsive"), actions: [
                ConversationStyle.grayButton(L10n.string("Wait")) { [weak self] in
                    if let self, self.barPlace.takesPress, let tab = self.tab { self.client.waitForPage(tab) }
                },
                ConversationStyle.grayButton(L10n.string("Reload")) { [weak self] in
                    if let self, self.barPlace.takesPress, let tab = self.tab { self.reopen(tab) }
                }
            ]), named: "unresponsive", to: barStack)
        }
        if let prompt = next.permission {
            BrowserPanelParts.append(BrowserPanelParts.permission(BrowserPanelText.question(prompt)) { [weak self] result in
                guard let self, self.barPlace.takesPress else { return }
                self.tab?.answerPermission(result, to: prompt.id)
                self.draw()
            }, named: "permission \(prompt.id)", to: barStack)
        }
        if let question = next.app {
            BrowserPanelParts.append(appBar(question), named: "app \(question.url)", to: barStack)
        }
        if let chooser = next.chooser {
            BrowserPanelParts.append(BrowserPanelParts.bar(
                "\u{E8A5}", title: L10n.string("The page asks for a file"),
                L10n.string("The agent's action opened it. The agent can answer it, or you can choose."), tone: .secondary, actions: [
                    ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in
                        if self?.barPlace.takesPress == true { self?.answerFileChooser(nil) }
                    },
                    ConversationStyle.grayButton(L10n.string("Choose File…")) { [weak self] in
                        if self?.barPlace.takesPress == true { self?.chooseFile() }
                    }
                ]), named: "file \(chooser.id)", to: barStack)
        }
        if let handoff = next.handoff {
            BrowserPanelParts.append(BrowserPanelParts.handoff(handoff.reason, decline: { [weak self] in
                self?.answerHandoff(.declined)
            }, done: { [weak self] in self?.answerHandoff(.done) }), named: "handoff \(handoff.id)", to: barStack)
        }
        if let notice = next.notice {
            BrowserPanelParts.append(BrowserPanelParts.bar("\u{E946}", notice, tone: .secondary, actions: [
                BrowserPanelParts.closeButton { [weak self] in self?.closeNotice() }
            ]), named: "notice", to: barStack)
        }
        BrowserPanelParts.giveKeyboard(back: held, in: barStack) { [weak self] in self?.focusShown() }
        log.write("browser bars: \([next.isUnresponsive ? "unresponsive" : nil, next.permission.map { _ in "permission" }, next.app.map { _ in "app" }, next.chooser.map { _ in "file" }, next.handoff.map { _ in "handoff" }, next.notice.map { _ in "notice" }].compactMap { $0 })")
    }

    private func chooseFile() {
        guard let tab = pageHere, let dialog = tab.fileDialog, !isCovered, Self.presentedChoosers[tab.id] != dialog.id else {
            return
        }
        Self.presentedChoosers[tab.id] = dialog.id
        let window = windowHandle(), isInWindow = place == .window
        Task { [weak self] in
            let chosen = await Self.files(for: dialog, of: tab, over: window)
            if Self.presentedChoosers[tab.id] == dialog.id { Self.presentedChoosers[tab.id] = nil }
            guard !tab.isClosed, tab.fileDialog?.id == dialog.id else { return }
            if chosen == nil, isInWindow, self?.isStopped ?? true {
                (tab.panel as? BrowserPanel)?.draw()
                return
            }
            tab.send(.fileDialogResult(tab: tab.id, dialog: dialog.id, paths: chosen?.map { $0.path(percentEncoded: false) }))
            self?.draw()
        }
    }

    private static func files(for dialog: BrowserFileDialog, of tab: BrowserTab, over window: UInt64) async -> [URL]? {
        let watch = Task {
            while !tab.isClosed, tab.fileDialog?.id == dialog.id {
                guard (try? await Task.sleep(for: chooserPause)) != nil else { return }
            }
            if !Task.isCancelled { WindowsDialogThread.cancel(over: window) }
        }
        defer { watch.cancel() }
        let title = L10n.string("The page asks for a file"), kinds = dialog.extensions
        return switch dialog.mode {
        case .openFolder: await WindowsFolderPicker.chooseFolder(window: window, title: title).map { [$0] }
        case .openMultiple:
            await WindowsFolderPicker.chooseItems(window: window, title: title, folders: false, kinds: kinds, offersAll: true)
        default: await WindowsFolderPicker.chooseFile(window: window, title: title, kinds: kinds, offersAll: true).map { [$0] }
        }
    }

    private func answerFileChooser(_ paths: [String]?) {
        guard let tab, let dialog = tab.fileDialog else { return }
        tab.send(.fileDialogResult(tab: tab.id, dialog: dialog.id, paths: paths))
        draw()
    }

    private func appBar(_ question: BrowserExternalAppQuestion) -> Border {
        let text = BrowserPanelText.externalApp(question)
        var box: CheckBox?
        if question.offersAlwaysAllow {
            let check = CheckBox()
            check.content = ConversationStyle.prose(text.alwaysAllow, size: ConversationStyle.calloutSize, selectable: false)
            check.isChecked = alwaysAllowsApp
            check.click.addHandler { [weak self] sender, _ in self?.alwaysAllowsApp = (sender as? CheckBox)?.isChecked == true }
            box = check
        }
        let answer: @MainActor (Bool) -> Void = { [weak self] open in
            guard let self, self.barPlace.takesPress, self.tab?.externalAppQuestion == question else { return }
            self.tab?.answerExternalApp(open: open, alwaysAllow: open && self.alwaysAllowsApp)
            self.alwaysAllowsApp = false
            self.draw()
        }
        return BrowserPanelParts.bar("\u{E8A7}", title: text.title, text.message, below: box, actions: [
            ConversationStyle.grayButton(L10n.string("Cancel")) { answer(false) },
            ConversationStyle.grayButton(L10n.format("Open %@", question.app)) { answer(true) }
        ])
    }

    private func nextCover() -> Cover? {
        if isPageElsewhere { return .elsewhere }
        if tab?.unresponsive != nil { return nil }
        if let crash = tab?.crash {
            return .failure(title: L10n.string("This page crashed"),
                            message: L10n.format("%@ ended unexpectedly. Error code: %@",
                                                 BrowserTabAddress.short(tab?.currentURL ?? ""), crash.errorCode),
                            action: L10n.string("Reload"))
        }
        if errorMessage != nil, !AppBrowser.isAvailable { return .noRuntime }
        if let errorMessage {
            let host = AppBrowser.shared.host, site = tab.flatMap { host?.unsafeSite(of: $0.id) }
            let warning = site.map { "\n" + L10n.format("This server couldn't prove that it is %@. Somebody may be reading or changing what you send.", $0) }
            let refusal = tab.map { host?.needsTrust($0.id) == true } == true
                ? "\n" + L10n.string("This site can't be opened while its certificate isn't trusted.") : ""
            return .failure(title: L10n.string("Page unavailable"), message: errorMessage + (warning ?? refusal),
                            action: L10n.string("Try again"), unsafeSite: site)
        }
        guard isBlankPage else { return nil }
        let history = client.addressHistory
        let pages = TaskSidePanelTabs.visitedPageTabs(workspace.browserTabs, icons: history, limit: BrowserStartPageView.pageCount)
        let sites = BrowserPageSuggestionPreference.isOn() ? (history?.topSites(limit: BrowserStartPageView.siteCount) ?? []) : []
        return .start(pages: pages, sites: sites.map { page in
            BrowserStartPageView.Site(address: page.url, title: BrowserTabTitle.make(pageTitle: page.title, address: page.url),
                                      icon: history?.icon(of: page.url))
        })
    }

    private func drawCover() {
        let next = nextCover()
        guard next != drawnCover else { return }
        drawnCover = next
        let held = KeptKeyboard(in: cover)
        switch next {
        case .elsewhere?:
            cover.child = BrowserPanelParts.elsewhere { [weak self] in self?.takePage() }
            log.write("browser cover: page in another window")
        case let .start(pages, sites)?:
            cover.child = BrowserStartPageView.make(pages: pages, sites: sites, BrowserStartPageView.Actions(
                open: { [weak self] in self?.load($0, typed: false) },
                removePage: { [weak self] in
                    self?.workspace.browserTabs.removeVisited($0)
                    self?.draw()
                },
                removeSite: { [weak self] in
                    self?.client.addressHistory?.remove(site: $0)
                    self?.draw()
                }))
            log.write("browser cover: start, \(pages.count) pages, \(sites.count) sites")
        case let .failure(title, message, action, site)?:
            let open: @MainActor () -> Void = { [weak self] in self?.openUnsafeSite() }
            let proceed = site.map { (name: $0, open: open) }
            cover.child = BrowserPanelParts.error(title: title, message: message, action: action, unsafeSite: proceed) { [weak self] in
                self?.retry()
            }
            log.write("browser cover: \(title)")
        case .noRuntime?:
            cover.child = BrowserPanelParts.covering(BrowserPanelParts.missingRuntime { [weak self] in self?.retry() })
            log.write("browser cover: no WebView2 Runtime")
        case nil:
            cover.child = nil
            log.write("browser cover: none")
        }
        cover.visibility = next == nil ? .collapsed : .visible
        stage.opacity = next == nil ? 1 : 0
        stage.isHitTestVisible = next == nil
        if let held, !held.restore(in: cover) { leaveControl() }
    }

    private func drawSignIn() {
        let next = pageHere.flatMap { AppBrowser.shared.host?.signIn(of: $0.id) }
        guard next != drawnSignIn else { return }
        drawnSignIn = next
        let words = next.flatMap { AppBrowser.shared.host?.signInWords(for: $0.id) } ?? WebPageSignInWords()
        signInCard.show(next, words: words, takesKeyboard: hasPageKeyboard || hasControlKeyboard || signInCard.hasKeyboard)
    }

    private func drawDialog() {
        let next = pageHere?.javaScriptDialog
        guard next != drawnDialog else { return }
        drawnDialog = next
        dialogCard.show(next, takesKeyboard: hasPageKeyboard || hasControlKeyboard)
    }
}
