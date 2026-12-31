import Foundation
import UWP
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
protocol WebPageOwner: AnyObject {
    var choices: WebPageSiteChoices { get }
    var downloadFolder: String? { get }
    var isDark: Bool { get }
    func received(_ event: BrowserHostEvent)
    func nextID() -> Int
    func holdsLayout(_ tab: BrowserTabID) -> Bool
    func nextPopupTab() -> BrowserTabID
    func openWindow(for request: CoreWebView2NewWindowRequestedEventArgs, from page: WebPage, background: Bool)
    func page(for download: String, startedIn page: WebPage) -> WebPage
    func zoomPercent(of address: String, profile: BrowserTabProfile?) -> Int
    func setZoom(_ percent: Int, of address: String, profile: BrowserTabProfile?)
    func signInsChanged()
    func allows(_ certificate: WebPageCertificate) -> Bool
    func allow(_ certificate: WebPageCertificate)
    func hasAllowed(_ site: String, in profile: String) -> Bool
    func browserEnded(_ reason: String)
    func printTargetChanged(_ event: String, _ params: String)
    func stoppedFollowingPrints()
}

@MainActor
final class WebPage {
    enum Use {
        case pressed
        case focus(Bool)
    }

    let tab: BrowserTabID
    let profile: BrowserTabProfile?
    let view = WebView2()
    private let failedKeyboard: FailedPageKeyboard
    private weak var owner: (any WebPageOwner)?
    private(set) var core: CoreWebView2?
    private(set) var isClosed = false
    private(set) var holder: WinUI.Panel?
    private var isParked = false
    private var parkedSize: (width: Double, height: Double)
    private var waiting: [BrowserHostCommand] = []
    private var receivers: [CoreWebView2DevToolsProtocolEventReceiver] = []
    private var watch: WebPageWatch?
    var isWatched = false {
        didSet {
            followWatch()
            followChoosers()
            followPrints()
            fitSight()
        }
    }
    var printAsked: ContinuousClock.Instant?
    var isPrinting = false {
        didSet {
            guard isPrinting != oldValue else { return }
            followPrints()
            fitSight()
        }
    }
    private(set) var followsPrints = false
    private var isResting = false
    private var hasKeyboard = false
    private var focusPromise: KeyboardPromise?
    private(set) var lastUse: ContinuousClock.Instant?
    private var toldRest: String?

    private var navigation: UInt64 = 0
    private var navigationAddress = ""
    private var otherNavigations: Set<UInt64> = []
    private var appNavigation: (id: UInt64, address: String, gesture: Bool)?
    private var isErrorPage = false
    private var refusedCertificate: WebPageCertificate?
    private(set) var needsTrust = false
    private var isReload = false
    private var heldAddress: String?
    private var openedShares: Set<String> = []
    private var isLoading = false
    private var toldLoading: (loading: Bool, back: Bool, forward: Bool)?

    private var dialog: (id: Int, args: CoreWebView2ScriptDialogOpeningEventArgs, deferral: Deferral?)?
    private struct AskedPermission {
        var prompt: BrowserPermissionPrompt
        let isAgents: Bool
        let asked = ContinuousClock.now
        var requests: [(args: CoreWebView2PermissionRequestedEventArgs, deferral: Deferral?)]

        @MainActor func answer(_ state: CoreWebView2PermissionState) {
            for request in requests {
                try? WebViewCalls.answer(state, request.args)
                try? request.deferral?.complete()
            }
        }
    }
    private var permissions: [AskedPermission] = []
    private var askingSites: Set<String> = []
    private var signIns: [(question: WebPageSignIn, place: String, args: CoreWebView2BasicAuthenticationRequestedEventArgs,
                           deferral: Deferral)] = [] {
        didSet { if signIns.first?.question.id != oldValue.first?.question.id { signInWords = WebPageSignInWords() } }
    }
    private var signInAnswer: WebPageSignInAnswer?
    private(set) var signInWords = WebPageSignInWords()
    var signIn: WebPageSignIn? { signIns.first?.question }
    private var isDrivenByAgent = false
    private var holdsChoosers = false
    private var chooser: (id: Int, node: Int64, session: String?)?
    private var givenFiles: (id: Int, took: Bool?)?
    private var frameSessions: Set<String> = []
    private var downloads: [Int: CoreWebView2DownloadOperation] = [:]
    private var downloadsTold: [Int: ContinuousClock.Instant] = [:]
    private var blockedPopups: [BrowserTabID: String] = [:]
    private var refusesDownloads = false
    private var closesAfterDownloads = false
    private var isCloseAsked = false
    var openedFor: (opener: BrowserTabID, address: String)?
    private var favicon = 0

    private var findOptions: (text: String, matchCase: Bool)?
    private var finder: CoreWebView2Find?
    private var zoomPercent = 100
    private var emulation: WebPageShot.Emulation?
    private var isEmulated: Bool { emulation != nil }
    private var zooming: Task<Void, Never>?
    private let cover = WebPageCover()
    private var hiddenText = WebPageHiddenText()
    private var showsPlainPage: Bool { !isParked && !isEmulated && zoomPercent == 100 }
    private var isUnresponsive = false
    private var isMiddlePress = false
    private var filledValues = WebPageFilledValues()
    private var holdsDocuments = false
    private let frames = WebPageFrames()
    private lazy var messages = WebPageMessages { [weak self] message in
        guard let self else { return }
        self.tell(.devTools(tab: self.tab, message: message))
    }
    private var signals = WebPageSignals()
    private var passkeys = WebPagePasskeys()
    private var startsWithPost = false
    private var openedDevTools = false
    private var releaseQuestions = 0
    private var releaseQuestion: Int?
    private var onUse: (Use) -> Void = { _ in }
    private(set) lazy var wheel = WebPageWheel { [weak self] question in
        guard let self, let core = self.core else { return [] }
        let answers = await self.frames.answers(to: question, from: core)
        return [answers.page] + answers.frames
    } zoom: { [weak self] in self?.zoom($0) }

    let menu = WebPageMenu()

