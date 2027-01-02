import Foundation
import UWP
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI
import YardletAgentTools

struct EmbeddedPageHeights {
    static let calm: Duration = .seconds(2)

    private var last: ContinuousClock.Instant?
    private var changes = 0

    func wait(at now: ContinuousClock.Instant) -> Duration {
        guard let last, now - last < Self.calm else { return .zero }
        let pause: Duration = changes <= 20 ? .milliseconds(33) : changes <= 40 ? .milliseconds(250) : .seconds(1)
        return max(.zero, pause - (now - last))
    }

    mutating func changed(at now: ContinuousClock.Instant) {
        if let last, now - last < Self.calm { changes += 1 } else { changes = 1 }
        last = now
    }
}

@MainActor
final class EmbeddedPage {
    enum State {
        case idle
        case loading
        case live
        case failed
        case parked
    }

    struct Contents {
        enum Kind {
            case connector(MCPAppBridge.Host)
            case visualization
        }

        let html: String
        let policy: String
        let kind: Kind
        var hasBorder = true
    }

    struct MenuAction {
        let title: String
        let action: @MainActor () -> Void
    }

    struct Doors {
        var openLink: @MainActor (URL) -> Void
        var followUp: (@MainActor (String) -> Void)?
        var scroll: (@MainActor (PageScroll) -> Void)?
        var saveState: @MainActor (String) -> Void = { _ in }
        var menu: @MainActor () -> [MenuAction] = { [] }
    }

    nonisolated static let domain = ".invalid"
    private static let lowestHeight = 24.0
    private static let answerLimit: Duration = .seconds(10)
    private static let menuNames: Set<String> = ["cut", "copy", "paste", "selectAll"]

    let maximumHeight: Double
    var doors: Doors
    private let load: @MainActor () async throws -> Contents
    private(set) var state = State.idle
    private(set) var height: Double
    private(set) var hasBorder = true
    private(set) var html: String?
    var onChange: (@MainActor () -> Void)?
    var comesBack: (@MainActor () -> Bool)?
    private weak var panel: WinUI.Panel?
    private weak var expandedPanel: WinUI.Panel?
    fileprivate private(set) var closeDialog: (@MainActor () -> Void)?
    private var live: LivePage?
    private var opening: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var isDark = WindowsTheme.isDark
    private var isPressed = false
    private var menuItems: [CoreWebView2ContextMenuItem] = []
    private var heights = EmbeddedPageHeights()
    private var nextHeight: Double?
    private var told: Double?
    private var settling: Task<Void, Never>?

    init(height: Double, maximumHeight: Double, doors: Doors, load: @escaping @MainActor () async throws -> Contents) {
        self.height = height
        self.maximumHeight = maximumHeight
        self.doors = doors
        self.load = load
        TextScale.shared.follow(self) { [weak self] in self?.fitHeight() }
    }

    var isExpanded: Bool { expandedPanel != nil }

    func show(in panel: WinUI.Panel) {
        self.panel = panel
        place()
    }

    func expand(in panel: WinUI.Panel?, close: (@MainActor () -> Void)? = nil) {
        settle()
        expandedPanel = panel
        closeDialog = close
        place()
    }

    private func place() {
        guard let live, let place = expandedPanel ?? panel else { return }
        live.move(to: place)
        live.fitSight()
    }

    func fitSight() { live?.fitSight() }

    func start() {
        guard state == .idle || state == .parked else { return }
        change(to: .loading)
        opening = Task { [weak self] in
            do {
                try await self?.open()
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(QAEventLog.masked(error))
            }
        }
    }

    private func limitTheWait() {
        limit?.cancel()
        limit = Task { [weak self] in
            try? await Task.sleep(for: Self.answerLimit)
            guard !Task.isCancelled, let self, self.state == .loading || self.live?.isWaiting == true else { return }
            self.fail("no answer")
        }
    }

    func retry() {
        guard state == .failed else { return }
        state = .idle
        start()
    }

    func reload() {
        park()
        start()
    }

    func setDark(_ isDark: Bool) {
        guard isDark != self.isDark else { return }
        self.isDark = isDark
        live?.setDark(isDark)
    }

    func park() {
        guard state == .live || state == .loading else { return }
        let closing = live
        stop()
        change(to: .parked)
        Task { await closing?.end() }
    }

    private func fail(_ reason: String) {
        QAEventLog.shared.write("embedded page: failed: \(reason)")
        let closing = live
        stop()
        change(to: .failed)
        closing?.close()
        closeDialog?()
    }

