import Foundation
@preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI

enum WebPageHostError: LocalizedError {
    case noRuntime
    case noPage

    var errorDescription: String? {
        switch self {
        case .noRuntime: L10n.string("Yardlet's browser needs Microsoft's WebView2 Runtime, which is missing or too old on this PC.")
        case .noPage: L10n.string("WebView2 gave no page")
        }
    }
}

@MainActor
final class WebPageHost: BrowserHostConnection {
    static let runtimePage = URL(string: "https://developer.microsoft.com/microsoft-edge/webview2/")
    nonisolated private static let runtime = InstalledRuntime {
        try? CoreWebView2Environment.getAvailableBrowserVersionString()
    }
    nonisolated static var installedRuntime: String? { runtime.version }

    var eventHandler: ((BrowserHostEvent) -> Void)?
    var isLayoutHeld: @MainActor (BrowserTabID) -> Bool = { _ in false }
    let choices: WebPageSiteChoices
    let downloadFolder: String?
    private(set) var isDark = WindowsTheme.isDark
    private let folder: URL
    private let parking = WebPageParking()
    private var environment: CoreWebView2Environment?
    private var environmentFailure: String?
    private var opening: [(page: WebPage, address: String)] = []
    private var pages: [BrowserTabID: WebPage] = [:]
    private var zooms: [String: Int] = [:]
    private var certificates: Set<WebPageCertificate> = []
    private var watched: Set<BrowserTabID> = []
    private var lastID = 0
    private var lastPopup: BrowserTabID = 1 << 30
    private var isReadyTold = false
    private var hasEnded = false
    private static let cookieWriteTime: Duration = .seconds(40)
    private lazy var prints = WebPagePrints { [unowned self] in
        nextID()
    } pages: { [unowned self] in
        Array(pages.values)
    } changed: { [unowned self] in
        windowsChanged()
    }

    init(folder: URL, choices: WebPageSiteChoices, downloads: URL? = nil) throws {
        guard Self.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        self.choices = choices
        downloadFolder = downloads?.nativePath
        WindowsTheme.onChange = { [weak self] in self?.themeChanged() }
        TextScale.shared.follow(self) { [weak self] in self?.pages.values.forEach { $0.textSizeChanged() } }
        WindowsSight.shared.follow(self, repeatedly: true) { [weak self] in self?.pages.values.forEach { $0.fitSight() } }
        Task { await makeEnvironment() }
    }

    func view(of tab: BrowserTabID) -> WebView2? { pages[tab]?.view }

    func wheel(of tab: BrowserTabID) -> WebPageWheel? { pages[tab]?.wheel }

    func menu(of tab: BrowserTabID) -> WebPageMenu? { pages[tab]?.menu }

    func show(_ tab: BrowserTabID, in panel: WinUI.Panel, use: @escaping (WebPage.Use) -> Void) {
        pages[tab]?.show(in: panel, use: use)
    }

    func keepsAnswers(in tab: BrowserTabID) -> Bool { pages[tab]?.keepsAnswers == true }

    func forgetAnswers(in tab: BrowserTabID) { pages[tab]?.forgetAnswers() }

    func unsafeSite(of tab: BrowserTabID) -> String? { pages[tab]?.unsafeSite }

    func openUnsafeSite(in tab: BrowserTabID) { pages[tab]?.openUnsafeSite() }

    func needsTrust(_ tab: BrowserTabID) -> Bool { pages[tab]?.needsTrust == true }

    func signIn(of tab: BrowserTabID) -> WebPageSignIn? { pages[tab]?.signIn }

    func signInWords(for id: Int) -> WebPageSignInWords {
        pages.values.first { $0.signIn?.id == id }?.signInWords ?? WebPageSignInWords()
    }

    func keepSignInWords(_ words: WebPageSignInWords, for id: Int) {
        pages.values.first { $0.signIn?.id == id }?.keepSignInWords(words, for: id)
    }