    init(tab: BrowserTabID, profile: BrowserTabProfile?, viewport: BrowserViewport, owner: any WebPageOwner) {
        self.tab = tab
        self.profile = profile
        self.owner = owner
        parkedSize = (viewport.width, viewport.height)
        failedKeyboard = FailedPageKeyboard(view)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.sizeChanged() }
        view.gotFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = true
            self?.onUse(.focus(true))
        }
        view.lostFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = false
            self?.onUse(.focus(false))
        }
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self else { return }
            WindowKeyboard.pointerPressed()
            self.isMiddlePress = (try? args?.getCurrentPoint(self.view))?.properties.isMiddleButtonPressed == true
            self.onUse(.pressed)
        }
        view.pointerWheelChanged.addHandler { [weak self] _, args in
            guard let self, let args, Self.holdsControl(args) || TaskKeys.isControlDown,
                  let turn = (try? args.getCurrentPoint(self.view))?.properties, !turn.isHorizontalMouseWheel else { return }
            self.wheel.turned(by: Int(turn.mouseWheelDelta))
        }
    }

    private static func holdsControl(_ args: PointerRoutedEventArgs) -> Bool {
        args.keyModifiers.rawValue & VirtualKeyModifiers.control.rawValue != 0
    }

    var address: String { core.flatMap { try? WebViewCalls.source(of: $0) } ?? "" }

    var viewport: BrowserViewport {
        let text = TextScale.shared.value.factor
        let scale = DisplayScale.atLeastOne(Double(view.xamlRoot?.rasterizationScale ?? 1)) * text
        guard !isParked, view.actualWidth > 0, view.actualHeight > 0 else {
            return BrowserViewport(width: parkedSize.width, height: parkedSize.height, scale: scale)
        }
        return BrowserViewport(width: view.actualWidth / text, height: view.actualHeight / text, scale: scale)
    }

    func open(from opener: WebPage) {
        openedShares = opener.openedShares
        lastUse = .now
    }

    private func noteOpened(_ address: String) {
        if let share = WebPageRules.share(of: address) { openedShares.insert(share) }
    }

    private func reachesOtherShare(_ address: String) -> Bool {
        WebPageRules.share(of: address).map { !openedShares.contains($0) } ?? false
    }

    var isBehindHiddenWindow: Bool { !isParked && holder?.xamlRoot?.isHostVisible == false }

    func park(in grid: Grid) {
        onUse = { _ in }
        if !isParked, holder != nil, view.actualWidth > 0, view.actualHeight > 0 {
            let shown = viewport
            parkedSize = (shown.width, shown.height)
        }
        move(to: grid)
        view.isTabStop = false
        isParked = true
        if isResting { view.visibility = .visible }
        isResting = false
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        applyParkedSize()
    }

    func show(in panel: WinUI.Panel, use: @escaping (Use) -> Void) {
        onUse = use
        guard holder !== panel else { return }
        view.isTabStop = true
        move(to: panel)
        isParked = false
        view.horizontalAlignment = .stretch
        view.verticalAlignment = .stretch
        view.width = .nan
        view.height = .nan
        view.visibility = .visible
        isResting = false
        fitSight()
    }

    func fitSight() {
        guard !isClosed, !isParked, let core else { return }
        let isAway = WindowsSight.shared.isAway
        guard isAway || isResting else { return toldRest = nil }
        let now = restNow(core), rests = now.rests(isAway: isAway, isResting: isResting)
        if rests != isResting {
            isResting = rests
            view.visibility = rests ? .collapsed : .visible
            if !rests { try? view.updateLayout() }
        }
        let words = rests ? "rests" : isAway ? "kept, \(now.reason ?? "used")" : nil
        if let words, words != toldRest { QAEventLog.shared.write("web page \(tab): \(words)") }
        if words == nil { QAEventLog.shared.write("web page \(tab): goes on") }
        toldRest = words
    }

    private func noteUse() {
        lastUse = .now
        if isResting { fitSight() }
    }

    private func restNow(_ core: CoreWebView2) -> WebPageRest {
        WebPageRest(isWatched: isWatched, isUsed: WebPageRest.isUsed(at: lastUse), isPlaying: core.isDocumentPlayingAudio,
                    isCapturing: signals.isCapturing, isLoading: isLoading, isDownloading: !downloads.isEmpty,
                    hasQuestion: dialog != nil || !permissions.isEmpty || !signIns.isEmpty || chooser != nil || isPrinting,
                    hasKeyboard: hasKeyboard || view.focusState != .unfocused, isFullScreen: core.containsFullScreenElement,
                    hasCover: cover.isHeld, hasDevTools: openedDevTools)
    }

    private func move(to panel: WinUI.Panel) {
        leaveHolder()
        panel.children.append(view)
        holder = panel
    }

    private func leaveHolder() {
        cover.lift()
        var index: UInt32 = 0
        if let holder, holder.children.indexOf(view, &index) { holder.children.removeAt(index) }
        holder = nil
    }

    private func applyParkedSize() {
        let text = TextScale.shared.value.factor
        view.width = max(1, parkedSize.width * text)
        view.height = max(1, parkedSize.height * text)
    }

    func prepare(in environment: CoreWebView2Environment) async throws {
        defer { if isClosed { try? view.close() } }
        let options = try WebViewCalls.options(profile: WebPageRules.profileName(of: profile),
                                               isPrivate: profile?.kind == .ephemeral, in: environment)
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed else { return }
        guard let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(wheel.listener)?.get()
        guard !isClosed else { return }
        try follow(core, in: environment)
        try configure(core)
        try followDevTools(core)
        self.core = core
        view.allowDrop = true
        followWatch()
        followChoosers()
        followPrints()
    }

    private func followWatch() {
        guard let core, !isClosed, isWatched || watch != nil else { return }
        let watch = watch ?? WebPageWatch(core: core, tab: tab) { [weak self] in self?.tell($0) }
        self.watch = watch
        watch.setWatched(isWatched)
    }

    func start() {
        let commands = waiting
        waiting = []
        commands.forEach(perform)
        takePromisedKeyboard()
    }

    private func takePromisedKeyboard() {
        guard !isClosed, let focusPromise else { return }
        guard WindowKeyboard.keeps(focusPromise, in: view, later: { [weak self] in self?.takePromisedKeyboard() }) else { return }
        self.focusPromise = nil
        _ = try? view.focus(.programmatic)
    }

    func perform(_ command: BrowserHostCommand) {
        guard !isClosed else { return }
        guard let core else {
            if case .focus(_, let isFocused) = command {
                focusPromise = isFocused ? WindowKeyboard.promise() : nil
            } else {
                waiting.append(command)
            }
            return
        }
        switch command {
        case .navigate(_, let url): navigate(core, to: url)
        case .navigation(_, let action): navigate(core, action)
        case .resize(_, let viewport):
            parkedSize = (viewport.width, viewport.height)
            guard isParked else { return }
            applyParkedSize()
            if zoomPercent != 100 { applyZoom() }
        case .visibility(_, let isHidden):
            if !isHidden { noteUse() }
            setHidden(isHidden)
            if !isHidden, releaseQuestion != nil { refuseRelease("shown") }
        case .focus(_, let isFocused): if isFocused { _ = try? view.focus(.programmatic) }
        case .audioMuted(_, let isMuted): try? WebViewCalls.setMuted(isMuted, core)
        case .zoom(_, let action): zoom(action)
        case .find(_, let text, let forward, let matchCase, let findNext):
            find(core, text, forward: forward, matchCase: matchCase, next: findNext)
        case .stopFinding: stopFinding()
        case .print:
            if !isPrinting { printAsked = .now }
            try? core.showPrintUI(.browser)
        case .showDevTools:
            openedDevTools = true
            try? core.openDevToolsWindow()
        case .devTools(_, let message):
            noteUse()
            devTools(core, message)
        case .javaScriptDialogResult(_, let id, let accepted, let text): answerDialog(id, accepted: accepted, text: text)
        case .permissionResult(_, let prompt, let result): answerPermission(prompt, result)
        case .popupPermission(_, let url, let allowed):
            owner?.choices.setPopups(allowed: allowed, from: url, profile: profile)
            tell(.popupPermission(tab: tab, allowed: allowed))
        case .allowExternalApp(_, let origin, let scheme):
            owner?.choices.allowApp(scheme: scheme, from: origin, profile: profile)
        case .cancelDownload(_, let download): try? downloads[download]?.cancel()
        case .guardFilledValues(_, let values):
            filledValues.add(values)
            holdDocuments(core)
        case .refuseDownloads(_, let isRefused): refusesDownloads = isRefused
        case .drivenByAgent(_, let isDriven): setDrivenByAgent(isDriven)
        case .fileDialogResult(_, let id, let paths): answerFileChooser(id, paths, core)
        case .prepareDemotion(_, let urgent, let allowAgentForm): askForRelease(core, urgent: urgent, allowsForm: allowAgentForm)
        case .discard: refuseRelease("unsupported")
        case .requestClose: requestClose(core)
        default: break
        }
    }

    func deleteProfile() {
        guard let core else { return }
        try? WebViewCalls.profile(of: core)?.delete()
    }

    func setDark(_ isDark: Bool) {
        guard let core else { return }
        try? WebViewCalls.setDark(isDark, core)
    }

    func blockedAddress(_ popup: BrowserTabID) -> String? {
        blockedPopups.removeValue(forKey: popup).flatMap { refusesFilledValue(in: $0) ? nil : $0 }
    }

    private func holdDocuments(_ core: CoreWebView2) {
        guard !holdsDocuments, !filledValues.isEmpty else { return }
        holdsDocuments = (try? core.addWebResourceRequestedFilter("*", .document, .all)) != nil
    }

    private func letDocumentsGo() {
        guard holdsDocuments else { return }
        holdsDocuments = false
        try? core?.removeWebResourceRequestedFilter("*", .document, .all)
    }

    private func refusesFilledValue(in address: String) -> Bool {
        guard filledValues.areCarried(by: address) else { return false }
        tell(.filledValueBlocked(tab: tab))
        return true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        forgetQuestions()
        waiting = []
        messages.forget()
        receivers = []
        watch = nil
        frames.forget()
        finder = nil
        downloads = [:]
        core = nil
        leaveHolder()
        failedKeyboard.stop()
        view.allowDrop = false
        try? view.close()
    }

    private func tell(_ event: BrowserHostEvent) {
        guard !isClosed else { return }
        owner?.received(event)
    }

    private func configure(_ core: CoreWebView2) throws {
        let settings = try WebViewCalls.restrict(core)
        try settings.put_IsBuiltInErrorPageEnabled(false)
        try settings.put_IsWebMessageEnabled(false)
        let saving: WebViewABI.ICoreWebView2Settings4 = try settings.QueryInterface()
        try saving.put_IsGeneralAutofillEnabled(false)
        try saving.put_IsPasswordAutosaveEnabled(false)
        try WebViewCalls.setDark(owner?.isDark == true, core)
        if let folder = owner?.downloadFolder { try WebViewCalls.setDownloadFolder(folder, core) }
    }

    private func follow(_ core: CoreWebView2, in environment: CoreWebView2Environment) throws {
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        let page4: WebViewABI.ICoreWebView2_4 = try WebViewCalls.interface(of: core)
        let page8: WebViewABI.ICoreWebView2_8 = try WebViewCalls.interface(of: core)
        let page10: WebViewABI.ICoreWebView2_10 = try WebViewCalls.interface(of: core)
        let page11: WebViewABI.ICoreWebView2_11 = try WebViewCalls.interface(of: core)
        let page12: WebViewABI.ICoreWebView2_12 = try WebViewCalls.interface(of: core)
        let page14: WebViewABI.ICoreWebView2_14 = try WebViewCalls.interface(of: core)
        let page15: WebViewABI.ICoreWebView2_15 = try WebViewCalls.interface(of: core)
        let page18: WebViewABI.ICoreWebView2_18 = try WebViewCalls.interface(of: core)
        let page27: WebViewABI.ICoreWebView2_27 = try WebViewCalls.interface(of: core)
        _ = try page.add_ProcessFailed { [weak self] _, args in
            if let args { self?.processFailed(args) }
        }
        _ = try page14.add_ServerCertificateErrorDetected { [weak self] _, args in
            if let args { self?.certificateRefused(args) }
        }
        try frames.follow(core)
        _ = try page11.add_ContextMenuRequested { [menu] _, args in
            if let args { menu.fill(args, in: environment) }
        }
        _ = try page.add_NavigationStarting { [weak self] _, args in
            if let args { self?.navigationStarting(args) }
        }
        try core.addWebResourceRequestedFilter("file://*", .all, .all)
        _ = try page.add_WebResourceRequested { [weak self] _, args in
            guard let self, let args, let address = args.request?.uri else { return }
            let isKept = self.reachesOtherShare(address)
            QAEventLog.shared.write("browser: \(isKept ? "kept a page from another computer's file" : "a page read a file"), "
                + "kind \(args.resourceContext.rawValue)")
            if isKept { args.response = try? environment.createWebResourceResponse(nil, 403, "Blocked", "") }
        }
        _ = try page.add_WebResourceRequested { [weak self] _, args in
            guard let args, let address = args.request?.uri, self?.refusesFilledValue(in: address) == true else { return }
            args.response = try? environment.createWebResourceResponse(nil, 403, "Blocked", "")
        }
        _ = try page.add_FrameNavigationStarting { [weak self] _, args in
            guard let args, let self else { return }
            if self.refusesFilledValue(in: args.uri) || self.refusesOutsidePublicWeb(args.uri) { args.cancel = true }
        }
        if profile?.publicWebOnly == true {
            try core.addWebResourceRequestedFilter("*", .all, .all)
            _ = try page.add_WebResourceRequested { [weak self] _, args in
                guard let args, let address = args.request?.uri, self?.refusesOutsidePublicWeb(address) == true else { return }
                args.response = try? environment.createWebResourceResponse(nil, 403, "Blocked", "")
            }
        }
        _ = try page.add_SourceChanged { [weak self] _, args in
            if let args { self?.sourceChanged(args) }
        }
        _ = try page.add_ContentLoading { [weak self] _, args in
            if let args { self?.contentLoading(args) }
        }
        _ = try page.add_NavigationCompleted { [weak self] _, args in
            if let args { self?.navigationCompleted(args) }
        }
        _ = try page.add_HistoryChanged { [weak self] _, _ in self?.tellLoading() }
        _ = try page.add_DocumentTitleChanged { [weak self] _, _ in
            guard let self, let core = self.core else { return }
            self.tell(.title(tab: self.tab, title: core.documentTitle))
        }
        _ = try page15.add_FaviconChanged { [weak self] _, _ in self?.faviconChanged() }
        _ = try page12.add_StatusBarTextChanged { [weak self] _, _ in
            guard let self, let core = self.core else { return }
            let text = core.statusBarText
            self.tell(.statusText(tab: self.tab, text: text.isEmpty ? nil : text))
        }
        _ = try page8.add_IsDocumentPlayingAudioChanged { [weak self] _, _ in
            guard let self else { return }
            guard self.core?.isDocumentPlayingAudio == true else {
                if !self.isResting { self.lastUse = .now }
                return
            }
            self.signals.hasPlayedSound = true
            self.tell(.audible(tab: self.tab))
        }
        _ = try page27.add_ScreenCaptureStarting { [weak self] _, args in
            guard let self else { return }
            if self.isUsedFromAfar { args?.cancel = true } else { self.signals.isCapturing = true }
        }
        _ = try page.add_NewWindowRequested { [weak self] _, args in
            if let args { self?.newWindowRequested(args) }
        }
        _ = try page18.add_LaunchingExternalUriScheme { [weak self] _, args in
            guard let args else { return }
            args.cancel = true
            self?.appNavigation = nil
            self?.askForApp(args.uri, origin: args.initiatingOrigin, gesture: args.isUserInitiated)
        }
        _ = try page.add_ScriptDialogOpening { [weak self] _, args in
            if let args { self?.dialogOpening(args) }
        }
        _ = try page.add_PermissionRequested { [weak self] _, args in
            if let args { self?.permissionRequested(args) }
        }
        _ = try page10.add_BasicAuthenticationRequested { [weak self] _, args in
            if let args { self?.signInRequested(args) }
        }
        _ = try page4.add_DownloadStarting { [weak self] _, args in
            if let args { self?.downloadStarting(args) }
        }
        _ = try page.add_WindowCloseRequested { [weak self] _, _ in self?.closeRequested() }
    }
}

