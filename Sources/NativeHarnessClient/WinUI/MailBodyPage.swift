import Foundation
import UWP
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailBodyPage {
    struct Doors {
        var openLink: @MainActor (URL) -> Void
        var scroll: @MainActor (PageScroll) -> Void
        var takeKey: @MainActor (WindowsKeyChord, Bool) -> Bool = { _, _ in false }
    }

    private static let shortest = 40.0
    private static let tallest = 40_000.0
    static let paper = ThemeColor(light: .gray(1), dark: .gray(1))
    static let ink = ThemeColor(light: .ink(0.85), dark: .ink(0.85))

    let view = Border()
    fileprivate let doors: Doors
    private let html: String
    private let text: String
    private let slot = Grid()
    private(set) var showsRemoteContent: Bool
    private var live: LiveMailPage?
    private var words: MailWords?
    private var opening: Task<Void, Never>?
    private var sheet: MailPaper?
    private var reading: Task<Void, Never>?
    private var told: Double?
    var onPlain: @MainActor () -> Void = {}

    init(html: String, text: String, loadsImages: Bool = false, doors: Doors) {
        self.html = html
        self.text = text
        self.doors = doors
        showsRemoteContent = loadsImages
        view.background = Self.paper.brush
        let look = MailLook.current
        view.cornerRadius = ConversationStyle.corners(look.paperRadius)
        view.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        if look.isDesign {
            padPaper()
            WindowsTheme.followColors(self) { [weak self] in
                Task { @MainActor in self?.padPaper() }
            }
        }
        slot.height = Self.shortest
        view.child = slot
        try? AutomationProperties.setName(view, L10n.string("Message"))
        view.loaded.addHandler { [weak self] _, _ in self?.open() }
        TextScale.shared.follow(self) { [weak self] in self?.fitHeight() }
        read()
    }

    private func padPaper() {
        let page = WindowsTheme.canvas.color, isWhite = page.r == 255 && page.g == 255 && page.b == 255
        view.padding = DesignParts.even(MailLook.paperPadding(isWhitePage: isWhite))
    }

    var mayHaveRemoteContent: Bool { sheet?.hasRemoteContent ?? true }

    func show(images: Bool) {
        guard images != showsRemoteContent else { return }
        showsRemoteContent = images
        read()
    }

    private func read() {
        reading?.cancel()
        reading = nil
        let html = html, allowed = showsRemoteContent
        guard !MailPaper.isSmall(html) else { return take(MailPaper(html, allowsRemoteContent: allowed)) }
        reading = Task { [weak self] in
            guard let paper = try? await MailPaper.reading(html, allowsRemoteContent: allowed), !Task.isCancelled else { return }
            self?.reading = nil
            self?.take(paper)
        }
    }

    private func take(_ paper: MailPaper) {
        guard paper.allowsRemoteContent == showsRemoteContent else { return }
        sheet = paper
        live?.show(paper)
        if !paper.hasRemoteContent { onPlain() }
    }

    func close() {
        reading?.cancel()
        reading = nil
        opening?.cancel()
        opening = nil
        live?.close()
        live = nil
        words?.close()
        words = nil
        slot.children.clear()
    }

    private func open() {
        guard live == nil, opening == nil else { return }
        opening = Task { [weak self] in
            do {
                try await self?.makeLive()
            } catch {
                guard !Task.isCancelled else { return }
                self?.showText(QAEventLog.masked(error))
            }
            if !Task.isCancelled { self?.opening = nil }
        }
    }

    private func makeLive() async throws {
        guard WebPageHost.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        let environment = try await WebPageHost.environment(in: AppBrowser.shared.root)
        guard !Task.isCancelled else { return }
        slot.children.clear()
        let page = LiveMailPage(owner: self)
        live = page
        slot.children.append(page.view)
        try await page.prepare(in: environment)
        guard live === page else { return page.close() }
        if let sheet, sheet.allowsRemoteContent == showsRemoteContent { page.show(sheet) } else if reading == nil { read() }
    }

    private func showText(_ reason: String) {
        QAEventLog.shared.write("mail page: shown as text: \(reason)")
        live?.close()
        live = nil
        slot.children.clear()
        slot.height = .nan
        words?.close()
        let words = MailWords(text, color: Self.ink)
        self.words = words
        slot.children.append(words.view)
    }

    fileprivate func fit(_ height: Double) {
        told = height
        fitHeight()
    }

    private func fitHeight() {
        guard let told, live != nil else { return }
        slot.height = TextScale.shared.value.pageHeight(told, atLeast: Self.shortest, atMost: Self.tallest)
    }

    fileprivate func ended(_ page: LiveMailPage) {
        if live === page { showText("the page's process ended") }
    }
}

@MainActor
private final class LiveMailPage: PageWithOwnKeys {
    private static let profileName = "Mail"
    private static let host = "mail.invalid"
    private static let address = "http://\(host)/"
    private static let menuNames: Set<String> = ["copy", "selectAll", "copyLinkLocation"]
    private static let linkSchemes: Set<String> = ["http", "https", "mailto"]