    private func stop() {
        opening?.cancel()
        opening = nil
        limit?.cancel()
        limit = nil
        settle()
        live = nil
        html = nil
        EmbeddedPages.shared.ended(self)
    }

    private func change(to state: State) {
        guard state != self.state else { return }
        self.state = state
        onChange?()
    }

    private func open() async throws {
        let contents = try await load()
        guard !Task.isCancelled, state == .loading else { return }
        html = contents.html
        limitTheWait()
        guard WebPageHost.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        let environment = try await WebPageHost.environment(in: AppBrowser.shared.root)
        guard !Task.isCancelled, state == .loading else { return }
        let live = LivePage(contents)
        self.live = live
        place()
        try await live.prepare(in: environment, isDark: isDark, owner: self)
        guard self.live === live else { return live.close() }
        hasBorder = contents.hasBorder
        connect(live, contents.kind)
        try live.navigate()
        limitTheWait()
    }

    private func connect(_ live: LivePage, _ kind: Contents.Kind) {
        switch kind {
        case var .connector(host):
            host.mayOpenLink = { [weak self] in self?.isPressed == true }
            let openLink = host.openLink
            host.openLink = { if Self.isOutside($0) { openLink($0) } }
            let bridge = MCPAppBridge(host: host, context: MCPAppHostContext(isDark: isDark, maximumHeight: Int(maximumHeight))) {
                [weak live] message in live?.post(message)
            }
            bridge.onHeight = { [weak self] in self?.reported($0) }
            live.connector = bridge
        case .visualization:
            let bridge = CodexVisualizationBridge(
                openLink: { [weak self] in if self?.isPressed == true, Self.isOutside($0) { self?.doors.openLink($0) } },
                followUp: { [weak self] text in if self?.isPressed == true { self?.doors.followUp?(text) } },
                saveState: { [weak self] in self?.doors.saveState($0) })
            bridge.onHeight = { [weak self] height in
                self?.reported(height)
                self?.loaded()
            }
            bridge.post = { [weak live] in live?.post($0) }
            bridge.copy = { [weak self] text in if self?.isPressed == true { _ = ConversationStyle.copy(text) } }
            live.visualization = bridge
        }
    }

    private func reported(_ reported: Double) {
        guard !isExpanded else { return }
        told = reported
        fitHeight()
    }

    private func fitHeight() {
        guard !isExpanded, let told else { return }
        let height = TextScale.shared.value.pageHeight(told, atLeast: Self.lowestHeight, atMost: maximumHeight)
        nextHeight = height == self.height ? nil : height
        guard nextHeight != nil, settling == nil else { return }
        let wait = heights.wait(at: .now)
        guard wait > .zero else { return settle() }
        settling = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { self?.settle() }
        }
    }

    private func settle() {
        settling?.cancel()
        settling = nil
        guard let height = nextHeight else { return }
        nextHeight = nil
        heights.changed(at: .now)
        self.height = height
        onChange?()
    }

    fileprivate func loaded() {
        guard state == .loading else { return }
        QAEventLog.shared.write("embedded page: live, \(Int(height)) high")
        change(to: .live)
    }

    fileprivate func ended(_ live: LivePage) {
        if self.live === live { fail("the page's process ended") }
    }

    fileprivate func received(_ text: String, from live: LivePage) {
        guard self.live === live else { return }
        if let scroll = PageScroll(message: text) {
            if !isExpanded { doors.scroll?(scroll) }
            return
        }
        guard let mark = text.first, mark == "0" || mark == "1" else { return }
        let rest = String(text.dropFirst())
        isPressed = mark == "1"
        defer { isPressed = false }
        live.connector?.receive(rest)
        live.visualization?.receive(rest)
    }

    nonisolated static func isOutside(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host?.lowercased() else { return false }
        return host != "invalid" && !host.hasSuffix(domain)
    }

    fileprivate func open(_ address: String, from live: LivePage) {
        guard self.live === live, let url = URL(string: address), Self.isOutside(url) else { return }
        isPressed = true
        defer { isPressed = false }
        live.visualization?.open(url)
        live.connector?.receive(.object(["jsonrpc": .string("2.0"), "id": .string("yardlet-link"), "method": .string("ui/open-link"),
                                         "params": .object(["url": .string(url.absoluteString)])]))
    }

    fileprivate func fill(_ menu: CoreWebView2ContextMenuRequestedEventArgs, in environment: CoreWebView2Environment) {
        QuietWebPage.keep(Self.menuNames, in: menu)
        menuItems = []
        guard let items = menu.menuItems else { return }
        let actions = doors.menu() + [MenuAction(title: L10n.string("Reload")) { [weak self] in self?.reload() }]
        if items.size > 0, let line = try? environment.createContextMenuItem("", nil, .separator) { items.append(line) }
        for action in actions {
            guard let item = try? environment.createContextMenuItem(action.title, nil, .command) else { continue }
            item.customItemSelected.addHandler { _, _ in action.action() }
            items.append(item)
            menuItems.append(item)
        }
    }
}