extension WebPage {
    private func navigate(_ core: CoreWebView2, to address: String) {
        guard BrowserURLPolicy.isAllowed(address) else { return tell(.navigationBlocked(tab: tab, url: address)) }
        isReload = false
        dismissDialog()
        forgetSignIns()
        noteOpened(address)
        do {
            try core.navigate(address)
        } catch {
            tell(.loadError(tab: tab, url: address, code: -300, message: "ERR_INVALID_URL"))
        }
    }

    private func certificateRefused(_ args: CoreWebView2ServerCertificateErrorDetectedEventArgs) {
        guard let owner, args.errorStatus != .certificateRevoked,
              let pem = try? args.serverCertificate?.toPemEncoding(), !pem.isEmpty else { return }
        let certificate = WebPageCertificate(profile: WebPageRules.profileName(of: profile),
                                             site: WebPageRules.signInSite(args.requestUri), pem: pem)
        let isOfPage = certificate.site == WebPageRules.signInSite(navigationAddress)
        if owner.allows(certificate) {
            args.action = .alwaysAllow
        } else if isOfPage {
            refusedCertificate = certificate
        }
    }

    var unsafeSite: String? {
        refusedCertificate?.site
    }

    func openUnsafeSite() {
        guard let core, let refusedCertificate else { return }
        owner?.allow(refusedCertificate)
        navigate(core, to: navigationAddress)
    }