    func answerSignIn(_ id: Int, of tab: BrowserTabID, name: String, password: String) {
        pages[tab]?.answerSignIn(id, name: name, password: password)
    }

    func deleteProfile(_ name: String) {
        pages.values.first { $0.core != nil && WebPageRules.profileName(of: $0.profile) == name }?.deleteProfile()
    }

    func forgetZoom(of profile: String) {
        zooms = zooms.filter { !$0.key.hasPrefix(profile + " ") }
    }

    private func remove(_ tab: BrowserTabID) {
        guard let page = pages.removeValue(forKey: tab) else { return }
        page.close()
        prints.forget(tab)
        stoppedFollowingPrints()
        forgetTemporary(of: page)
    }

    private func forgetTemporary(of page: WebPage) {
        let name = WebPageRules.profileName(of: page.profile)
        guard page.profile?.kind == .ephemeral,
              !pages.values.contains(where: { WebPageRules.profileName(of: $0.profile) == name }) else { return }
        choices.forget(profile: name)
        forgetZoom(of: name)
        certificates = certificates.filter { $0.profile != name }
    }

    func park(_ tab: BrowserTabID, from panel: WinUI.Panel) {
        guard let page = pages[tab], page.holder === panel else { return }
        page.park(in: parking.opened())
    }

    private func themeChanged() {
        guard isDark != WindowsTheme.isDark else { return }
        isDark = WindowsTheme.isDark
        pages.values.forEach { $0.setDark(isDark) }
    }

    func send(_ command: BrowserHostCommand) {
        guard !hasEnded else { return }
        switch command {
        case .open(let tab, let url, let viewport, let profile):
            open(tab, url, viewport, profile)
        case .openBlockedPopup(let tab, let popup):
            openBlockedPopup(popup, from: tab)
        case .importCookies(let request, let profile, let sites, let cookies):
            Task {
                let count = try? await importCookies(cookies, sites: sites, into: profile)
                received(.cookiesImported(request: request, count: count ?? -1))
            }
        case .close(let tab), .releaseBrowser(let tab):
            remove(tab)
            opening.removeAll { $0.page.tab == tab }
            if case .releaseBrowser = command { received(.browserReleased(tab: tab)) }
        case .closeChromiumWindows(let tabs):
            for page in pages.values where tabs?.contains(page.tab) ?? true { page.forgetSignIns() }
            for print in prints.targets(over: tabs) { closePrint(print.target, over: print.tab) }
        case .shutdown:
            end("shutdown")
        default:
            guard let tab = command.page else { return }
            pages[tab]?.perform(command)
        }
    }

    func watch(_ tab: BrowserTabID, isWatched: Bool) {
        if isWatched { watched.insert(tab) } else { watched.remove(tab) }
        guard let page = pages[tab] else { return }
        page.isWatched = isWatched
        if isWatched, page.isBehindHiddenWindow { page.park(in: parking.opened()) }
    }

    func tookFiles(_ dialog: Int, in tab: BrowserTabID) -> Bool? {
        guard let page = pages[tab] else { return false }
        return page.tookFiles(dialog)
    }

    func terminate() { end("terminated") }

    func waitUntilExit(timeout: Duration) -> Bool { hasEnded }

    private func end(_ reason: String) {
        guard !hasEnded else { return }
        hasEnded = true
        prints.forgetAll()
        opening = []
        let closing = pages.values
        pages = [:]
        closing.forEach { $0.close() }
        closing.forEach(forgetTemporary)
        parking.close()
        environment = nil
        eventHandler?(.terminated(reason: reason))
    }

    static func environment(in folder: URL) async throws -> CoreWebView2Environment {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let options = CoreWebView2EnvironmentOptions()
        options.language = L10n.cefBrowserLocale().locale
        options.enableTrackingPrevention = false
        guard let environment = try await CoreWebView2Environment.createWithOptionsAsync("", folder.nativePath, options)?.get() else {
            throw WebPageHostError.noPage
        }
        return environment
    }