@MainActor
private final class LivePage: PageInDialog {
    private static let profileName = "Views"

    private let view = WebView2()
    private let failedKeyboard: FailedPageKeyboard
    private let pages: MCPAppPages
    private var core: CoreWebView2?
    private var holder: WinUI.Panel?
    private weak var owner: EmbeddedPage?
    private var opened: Set<URL> = []
    private var isClosed = false
    private var isResting = false
    var connector: MCPAppBridge?
    var visualization: CodexVisualizationBridge?

    init(_ contents: EmbeddedPage.Contents) {
        let script = switch contents.kind {
        case .connector: EmbeddedPageScript.connector
        case .visualization: EmbeddedPageScript.visualization
        }
        pages = MCPAppPages(scheme: "https", domain: EmbeddedPage.domain, html: contents.html, policy: contents.policy, script: script)
        failedKeyboard = FailedPageKeyboard(view)
        view.defaultBackgroundColor = UWP.Color(a: 0, r: 0, g: 0, b: 0)
        view.horizontalAlignment = .stretch
        view.verticalAlignment = .stretch
    }

    var closeDialog: (@MainActor () -> Void)? { owner?.closeDialog }

    var isWaiting: Bool { connector?.phase == .loading || visualization?.phase == .loading }

    func move(to panel: WinUI.Panel) {
        guard holder !== panel, !isClosed else { return }
        leaveHolder()
        panel.children.append(view)
        holder = panel
    }

    func fitSight() {
        let isAway = WindowsSight.shared.isAway
        guard !isClosed, let core, isAway || isResting else { return }
        let rests = isAway && (isResting || !isWaiting && !core.isDocumentPlayingAudio && view.focusState == .unfocused)
        guard rests != isResting else { return }
        isResting = rests
        view.visibility = rests ? .collapsed : .visible
        QAEventLog.shared.write("embedded page: \(rests ? "rests" : "goes on")")
    }

    private func leaveHolder() {
        var index: UInt32 = 0
        if let holder, holder.children.indexOf(view, &index) { holder.children.removeAt(index) }
        holder = nil
    }

    func prepare(in environment: CoreWebView2Environment, isDark: Bool, owner: EmbeddedPage) async throws {
        self.owner = owner
        let options = try WebViewCalls.options(profile: Self.profileName, isPrivate: true, in: environment)
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed, let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        self.core = core
        setDark(isDark)
        try QuietWebPage.restrict(core)
        try follow(core, in: environment)
        try core.addWebResourceRequestedFilter("https://*.invalid/*", .all, .all)
        try core.addWebResourceRequestedFilter("*", .document, .all)
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(EmbeddedPageScript.scrolling)?.get()
    }

    func navigate() throws {
        try core?.navigate(pages.outerURL.absoluteString)
    }

    func setDark(_ isDark: Bool) {
        if let core { try? WebViewCalls.setDark(isDark, core) }
        connector?.setDark(isDark)
    }