    private func navigate(_ core: CoreWebView2, _ action: BrowserNavigationAction) {
        isReload = action == .reload || action == .reloadIgnoringCache
        dismissDialog()
        forgetSignIns()
        switch action {
        case .back: try? core.goBack()
        case .forward: try? core.goForward()
        case .reload: try? core.reload()
        case .stop: try? core.stop()
        case .reloadIgnoringCache:
            Task { _ = try? await core.callDevToolsProtocolMethodAsync("Page.reload", "{\"ignoreCache\":true}")?.get() }
        }
    }

    private func closeRequested() {
        closesAfterDownloads = !downloads.isEmpty && !isCloseAsked
        if !closesAfterDownloads { tell(.closed(tab: tab)) }
    }

    private func requestClose(_ core: CoreWebView2) {
        isCloseAsked = true
        isReload = false
        Task { _ = try? await core.callDevToolsProtocolMethodAsync("Page.close", "{}")?.get() }
    }

    private func setHidden(_ hidden: Bool) {
        guard isParked else { return }
        view.visibility = hidden ? .collapsed : .visible
        if hidden { tell(.hidden(tab: tab)) }
    }

    private func destination(of address: String) -> WebPageRules.Destination {
        reachesOtherShare(address) || refusesOutsidePublicWeb(address) ? .refused : WebPageRules.destination(of: address)
    }

    private func refusesOutsidePublicWeb(_ address: String) -> Bool {
        profile?.publicWebOnly == true && !BotWebRules.mayShowInFrame(address)
    }

    private func navigationStarting(_ args: CoreWebView2NavigationStartingEventArgs) {
        let address = args.uri
        if refusesFilledValue(in: address) {
            if args.navigationId != navigation { otherNavigations.insert(args.navigationId) }
            args.cancel = true
            return
        }
        switch destination(of: address) {
        case .page:
            if args.navigationId != navigation {
                let answer = signInAnswer.flatMap { $0.mayBeRefused(at: address) ? $0 : nil }
                forgetSignIns()
                signInAnswer = answer
            }
            navigation = args.navigationId
            navigationAddress = address
            refusedCertificate = nil
            needsTrust = false
            isReload = false
            startsWithPost = !args.isRedirected && (try? args.requestHeaders?.contains("Content-Type")) == true
            isErrorPage = false
            isLoading = true
            tellLoading()
        case .app:
            otherNavigations.insert(args.navigationId)
            appNavigation = (args.navigationId, address, args.isUserInitiated)
        case .refused:
            otherNavigations.insert(args.navigationId)
            args.cancel = true
            tell(.navigationBlocked(tab: tab, url: address))
        }
    }

    private func sourceChanged(_ args: CoreWebView2SourceChangedEventArgs) {
        if args.isNewDocument {
            heldAddress = address
        } else {
            tell(.address(tab: tab, url: address))
        }
    }

    private func contentLoading(_ args: CoreWebView2ContentLoadingEventArgs) {
        isErrorPage = args.isErrorPage
        stopFinding()
        if !BrowserTabAddress.isBlank(address) { openedFor = nil }
        if !isErrorPage { showDocument() }
    }

    private func showDocument(keepingSignIns: Bool = false) {
        forgetQuestions(exceptSignIns: keepingSignIns)
        signals = WebPageSignals(isPosted: startsWithPost)
        askingSites = []
        blockedPopups = [:]
        filledValues = WebPageFilledValues()
        hiddenText = WebPageHiddenText()
        letDocumentsGo()
        if let heldAddress { tell(.address(tab: tab, url: heldAddress)) }
        heldAddress = nil
        tell(.newDocument(tab: tab, url: address))
        if passkeys.owesDetach { detachPasskeys() }
        applySiteZoom()
        if owner?.choices.allowsPopups(from: address, profile: profile) == true {
            tell(.popupPermission(tab: tab, allowed: true))
        }
    }

    private func navigationCompleted(_ args: CoreWebView2NavigationCompletedEventArgs) {
        if let unanswered = appNavigation, unanswered.id == args.navigationId {
            appNavigation = nil
            askForApp(unanswered.address, origin: address, gesture: unanswered.gesture)
        }
        guard otherNavigations.remove(args.navigationId) == nil, args.navigationId == navigation else { return }
        let status = Int(args.httpStatusCode)
        if args.isSuccess || (status > 0 && !isErrorPage) {
            tell(.loadEnd(tab: tab, url: address, status: status))
        } else if !isErrorPage, !WebPageRules.isCertificateError(args.webErrorStatus) {
            tell(.loadError(tab: tab, url: navigationAddress, code: -3, message: "ERR_ABORTED"))
        } else {
            let waitsForSignIn = !signIns.isEmpty
            if !isErrorPage { heldAddress = navigationAddress }
            if waitsForSignIn {
                tell(.loadEnd(tab: tab, url: navigationAddress, status: 401))
            } else {
                let error = WebPageRules.loadError(args.webErrorStatus, httpStatus: status)
                needsTrust = refusedCertificate == nil && WebPageRules.isCertificateError(args.webErrorStatus)
                    && owner?.hasAllowed(WebPageRules.signInSite(navigationAddress), in: WebPageRules.profileName(of: profile)) == true
                QAEventLog.shared.write("web page: \(error.name), status \(args.webErrorStatus.rawValue)")
                tell(.loadError(tab: tab, url: navigationAddress, code: error.code, message: error.name))
            }
            showDocument(keepingSignIns: waitsForSignIn)
        }
        isLoading = false
        tellLoading()
    }

    private func tellLoading() {
        guard let core, let history = try? WebViewCalls.history(of: core) else { return }
        let now = (loading: isLoading, back: history.back, forward: history.forward)
        if let toldLoading, toldLoading == now { return }
        toldLoading = now
        tell(.loading(tab: tab, isLoading: now.loading, canGoBack: now.back, canGoForward: now.forward))
    }

    private func faviconChanged() {
        guard let core else { return }
        favicon += 1
        let turn = favicon, url = core.faviconUri
        guard !url.isEmpty else { return tell(.favicon(tab: tab, url: url, png: Data())) }
        Task { [weak self] in
            let png = await Self.favicon(of: core)
            guard let self, self.favicon == turn else { return }
            self.tell(.favicon(tab: self.tab, url: url, png: png))
        }
    }

    private static func favicon(of core: CoreWebView2) async -> Data {
        guard let stream = try? await core.getFaviconAsync(.png)?.get(), stream.size > 0, stream.size < 4_000_000 else {
            return Data()
        }
        let size = UInt32(stream.size), buffer = Buffer(size)
        guard let filled = try? await stream.readAsync(buffer, size, .none)?.get() else { return Data() }
        return withExtendedLifetime(filled) { Data([UInt8](filled.data)) }
    }

    private func newWindowRequested(_ args: CoreWebView2NewWindowRequestedEventArgs) {
        let address = args.uri
        if refusesFilledValue(in: address) {
            args.handled = true
            return
        }
        switch destination(of: address) {
        case .app:
            args.handled = true
            askForApp(address, origin: args.originalSourceFrameInfo?.source ?? self.address, gesture: args.isUserInitiated)
        case .refused:
            args.handled = true
            tell(.navigationBlocked(tab: tab, url: address))
        case .page:
            guard let owner else { return }
            if args.isUserInitiated || owner.choices.allowsPopups(from: self.address, profile: profile) {
                owner.openWindow(for: args, from: self, background: WebPageKeys.opensBehind || isMiddlePress)
            } else {
                args.handled = true
                guard blockedPopups.count < 25 else { return }
                let popup = owner.nextPopupTab()
                blockedPopups[popup] = address
                tell(.blockedPopup(tab: tab, popupTab: popup, url: address))
            }
        }
    }