    private func makeEnvironment() async {
        do {
            environment = try await Self.environment(in: folder)
        } catch {
            environmentFailure = error.localizedDescription
        }
        guard !hasEnded else { return }
        let waiting = opening
        opening = []
        for item in waiting { prepare(item.page, item.address) }
    }

    private func open(_ tab: BrowserTabID, _ address: String, _ viewport: BrowserViewport, _ profile: BrowserTabProfile?) {
        guard pages[tab] == nil else { return }
        let page = makePage(tab, viewport, profile)
        guard environment == nil else { return prepare(page, address) }
        opening.append((page, address))
        makeEnvironmentAgain()
    }

    private func makeEnvironmentAgain() {
        guard environment == nil, environmentFailure != nil else { return }
        environmentFailure = nil
        Task { await makeEnvironment() }
    }

    private func makePage(_ tab: BrowserTabID, _ viewport: BrowserViewport, _ profile: BrowserTabProfile?) -> WebPage {
        let page = WebPage(tab: tab, profile: profile, viewport: viewport, owner: self)
        pages[tab] = page
        page.isWatched = watched.contains(tab)
        page.park(in: parking.opened())
        return page
    }

    private func prepare(_ page: WebPage, _ address: String) {
        Task {
            guard await make(page) else { return }
            page.perform(.navigate(tab: page.tab, url: address))
            page.start()
        }
    }

    private func make(_ page: WebPage) async -> Bool {
        do {
            guard let environment else { throw WebPageHostError.noPage }
            try await page.prepare(in: environment)
            guard pages[page.tab] === page, let core = page.core else { return false }
            if !isReadyTold {
                let ready = try WebViewCalls.ready(core, in: environment)
                isReadyTold = true
                received(.ready(processID: ready.processID, engine: "WebView2 \(ready.version)", acceleratedPaint: false))
            }
        } catch {
            guard pages[page.tab] === page else { return false }
            let message = environmentFailure ?? error.localizedDescription
            remove(page.tab)
            received(.failed(message: message, tab: page.tab))
            return false
        }
        received(.opened(tab: page.tab))
        return true
    }

    private func importCookies(_ cookies: [BrowserImportedCookie], sites: [String],
                               into profile: BrowserTabProfile?) async throws -> Int {
        let name = WebPageRules.profileName(of: profile)
        let open = pages.values.first { $0.core != nil && WebPageRules.profileName(of: $0.profile) == name }
        let page = if let open { open } else { try await openForCookies(of: profile) }
        guard let core = page.core, let manager = try WebViewCalls.cookies(of: core) else { throw WebPageHostError.noPage }
        return try await WebPageCookies.replace(sites, with: cookies, in: manager)
    }

    private func openForCookies(of profile: BrowserTabProfile?) async throws -> WebPage {
        makeEnvironmentAgain()
        while environment == nil, environmentFailure == nil, !hasEnded { try await Task.sleep(for: .milliseconds(50)) }
        guard let environment, !hasEnded else { throw WebPageHostError.noPage }
        let page = makePage(nextPopupTab(), .offscreenDefault, profile), tab = page.tab
        do {
            try await page.prepare(in: environment)
        } catch {
            remove(tab)
            throw error
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.cookieWriteTime)
            self?.remove(tab)
        }
        return page
    }

    private func openBlockedPopup(_ popup: BrowserTabID, from tab: BrowserTabID) {
        guard let opener = pages[tab], let address = opener.blockedAddress(popup) else {
            return received(.blockedPopupRemoved(tab: tab, popupTab: popup))
        }
        let page = makePage(popup, opener.viewport, opener.profile)
        received(.popupOpened(tab: popup, opener: tab, url: address, background: false))
        prepare(page, address)
    }
}