    func post(_ message: ToolJSON) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        post(String(decoding: data, as: UTF8.self))
    }

    func post(_ text: String) {
        try? core?.postWebMessageAsString(text)
    }

    func end() async {
        leaveHolder()
        await connector?.tearDown()
        close()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        connector = nil
        visualization = nil
        core = nil
        WebPageKeys.focusView(nil, was: self)
        leaveHolder()
        failedKeyboard.stop()
        try? view.close()
    }

    private func follow(_ core: CoreWebView2, in environment: CoreWebView2Environment) throws {
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        let page11: WebViewABI.ICoreWebView2_11 = try WebViewCalls.interface(of: core)
        _ = try page.add_WebResourceRequested { [weak self] _, args in
            if let args { self?.pages.answer(args, in: environment) }
        }
        _ = try page.add_WebMessageReceived { [weak self] _, args in
            guard let self, let args, self.pages.isOuter(URL(string: args.source)), let text = try? args.tryGetWebMessageAsString()
            else { return }
            self.owner?.received(text, from: self)
        }
        _ = try page.add_NavigationStarting { [weak self] _, args in
            guard let self, let args else { return }
            if !self.lets(args.uri, page: self.pages.outerURL) { args.cancel = true }
        }
        _ = try page.add_FrameNavigationStarting { [weak self] _, args in
            guard let self, let args, !self.lets(args.uri, page: self.pages.viewURL) else { return }
            args.cancel = true
            if args.isUserInitiated { self.owner?.open(args.uri, from: self) }
        }
        _ = try page.add_NewWindowRequested { [weak self] _, args in
            guard let self, let args else { return }
            args.handled = true
            if args.isUserInitiated { self.owner?.open(args.uri, from: self) }
        }
        _ = try page.add_NavigationCompleted { [weak self] _, args in
            guard let self, self.connector != nil, args?.isSuccess == true else { return }
            self.owner?.loaded()
        }
        _ = try page11.add_ContextMenuRequested { [weak self] _, args in
            if let args { self?.owner?.fill(args, in: environment) }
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

    private func lets(_ address: String, page: URL) -> Bool {
        guard let url = URL(string: address), page == pages.outerURL ? pages.isOuter(url) : pages.isView(url) else { return false }
        return opened.insert(page).inserted
    }
}

extension MCPAppPages {
    @MainActor
    func answer(_ args: CoreWebView2WebResourceRequestedEventArgs, in environment: CoreWebView2Environment) {
        guard let answer = answer(to: args.request.flatMap { URL(string: $0.uri) }) else {
            args.response = try? environment.createWebResourceResponse(nil, 404, "Not Found", "")
            return
        }
        guard let deferral = try? args.getDeferral() else { return }
        Task {
            let headers = answer.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
            let stream = try? await WindowsStreams.stream(answer.body)
            try? WebViewCalls.answer(environment.createWebResourceResponse(stream, 200, "OK", headers), args)
            try? deferral.complete()
        }
    }
}

@MainActor
final class EmbeddedPages {
    static let shared = EmbeddedPages()
    private static let limit = 4
    private static let unseenTime: Duration = .seconds(120)
    private static let kept = 200

    private struct Entry {
        let page: EmbeddedPage
        var isSeen: Bool
        var leaving: Task<Void, Never>?
    }

    private var entries: [Entry] = []
    private var heights: [String: Double] = [:]

    private init() {
        WindowsSight.shared.follow(self, repeatedly: true) { [weak self] in
            self?.entries.forEach { $0.page.fitSight() }
        }
    }

    func height(_ key: String) -> Double? { heights[key] }

    func keep(_ height: Double, for key: String) {
        heights[key] = height
        if heights.count > Self.kept, let first = heights.keys.first(where: { $0 != key }) { heights.removeValue(forKey: first) }
    }

    func seen(_ page: EmbeddedPage) {
        if let index = entries.firstIndex(where: { $0.page === page }) { entries.remove(at: index).leaving?.cancel() }
        entries.append(Entry(page: page, isSeen: true, leaving: nil))
        page.start()
        parkBeyondLimit()
    }

    func left(_ page: EmbeddedPage) {
        guard let index = entries.firstIndex(where: { $0.page === page }), entries[index].isSeen else { return }
        guard page.state == .live || page.state == .loading else { return _ = entries.remove(at: index) }
        entries[index].isSeen = false
        entries[index].leaving = Task { [weak page] in
            try? await Task.sleep(for: Self.unseenTime)
            guard !Task.isCancelled, let page, !page.isExpanded else { return }
            page.park()
        }
        if page.state == .loading { page.park() }
        parkBeyondLimit()
    }

    fileprivate func ended(_ page: EmbeddedPage) {
        guard let index = entries.firstIndex(where: { $0.page === page }), !entries[index].isSeen else { return }
        entries.remove(at: index).leaving?.cancel()
    }

    func parkForgotten() {
        for entry in entries where !entry.isSeen && !entry.page.isExpanded && entry.page.comesBack?() == false { entry.page.park() }
    }

    private func parkBeyondLimit() {
        var live = entries.filter { [.live, .loading].contains($0.page.state) }.count
        for entry in entries where live > Self.limit && !entry.isSeen && !entry.page.isExpanded {
            entry.page.park()
            live -= 1
        }
    }
}