    private func askForApp(_ address: String, origin: String, gesture: Bool) {
        guard WebPageRules.destination(of: address) == .app else { return tell(.navigationBlocked(tab: tab, url: address)) }
        let origin = WebPageSiteChoices.origin(of: origin) ?? ""
        let remembered = owner?.choices.opensApp(for: address, from: origin, profile: profile) ?? false
        tell(.externalApp(tab: tab, request: BrowserExternalAppRequest(
            url: address, origin: origin, userGesture: gesture, remembered: remembered)))
    }
}

extension WebPage {
    private func dismissDialog() {
        guard let dialog else { return }
        self.dialog = nil
        try? dialog.deferral?.complete()
        tell(.javaScriptDialogReset(tab: tab))
    }

    private func signInRequested(_ args: CoreWebView2BasicAuthenticationRequestedEventArgs) {
        guard !isClosed, let owner, let deferral = try? args.getDeferral() else {
            try? WebViewCalls.cancel(args)
            return
        }
        let address = args.uri
        let place = (WebPageSiteChoices.origin(of: address) ?? address) + " " + WebPageRules.signInRealm(args.challenge)
        let refused = signInAnswer?.refusedName(at: address, in: place)
        signIns.append((WebPageSignIn(id: owner.nextID(), address: address, refusedName: refused), place, args, deferral))
        QAEventLog.shared.write("browser: a server asks for a sign-in")
        if signIns.count == 1 { owner.signInsChanged() }
    }

    func answerSignIn(_ id: Int, name: String, password: String) {
        guard let first = signIns.first, first.question.id == id else { return }
        let answered = signIns.filter { $0.place == first.place }
        signIns.removeAll { $0.place == first.place }
        signInAnswer = WebPageSignInAnswer(place: first.place, addresses: Set(answered.map(\.question.address)), name: name)
        for asked in answered {
            try? WebViewCalls.answer(asked.args, name: name, password: password)
            try? asked.deferral.complete()
        }
        owner?.signInsChanged()
    }

    func keepSignInWords(_ words: WebPageSignInWords, for id: Int) {
        if signIn?.id == id { signInWords = words }
    }

    func forgetSignIns() {
        signInAnswer = nil
        guard !signIns.isEmpty else { return }
        let asked = signIns
        signIns = []
        for question in asked {
            try? WebViewCalls.cancel(question.args)
            try? question.deferral.complete()
        }
        owner?.signInsChanged()
    }

    private func forgetQuestions(exceptSignIns: Bool = false) {
        dismissDialog()
        if !exceptSignIns { forgetSignIns() }
        let asked = permissions
        permissions = []
        for (index, permission) in asked.enumerated() {
            permission.answer(.deny)
            if index == 0 { tell(.permissionPromptDismissed(tab: tab, prompt: permission.prompt.id)) }
        }
    }

    private func dialogOpening(_ args: CoreWebView2ScriptDialogOpeningEventArgs) {
        guard let owner else { return }
        let id = owner.nextID()
        let kind: BrowserJavaScriptDialog.Kind = switch args.kind {
        case .confirm: .confirm
        case .prompt: .prompt
        case .beforeunload: .beforeUnload
        default: .alert
        }
        dialog = (id, args, try? args.getDeferral())
        tell(.javaScriptDialog(tab: tab, dialog: BrowserJavaScriptDialog(
            id: id, kind: kind, message: args.message, defaultPrompt: args.defaultText, origin: args.uri, isReload: isReload)))
    }

    private func answerDialog(_ id: Int, accepted: Bool, text: String?) {
        guard let dialog, dialog.id == id else { return }
        self.dialog = nil
        isReload = false
        if accepted { try? WebViewCalls.accept(dialog.args, text: text) }
        try? dialog.deferral?.complete()
    }

    private func permissionRequested(_ args: CoreWebView2PermissionRequestedEventArgs) {
        guard let owner, let name = WebPageRules.permission(args.permissionKind) else { return }
        args.handled = true
        args.savesInProfile = false
        askingSites.insert(args.uri)
        let kept = owner.choices.permission(name, of: args.uri, profile: profile)
        if let kept, !kept || !isDrivenByAgent {
            args.state = kept ? .allow : .deny
            if kept { noteCapture([name]) }
            return
        }
        let request = (args: args, deferral: try? args.getDeferral())
        if let last = permissions.last, last.prompt.origin == args.uri, last.isAgents == isDrivenByAgent,
           WebPageRules.asksTogether(last.prompt.permissions, name, after: last.asked.duration(to: .now)) {
            let prompt = BrowserPermissionPrompt(id: owner.nextID(), origin: args.uri,
                                                 permissions: (last.prompt.permissions + [name]).sorted())
            permissions[permissions.count - 1].prompt = prompt
            permissions[permissions.count - 1].requests.append(request)
            QAEventLog.shared.write("browser: one question for \(prompt.permissions.joined(separator: " and "))")
            if permissions.count == 1 { tell(.permissionPrompt(tab: tab, prompt: prompt)) }
            return
        }
        let prompt = BrowserPermissionPrompt(id: owner.nextID(), origin: args.uri, permissions: [name])
        permissions.append(AskedPermission(prompt: prompt, isAgents: isDrivenByAgent, requests: [request]))
        if permissions.count == 1 { tell(.permissionPrompt(tab: tab, prompt: prompt)) }
    }

    private func answerPermission(_ id: Int, _ result: BrowserPermissionResult) {
        guard let asked = permissions.first, asked.prompt.id == id else { return }
        permissions.removeFirst()
        if result == .allow { noteCapture(asked.prompt.permissions) }
        if result == .block || result == .allow && !asked.isAgents {
            for name in asked.prompt.permissions {
                owner?.choices.setPermission(name, allowed: result == .allow, of: asked.prompt.origin, profile: profile)
            }
        }
        asked.answer(result == .allow ? .allow : .deny)
        guard let next = permissions.first?.prompt else { return }
        Task { [weak self] in
            guard let self, self.permissions.first?.prompt.id == next.id else { return }
            self.tell(.permissionPrompt(tab: self.tab, prompt: next))
        }
    }

    private func downloadStarting(_ args: CoreWebView2DownloadStartingEventArgs) {
        guard let owner, let operation = args.downloadOperation else { return }
        args.handled = true
        let page = owner.page(for: operation.uri, startedIn: self)
        let place = page !== self ? "its opener" : openedFor == nil ? "its page" : "its new window"
        QAEventLog.shared.write("browser: download reported on \(place)")
        page.take(args, operation, owner)
    }

    private func take(_ args: CoreWebView2DownloadStartingEventArgs, _ operation: CoreWebView2DownloadOperation,
                      _ owner: any WebPageOwner) {
        openedFor = nil
        let path = args.resultFilePath
        if refusesDownloads {
            args.cancel = true
            return tell(.remoteDownloadStopped(tab: tab, fileName: Self.fileName(of: path)))
        }
        let id = owner.nextID()
        downloads[id] = operation
        operation.bytesReceivedChanged.addHandler { [weak self] _, _ in self?.downloadMoved(id) }
        operation.stateChanged.addHandler { [weak self] _, _ in self?.downloadChanged(id) }
        tellDownload(id, operation, .started)
    }

    private func downloadMoved(_ id: Int) {
        guard let operation = downloads[id],
              (try? WebViewCalls.state(of: operation))?.state == .inProgress else { return }
        if let told = downloadsTold[id], ContinuousClock.now - told < .milliseconds(500) { return }
        tellDownload(id, operation, .inProgress)
    }

    private func downloadChanged(_ id: Int) {
        guard let operation = downloads[id], let now = try? WebViewCalls.state(of: operation) else { return }
        let state = WebPageRules.downloadState(now.state, now.reason)
        guard state != .inProgress else { return }
        downloads[id] = nil
        tellDownload(id, operation, state)
        downloadsTold[id] = nil
        if closesAfterDownloads { closeRequested() }
    }

    private static func fileName(of path: String) -> String { PathRules.windows.names(path).last ?? path }