    let view = WebView2()
    private let failedKeyboard: FailedPageKeyboard
    private weak var owner: MailBodyPage?
    private var core: CoreWebView2?
    private var document = Data()
    private var headers = ""
    private var allowsRemoteContent = false
    private var isExpected = false
    private var isReady = false
    private var isClosed = false

    init(owner: MailBodyPage) {
        self.owner = owner
        failedKeyboard = FailedPageKeyboard(view)
        view.defaultBackgroundColor = UWP.Color(a: 255, r: 255, g: 255, b: 255)
        view.horizontalAlignment = .stretch
        view.verticalAlignment = .stretch
    }

    func prepare(in environment: CoreWebView2Environment) async throws {
        let options = try WebViewCalls.options(profile: Self.profileName, isPrivate: true, in: environment)
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed, let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        self.core = core
        try WebViewCalls.setDark(false, core)
        try QuietWebPage.restrict(core)
        try follow(core, in: environment)
        try core.addWebResourceRequestedFilter("*", .all, .all)
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(MailPageScript.page)?.get()
        isReady = !isClosed
    }

    func show(_ paper: MailPaper) {
        guard isReady, !isClosed else { return }
        allowsRemoteContent = paper.allowsRemoteContent
        document = paper.document
        headers = ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store", "Referrer-Policy: no-referrer",
                   "Content-Security-Policy: " + MailHTMLDocument.policy(allowsRemoteContent: paper.allowsRemoteContent)]
            .joined(separator: "\r\n")
        isExpected = true
        try? core?.navigate(Self.address)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        core = nil
        WebPageKeys.focusView(nil, was: self)
        failedKeyboard.stop()
        try? view.close()
    }

    func takes(_ chord: WindowsKeyChord, isHeld: Bool) -> Bool { owner?.doors.takeKey(chord, isHeld) ?? false }

    private func follow(_ core: CoreWebView2, in environment: CoreWebView2Environment) throws {
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        let page11: WebViewABI.ICoreWebView2_11 = try WebViewCalls.interface(of: core)
        _ = try page.add_WebResourceRequested { [weak self] _, args in
            if let args { self?.answer(args, in: environment) }
        }
        _ = try page.add_WebMessageReceived { [weak self] _, args in
            guard let self, let args, args.source.hasPrefix(Self.address), let text = try? args.tryGetWebMessageAsString()
            else { return }
            self.received(text)
        }
        _ = try page.add_NavigationStarting { [weak self] _, args in
            guard let self, let args else { return }
            if self.isExpected, args.uri == Self.address { return self.isExpected = false }
            args.cancel = true
            if args.isUserInitiated { self.open(args.uri) }
        }
        _ = try page.add_FrameNavigationStarting { _, args in args?.cancel = true }
        _ = try page.add_NewWindowRequested { [weak self] _, args in
            guard let args else { return }
            args.handled = true
            if args.isUserInitiated { self?.open(args.uri) }
        }
        _ = try page11.add_ContextMenuRequested { _, args in
            guard let args else { return }
            QuietWebPage.keep(Self.menuNames, in: args)
            if args.menuItems?.size == 0 { args.handled = true }
        }
        _ = try page.add_ProcessFailed { [weak self] _, args in
            guard let self else { return }
            let isGone = WebPageRules.endsPage(args?.processFailedKind)
            self.failedKeyboard.failed(self.view, isGone: isGone)
            if isGone { self.owner?.ended(self) }
        }
        view.gotFocus.addHandler { [weak self] _, _ in WebPageKeys.focusView(self, was: nil) }
        view.lostFocus.addHandler { [weak self] _, _ in WebPageKeys.focusView(nil, was: self) }
    }

    private func answer(_ args: CoreWebView2WebResourceRequestedEventArgs, in environment: CoreWebView2Environment) {
        guard let address = args.request?.uri else { return }
        if address == Self.address, args.resourceContext == .document {
            guard let deferral = try? args.getDeferral() else { return }
            let document = document, headers = headers
            Task {
                let stream = try? await WindowsStreams.stream(document)
                try? WebViewCalls.answer(environment.createWebResourceResponse(stream, 200, "OK", headers), args)
                try? deferral.complete()
            }
            return
        }
        let url = URL(string: address)
        guard !["data", "blob", "about"].contains(url?.scheme?.lowercased() ?? "") else { return }
        if !allowsRemoteContent || args.resourceContext == .document || url?.host?.lowercased() == Self.host {
            args.response = try? environment.createWebResourceResponse(nil, 403, "Blocked", "")
        }
    }

    private func received(_ text: String) {
        if let scroll = PageScroll(message: text) {
            owner?.doors.scroll(scroll)
            return
        }
        guard text.first == "h", let height = Double(text.dropFirst()), height.isFinite else { return }
        owner?.fit(height)
    }

    private func open(_ address: String) {
        guard let url = URL(string: address), Self.linkSchemes.contains(url.scheme?.lowercased() ?? ""),
              url.host?.lowercased() != Self.host else { return }
        QAEventLog.shared.write("mail page: a link to \(url.scheme ?? "")")
        owner?.doors.openLink(url)
    }
}