extension WebPageHost: WebPageOwner {
    func received(_ event: BrowserHostEvent) { eventHandler?(event) }

    func nextID() -> Int {
        lastID += 1
        return lastID
    }

    func allows(_ certificate: WebPageCertificate) -> Bool { certificates.contains(certificate) }

    func allow(_ certificate: WebPageCertificate) { certificates.insert(certificate) }

    func hasAllowed(_ site: String, in profile: String) -> Bool {
        certificates.contains { $0.site == site && $0.profile == profile }
    }

    func holdsLayout(_ tab: BrowserTabID) -> Bool { isLayoutHeld(tab) }

    func nextPopupTab() -> BrowserTabID {
        defer { lastPopup += 1 }
        return lastPopup
    }

    func openWindow(for request: CoreWebView2NewWindowRequestedEventArgs, from opener: WebPage, background: Bool) {
        let popup = nextPopupTab(), address = request.uri.isEmpty ? "about:blank" : request.uri
        let page = makePage(popup, opener.viewport, opener.profile)
        let deferral = try? request.getDeferral()
        Task {
            defer {
                try? WebViewCalls.setHandled(request)
                try? deferral?.complete()
            }
            page.openedFor = (opener.tab, address)
            page.open(from: opener)
            received(.popupOpened(tab: popup, opener: opener.tab, url: address, background: background))
            guard pages[popup] === page, await make(page), pages[popup] === page, let core = page.core else { return }
            do {
                guard pages[opener.tab] === opener else { throw WebPageHostError.noPage }
                try WebViewCalls.open(core, for: request)
            } catch {
                page.perform(.navigate(tab: popup, url: address))
            }
            page.start()
        }
    }

    func page(for download: String, startedIn page: WebPage) -> WebPage {
        pages.values.first { $0.openedFor.map { $0 == (page.tab, download) } ?? false } ?? page
    }

    func zoomPercent(of address: String, profile: BrowserTabProfile?) -> Int {
        zooms[Self.zoomKey(address, profile)] ?? 100
    }

    func setZoom(_ percent: Int, of address: String, profile: BrowserTabProfile?) {
        zooms[Self.zoomKey(address, profile)] = percent == 100 ? nil : percent
        pages.values.forEach { $0.applySiteZoom() }
    }

    func signInsChanged() { windowsChanged() }

    func printTargetChanged(_ event: String, _ params: String) {
        if !hasEnded { prints.received(event, params) }
    }

    func stoppedFollowingPrints() {
        if !pages.values.contains(where: \.followsPrints) { prints.forgetUnnamed() }
    }

    private func closePrint(_ target: String, over tab: BrowserTabID?) {
        let page = tab.flatMap { pages[$0] } ?? pages.values.first(where: \.followsPrints)
        page?.closePrint(target) { [weak self] in self?.prints.windows[target] != nil }
    }

    private func windowsChanged() {
        guard !hasEnded else { return }
        let signIns = pages.values.compactMap { page in page.signIn.map { (kind: BrowserChromiumWindow.Kind.signIn, id: $0.id, tab: page.tab) } }
        let printing = prints.told.map { (kind: BrowserChromiumWindow.Kind.print, id: $0.id,
                                          tab: $0.tab ?? BrowserHostClient.unknownWindowTab) }
        let shown = (signIns + printing).sorted { $0.id < $1.id }
        received(.chromiumWindow(isShown: !shown.isEmpty,
                                 titles: shown.map { $0.kind == .print ? L10n.string("Print") : L10n.string("Sign in") },
                                 kinds: shown.map(\.kind.rawValue), ids: shown.map(\.id), tabs: shown.map(\.tab)))
    }

    func browserEnded(_ reason: String) { end(reason) }

    private static func zoomKey(_ address: String, _ profile: BrowserTabProfile?) -> String {
        WebPageRules.profileName(of: profile) + " " + WebPageZoom.site(of: address)
    }
}