    private func tellDownload(_ id: Int, _ operation: CoreWebView2DownloadOperation, _ state: BrowserDownload.State) {
        guard let now = try? WebViewCalls.progress(of: operation) else { return }
        downloadsTold[id] = .now
        tell(.download(tab: tab, download: BrowserDownload(
            id: id, state: state, fileName: Self.fileName(of: now.path), path: now.path,
            receivedBytes: now.received, totalBytes: max(0, now.total), url: now.address)))
    }

    private func processFailed(_ args: CoreWebView2ProcessFailedEventArgs) {
        let kind = args.processFailedKind
        failedKeyboard.failed(view, isGone: kind == .browserProcessExited || kind == .renderProcessExited)
        switch kind {
        case .browserProcessExited:
            view.allowDrop = false
            owner?.browserEnded("0x" + String(UInt32(bitPattern: args.exitCode), radix: 16, uppercase: true))
        case .renderProcessExited:
            forgetQuestions()
            isUnresponsive = false
            isLoading = false
            tellLoading()
            let crash = WebPageRules.crash(args.reason)
            tell(.pageCrashed(tab: tab, reason: crash.name, status: crash.status, code: Int(args.exitCode)))
        case .renderProcessUnresponsive:
            guard !isUnresponsive else { return }
            isUnresponsive = true
            tell(.responsiveness(tab: tab, isResponsive: false))
            waitForAnswer()
        default:
            break
        }
    }

    private func waitForAnswer() {
        guard let core else { return }
        Task { [weak self] in
            let answered = (try? await core.executeScriptAsync("0")?.get()) != nil
            guard answered, let self, self.isUnresponsive else { return }
            self.isUnresponsive = false
            self.tell(.responsiveness(tab: self.tab, isResponsive: true))
        }
    }
}

extension WebPage {
    private static let releaseAnswerWait: Duration = .seconds(3)

    private func askForRelease(_ core: CoreWebView2, urgent: Bool, allowsForm: Bool) {
        guard releaseQuestion == nil else { return }
        if let reason = signalsNow(core).refusal(urgent: urgent) { return refuseRelease(reason) }
        releaseQuestions += 1
        let question = releaseQuestions
        releaseQuestion = question
        Task { [weak self] in
            guard let answers = await self?.frames.answers(to: WebPageAnswer.script, from: core),
                  let self, self.releaseQuestion == question else { return }
            let now = self.signalsNow(core), page = answers.page.flatMap(WebPageAnswer.init)
            let frames = answers.frames.map { $0.flatMap(WebPageAnswer.init) }
            if let reason = now.refusal(urgent: urgent)
                ?? WebPageAnswer.refusal(page, frames: frames, isMuted: now.isMuted, allowsForm: allowsForm) {
                return self.refuseRelease(reason)
            }
            self.releaseQuestion = nil
            self.tell(.demotionReady(tab: self.tab))
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.releaseAnswerWait)
            guard let self, self.releaseQuestion == question else { return }
            self.refuseRelease("unanswered")
        }
    }

    private func refuseRelease(_ reason: String) {
        releaseQuestion = nil
        tell(.discardRefused(tab: tab, reason: reason))
    }

    var keepsAnswers: Bool {
        askingSites.union([address]).contains { owner?.choices.keepsAnswers(of: $0, profile: profile) == true }
    }

    func forgetAnswers() {
        for site in askingSites.union([address]) { owner?.choices.forgetAnswers(of: site, profile: profile) }
    }

    private func signalsNow(_ core: CoreWebView2) -> WebPageSignals {
        var now = signals
        now.isLoading = isLoading
        now.isMuted = (try? WebViewCalls.isMuted(core)) ?? false
        now.hasDevTools = openedDevTools
        now.mayNotify = owner?.choices.permission("notifications", of: address, profile: profile) == true
        return now
    }

    private func noteCapture(_ permissions: [String]) {
        if !Set(permissions).isDisjoint(with: ["camera", "microphone"]) { signals.isCapturing = true }
    }
}

extension WebPage: WebPagePrinting {}

extension WebPage {
    private static let printCloseTries = 10
    private static let printClosePause: Duration = .milliseconds(400)

    private static let devToolsEvents = [
        "Page.frameNavigated", "Page.frameStartedNavigating", "Page.frameStoppedLoading", "Page.loadEventFired",
        "Page.frameAttached", "Page.frameDetached", "Page.navigatedWithinDocument", "Page.fileChooserOpened",
        "Runtime.consoleAPICalled", "Runtime.exceptionThrown", "Runtime.bindingCalled", "Log.entryAdded",
        "Network.requestWillBeSent", "Network.responseReceived", "Network.requestServedFromCache",
        "Network.loadingFinished", "Network.loadingFailed",
        "Target.attachedToTarget", "Target.detachedFromTarget",
        "WebAuthn.credentialAdded", "WebAuthn.credentialAsserted", VaultPageCertificate.event,
        "Overlay.inspectNodeRequested", "Overlay.inspectModeCanceled", WebPageWatch.paintEvent
    ]

    private func followDevTools(_ core: CoreWebView2) throws {
        for name in Self.devToolsEvents + WebPagePrintWindow.events {
            guard let receiver = try core.getDevToolsProtocolEventReceiver(name) else { continue }
            let events: WebViewABI.ICoreWebView2DevToolsProtocolEventReceiver = try WebViewCalls.interface(of: receiver)
            _ = try events.add_DevToolsProtocolEventReceived { [weak self] _, args in
                guard let self, let args else { return }
                if name == WebPageWatch.paintEvent { return self.watch?.painted(args.parameterObjectAsJson) ?? () }
                if WebPagePrintWindow.events.contains(name) {
                    self.owner?.printTargetChanged(name, args.parameterObjectAsJson)
                    return
                }
                if name == "Runtime.bindingCalled", self.watch?.takesField(args.parameterObjectAsJson) == true { return }
                self.messages.add(WebPageRules.devToolsEvent(
                    name, params: args.parameterObjectAsJson, session: args.sessionId))
                if name == "Page.fileChooserOpened" {
                    self.fileChooserOpened(args.parameterObjectAsJson, session: args.sessionId)
                }
                if let words = WebPagePasskeys.words(ofEvent: name) { QAEventLog.shared.write("web page \(self.tab): \(words)") }
                if name.hasPrefix("Target.") { self.followFrame(name, args.parameterObjectAsJson) }
            }
            receivers.append(receiver)
        }
    }

    private func devTools(_ core: CoreWebView2, _ message: String) {
        guard let request = WebPageRules.devToolsRequest(message) else { return }
        let wasPlain = showsPlainPage
        noteEmulation(request)
        if let address = WebPageRules.navigatedAddress(request.method, params: request.params) { noteOpened(address) }
        if request.method == "Page.captureScreenshot" {
            guard request.session == nil else {
                watch?.willCapture()
                return ask(core, request)
            }
            if let shot = WebPageShot(request.params, ofWholeView: !showsPlainPage), showsPlainPage || seen != nil {
                return take(shot, core, request)
            }
            return capture(core, request)
        }
        if request.method == "Runtime.evaluate", followHiddenText(core, request) { return }
        if request.method.hasPrefix("WebAuthn.") {
            return ask(core, request) { [weak self] answer in self?.passkeysAnswered(request.method, succeeded: answer != nil) }
        }
        guard request.session == nil else { return ask(core, request) }
        switch WebPageCoverRule.layout(request.method, isHeld: cover.isHeld, holdsLayout: owner?.holdsLayout(tab) == true) {
        case .hold where isInSight: holdStill(core, request, isPlain: wasPlain)
        case .release: ask(core, request) { [weak self] _ in self?.uncover(core, holding: true) }
        default: ask(core, request)
        }
    }

    private func passkeysAnswered(_ method: String, succeeded: Bool) {
        if let words = passkeys.answered(method, succeeded: succeeded) { QAEventLog.shared.write("web page \(tab): \(words)") }
    }

    private func detachPasskeys() {
        guard let core, let answer = try? core.callDevToolsProtocolMethodAsync(WebPagePasskeys.detach, "{}") else { return }
        Task { [weak self] in
            let succeeded = (try? await answer.get()) != nil
            self?.passkeysAnswered(WebPagePasskeys.detach, succeeded: succeeded)
        }
    }

    private func followHiddenText(_ core: CoreWebView2, _ request: WebPageRules.DevToolsRequest) -> Bool {
        if WebPageHiddenText.hides(request.params) {
            ask(core, request) { [weak self] answer in self?.hiddenText.hid(answer ?? "") }
            return true
        }
        guard WebPageHiddenText.shows(request.params) else { return false }
        ask(core, request) { [weak self] _ in self?.hiddenText.showed() }
        return true
    }

    private var isInSight: Bool {
        !isClosed && !isParked && !isResting && view.actualWidth > 0 && view.actualHeight > 0
            && view.xamlRoot?.isHostVisible == true
    }

    private var seen: WebPageShot.Seen? {
        guard isInSight, let root = view.xamlRoot else { return nil }
        let text = TextScale.shared.value.factor
        return WebPageShot.Seen(width: view.actualWidth / text, height: view.actualHeight / text,
                                displayScale: Double(root.rasterizationScale) * text, zoomPercent: zoomPercent, emulation: emulation)
    }

    private func capture(_ core: CoreWebView2, _ request: WebPageRules.DevToolsRequest) {
        watch?.willCapture()
        let isPlain = showsPlainPage
        guard isInSight, WebPageCoverRule.changesSize(request.params, isPlain: isPlain) else { return ask(core, request) }
        Task { [weak self] in
            await self?.layCover(core, holding: false, isPlain: isPlain)
            guard self?.isClosed == false else { return }
            self?.ask(core, request) { [weak self] _ in self?.uncover(core, holding: false) }
        }
    }

    private func holdStill(_ core: CoreWebView2, _ request: WebPageRules.DevToolsRequest, isPlain: Bool) {
        Task { [weak self] in
            await self?.layCover(core, holding: true, isPlain: isPlain)
            guard self?.isClosed == false else { return }
            self?.ask(core, request) { [weak self] answer in
                if answer == nil { self?.uncover(core, holding: true) }
            }
        }
    }

    private func layCover(_ core: CoreWebView2, holding: Bool, isPlain: Bool) async {
        await cover.begin(holding: holding, over: { [weak self] in self?.isInSight == true ? self?.holder : nil }) { [weak self] in
            guard isPlain else { return await Self.preview(of: core, .jpeg) }
            self?.watch?.willCapture()
            let whole = try? await core.callDevToolsProtocolMethodAsync(
                "Page.captureScreenshot", #"{"format":"jpeg","quality":90,"optimizeForSpeed":true}"#)?.get()
            return whole.flatMap(WebPageShot.picture)
        }
    }

    private func uncover(_ core: CoreWebView2, holding: Bool) {
        cover.end(holding: holding) { [weak self] in
            await self?.zooming?.value
            _ = try? await core.callDevToolsProtocolMethodAsync("Runtime.evaluate", Self.frames(2))?.get()
        }
    }

    private static func frames(_ count: Int) -> String {
        #"{"awaitPromise":true,"returnByValue":true,"expression":"new Promise(done => { const next = left => "#
            + #"left ? requestAnimationFrame(() => next(left - 1)) : done(0); next(\#(count)) })"}"#
    }

    private static let newFrameLimit: Duration = .milliseconds(150)

    private static func hasDrawn(_ core: CoreWebView2) async -> Bool {
        await first(within: newFrameLimit) {
            try? await core.callDevToolsProtocolMethodAsync("Runtime.evaluate", frames(3))?.get()
        } != nil
    }

    private static func preview(of core: CoreWebView2, _ format: CoreWebView2CapturePreviewImageFormat) async -> Data? {
        await first(within: .seconds(1)) { await takePreview(of: core, format) }
    }

    private static func first<Value: Sendable>(within limit: Duration, _ work: @escaping @MainActor () async -> Value?) async -> Value? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Value?, Never>? = continuation
            let answer: @MainActor (Value?) -> Void = { value in
                waiting?.resume(returning: value)
                waiting = nil
            }
            Task { @MainActor in answer(await work()) }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                answer(nil)
            }
        }
    }

    private static func takePreview(of core: CoreWebView2, _ format: CoreWebView2CapturePreviewImageFormat) async -> Data? {
        let stream = WindowsComponents.memoryStream()
        defer { try? stream.close() }
        guard let taking = try? core.capturePreviewAsync(format, stream) else { return nil }
        do { try await taking.get() } catch { return nil }
        return (try? await WindowsStreams.data(of: stream)) ?? nil
    }

    private func take(_ shot: WebPageShot, _ core: CoreWebView2, _ request: WebPageRules.DevToolsRequest) {
        Task { [weak self] in
            var answer: String?
            if let self, !self.showsPlainPage {
                self.watch?.willCapture()
                answer = await self.cut(shot, core)
            } else if let self, let part = await Self.part(shot, of: core), self.willCapture(),
               let whole = try? await core.callDevToolsProtocolMethodAsync("Page.captureScreenshot", shot.whole)?.get(),
               await Self.part(shot, of: core) == part, self.showsPlainPage {
                answer = await shot.answer(part, from: whole)
            }
            guard let self, !self.isClosed else { return }
            if let answer { self.answered(WebPageRules.devToolsAnswer(request.id, result: answer)) } else { self.capture(core, request) }
        }
    }

    private func willCapture() -> Bool {
        watch?.willCapture()
        return true
    }

    private func cut(_ shot: WebPageShot, _ core: CoreWebView2) async -> String? {
        guard let seen, !hiddenText.isAny, await Self.hasDrawn(core), let part = await Self.part(shot, of: core, seen: seen),
              let whole = await Self.preview(of: core, .png),
              await Self.part(shot, of: core, seen: seen) == part, self.seen == seen, !hiddenText.isAny else { return nil }
        return await shot.answer(part, from: whole, seen: seen)
    }

    private static func part(_ shot: WebPageShot, of core: CoreWebView2, seen: WebPageShot.Seen? = nil) async -> WebPageShot.Part? {
        guard let metrics = try? await core.callDevToolsProtocolMethodAsync("Page.getLayoutMetrics", "{}")?.get() else { return nil }
        return shot.part(ofPageWith: metrics, seen: seen)
    }

    private func ask(_ core: CoreWebView2, _ request: WebPageRules.DevToolsRequest, then: @escaping (String?) -> Void = { _ in }) {
        do {
            let answer = if let session = request.session {
                try core.callDevToolsProtocolMethodForSessionAsync(session, request.method, request.params)
            } else {
                try core.callDevToolsProtocolMethodAsync(request.method, request.params)
            }
            Task { [weak self] in
                do {
                    let result = try await answer?.get() ?? ""
                    then(result)
                    self?.answered(WebPageRules.devToolsAnswer(request.id, result: result))
                } catch {
                    self?.answered(WebPageRules.devToolsFailure(request.id, message: "\(error)"))
                    then(nil)
                }
            }
        } catch {
            answered(WebPageRules.devToolsFailure(request.id, message: "\(error)"))
            then(nil)
        }
    }

    private func setDrivenByAgent(_ isDriven: Bool) {
        isDrivenByAgent = isDriven
        followChoosers()
        followPrints()
    }

    private func followPrints() {
        let follows = isUsedFromAfar || isPrinting
        guard let core, !isClosed, follows != followsPrints else { return }
        followsPrints = follows
        let call = try? core.callDevToolsProtocolMethodAsync("Target.setDiscoverTargets", WebPagePrintWindow.follow(follows))
        Task { _ = try? await call?.get() }
        if !follows { owner?.stoppedFollowingPrints() }
    }

    func askWhetherHeld(_ isHeld: @escaping @MainActor () -> Void) {
        guard let core, dialog == nil else { return }
        Task { [weak self] in
            guard let answers = await self?.frames.answers(to: WebPagePrintWindow.heldScript, from: core),
                  ([answers.page] + answers.frames).contains("true") else { return }
            isHeld()
        }
    }

    var documentTitle: String { core?.documentTitle ?? "" }

    func askPrintTitle(of target: String, _ answer: @escaping @MainActor (String) -> Void) {
        guard let core else { return }
        let call = try? core.callDevToolsProtocolMethodAsync("Target.getTargetInfo", WebPagePrintWindow.look(target))
        Task {
            guard let words = try? await call?.get(), let title = WebPagePrintWindow.title(words) else { return }
            answer(title)
        }
    }

    func closePrint(_ target: String, isOpen: @escaping @MainActor () -> Bool) {
        guard let core, let attaching = try? core.callDevToolsProtocolMethodAsync("Target.attachToTarget",
                                                                                 WebPagePrintWindow.attach(target)) else { return }
        Task {
            guard let answer = try? await attaching.get(), let session = WebPageRules.session(answer) else { return }
            func press(_ method: String, _ params: String) {
                let call = try? core.callDevToolsProtocolMethodForSessionAsync(session, method, params)
                Task { _ = try? await call?.get() }
            }
            for _ in 0..<Self.printCloseTries where isOpen() {
                press("Runtime.evaluate", WebPagePrintWindow.close)
                try? await Task.sleep(for: Self.printClosePause)
                guard isOpen() else { return }
                for type in ["rawKeyDown", "keyUp"] { press("Input.dispatchKeyEvent", WebPagePrintWindow.escape(type)) }
                try? await Task.sleep(for: Self.printClosePause)
            }
            if isOpen() { QAEventLog.shared.write("browser: a print window did not close") }
        }
    }

    private var isUsedFromAfar: Bool { isDrivenByAgent || isWatched }

    private func followChoosers() {
        let holds = isUsedFromAfar
        guard let core, !isClosed, holds != holdsChoosers else { return }
        holdsChoosers = holds
        let calls = [
            try? core.callDevToolsProtocolMethodAsync("Page.enable", "{}"),
            try? core.callDevToolsProtocolMethodAsync("Page.setInterceptFileChooserDialog", "{\"enabled\":\(holds)}")
        ]
        Task { for call in calls { _ = try? await call?.get() } }
        for session in frameSessions { holdFileChoosers(holds, inFrame: session, core) }
    }

    private func holdFileChoosers(_ holds: Bool, inFrame session: String, _ core: CoreWebView2) {
        let calls = [
            try? core.callDevToolsProtocolMethodForSessionAsync(session, "Page.enable", "{}"),
            try? core.callDevToolsProtocolMethodForSessionAsync(session, "Page.setInterceptFileChooserDialog", "{\"enabled\":\(holds)}")
        ]
        Task { for call in calls { _ = try? await call?.get() } }
    }

    private func followFrame(_ event: String, _ params: String) {
        if event == "Target.detachedFromTarget" {
            if let session = WebPageRules.session(params) { frameSessions.remove(session) }
        } else if let session = WebPageRules.frameSession(params) {
            frameSessions.insert(session)
            if holdsChoosers, let core { holdFileChoosers(true, inFrame: session, core) }
        }
    }

    private func fileChooserOpened(_ params: String, session: String) {
        guard let core, let node = WebPageRules.fileChooserNode(params) else { return }
        let session = session.isEmpty ? nil : session
        let request = "{\"backendNodeId\":\(node)}"
        let answer = if let session {
            try? core.callDevToolsProtocolMethodForSessionAsync(session, "DOM.describeNode", request)
        } else {
            try? core.callDevToolsProtocolMethodAsync("DOM.describeNode", request)
        }
        Task { [weak self] in
            let described = (try? await answer?.get()) ?? ""
            guard let self, !self.isClosed, let owner = self.owner else { return }
            let dialog = WebPageRules.fileChooser(owner.nextID(), node: described)
            self.chooser = (dialog.id, node, session)
            self.tell(.fileDialog(tab: self.tab, dialog: dialog))
        }
    }

    private func answerFileChooser(_ id: Int, _ paths: [String]?, _ core: CoreWebView2) {
        guard let chooser, chooser.id == id else { return }
        self.chooser = nil
        guard let paths, !paths.isEmpty else { return }
        let request = WebPageRules.fileInput(chooser.node, paths: paths.map { PathRules.current.nativePath($0) })
        let answer = if let session = chooser.session {
            try? core.callDevToolsProtocolMethodForSessionAsync(session, "DOM.setFileInputFiles", request)
        } else {
            try? core.callDevToolsProtocolMethodAsync("DOM.setFileInputFiles", request)
        }
        givenFiles = (id, nil)
        Task { [weak self] in
            let took = (try? await answer?.get()) != nil
            guard let self, self.givenFiles?.id == id else { return }
            self.givenFiles = (id, took)
        }
    }

    func tookFiles(_ dialog: Int) -> Bool? {
        guard let givenFiles, givenFiles.id == dialog else { return false }
        return givenFiles.took
    }

    private func answered(_ message: String) {
        messages.add(message)
    }

    private func find(_ core: CoreWebView2, _ text: String, forward: Bool, matchCase: Bool, next: Bool) {
        guard let find = finder ?? (try? WebViewCalls.find(of: core) { [weak self] in self?.tellFind() }) else { return }
        finder = find
        if next, let findOptions, findOptions == (text, matchCase) {
            if forward { try? find.findNext() } else { try? find.findPrevious() }
            return
        }
        guard !text.isEmpty, let options = try? WebViewCalls.findOptions(text, matchCase: matchCase, for: core) else {
            return stopFinding()
        }
        findOptions = (text, matchCase)
        let started = try? find.startAsync(options)
        Task { [weak self] in
            try? await started?.get()
            guard let self, let now = self.findOptions, now == (text, matchCase) else { return }
            self.tellFind()
        }
    }

    private func stopFinding() {
        guard findOptions != nil else { return }
        findOptions = nil
        try? finder?.stop()
    }

    private func tellFind() {
        guard let findOptions, let found = finder.flatMap({ try? WebViewCalls.matches(of: $0) }) else { return }
        tell(.findResult(tab: tab, result: BrowserFindResult(
            matches: max(0, found.count), activeMatch: max(0, found.active), isFinal: true,
            text: findOptions.text, matchesCase: findOptions.matchCase)))
    }

    private func zoom(_ action: BrowserZoomAction) {
        owner?.setZoom(WebPageZoom.after(action, at: zoomPercent), of: address, profile: profile)
    }

    func applySiteZoom() {
        guard let percent = owner?.zoomPercent(of: address, profile: profile), percent != zoomPercent else { return }
        zoomPercent = percent
        applyZoom()
        tell(.zoomLevel(tab: tab, percent: percent))
    }

    private func applyZoom() {
        guard let core, !isEmulated else { return }
        let size = viewport
        let call = zoomPercent == 100
            ? try? core.callDevToolsProtocolMethodAsync("Emulation.clearDeviceMetricsOverride", "{}")
            : try? core.callDevToolsProtocolMethodAsync("Emulation.setDeviceMetricsOverride", WebPageZoom.metrics(
                width: size.width, height: size.height, percent: zoomPercent))
        zooming = Task { _ = try? await call?.get() }
    }

    private func noteEmulation(_ request: WebPageRules.DevToolsRequest) {
        guard request.session == nil else { return }
        switch request.method {
        case "Emulation.setDeviceMetricsOverride": emulation = WebPageShot.Emulation(request.params)
        case "Emulation.clearDeviceMetricsOverride":
            emulation = nil
            if zoomPercent != 100 {
                Task { [weak self] in self?.applyZoom() }
            }
        default: break
        }
    }

    func textSizeChanged() {
        if isParked { applyParkedSize() }
        sizeChanged()
    }

    func sizeChanged() {
        cover.lift()
        if zoomPercent != 100, view.actualWidth > 0, view.actualHeight > 0 { applyZoom() }
    }
}
