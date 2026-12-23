import Foundation
import UWP
@preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI
import YardletAgentTools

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
        var scroll: (@MainActor (Double) -> Void)?
        var saveState: @MainActor (String) -> Void = { _ in }
        var menu: @MainActor () -> [MenuAction] = { [] }
    }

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
    private weak var panel: WinUI.Panel?
    private weak var expandedPanel: WinUI.Panel?
    fileprivate private(set) var closeDialog: (@MainActor () -> Void)?
    private var live: LivePage?
    private var opening: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var isDark = WindowsTheme.isDark
    private var isPressed = false

    init(height: Double, maximumHeight: Double, doors: Doors, load: @escaping @MainActor () async throws -> Contents) {
        self.height = height
        self.maximumHeight = maximumHeight
        self.doors = doors
        self.load = load
    }

    var isExpanded: Bool { expandedPanel != nil }

    func show(in panel: WinUI.Panel) {
        self.panel = panel
        place()
    }

    func expand(in panel: WinUI.Panel?, close: (@MainActor () -> Void)? = nil) {
        expandedPanel = panel
        closeDialog = close
        place()
    }

    private func place() {
        guard let live, let place = expandedPanel ?? panel else { return }
        live.move(to: place)
    }

    func start() {
        guard state == .idle || state == .parked else { return }
        change(to: .loading)
        opening = Task { [weak self] in
            do {
                try await self?.open()
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail("\(error)")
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
    }

    private func stop() {
        opening?.cancel()
        opening = nil
        limit?.cancel()
        limit = nil
        live = nil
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
            let bridge = MCPAppBridge(host: host, context: MCPAppHostContext(isDark: isDark, maximumHeight: Int(maximumHeight))) {
                [weak live] message in live?.post(message)
            }
            bridge.onHeight = { [weak self] in self?.reported($0) }
            live.connector = bridge
        case .visualization:
            let bridge = CodexVisualizationBridge(
                openLink: { [weak self] url in if self?.isPressed == true { self?.doors.openLink(url) } },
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
        let height = min(max(reported.rounded(.up), Self.lowestHeight), maximumHeight)
        guard height != self.height else { return }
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
        guard self.live === live, let mark = text.first else { return }
        let rest = String(text.dropFirst())
        if mark == "w" {
            if !isExpanded, let distance = Double(rest), distance.isFinite { doors.scroll?(min(max(distance, -2_000), 2_000)) }
            return
        }
        isPressed = mark == "1"
        defer { isPressed = false }
        live.connector?.receive(rest)
        live.visualization?.receive(rest)
    }

    fileprivate func open(_ address: String, from live: LivePage) {
        guard self.live === live, let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return }
        isPressed = true
        defer { isPressed = false }
        live.visualization?.open(url)
        live.connector?.receive(.object(["jsonrpc": .string("2.0"), "id": .string("yardlet-link"), "method": .string("ui/open-link"),
                                         "params": .object(["url": .string(url.absoluteString)])]))
    }

    fileprivate func fill(_ menu: CoreWebView2ContextMenuRequestedEventArgs, in environment: CoreWebView2Environment) {
        guard let items = menu.menuItems else { return }
        for index in (0..<items.size).reversed() where !Self.menuNames.contains(items.getAt(index)?.name ?? "") {
            items.removeAt(index)
        }
        let actions = doors.menu() + [MenuAction(title: L10n.string("Reload")) { [weak self] in self?.reload() }]
        if items.size > 0, let line = try? environment.createContextMenuItem("", nil, .separator) { items.append(line) }
        for action in actions {
            guard let item = try? environment.createContextMenuItem(action.title, nil, .command) else { continue }
            item.customItemSelected.addHandler { _, _ in action.action() }
            items.append(item)
        }
    }
}

@MainActor
private final class LivePage: PageInDialog {
    private static let profileName = "Views"

    private let view = WebView2()
    private let pages: MCPAppPages
    private var core: CoreWebView2?
    private var holder: WinUI.Panel?
    private weak var owner: EmbeddedPage?
    private var opened: Set<URL> = []
    private var isClosed = false
    var connector: MCPAppBridge?
    var visualization: CodexVisualizationBridge?

    init(_ contents: EmbeddedPage.Contents) {
        let script = switch contents.kind {
        case .connector: EmbeddedPageScript.connector
        case .visualization: EmbeddedPageScript.visualization
        }
        pages = MCPAppPages(scheme: "https", domain: ".invalid", html: contents.html, policy: contents.policy, script: script)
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

    private func leaveHolder() {
        var index: UInt32 = 0
        if let holder, holder.children.indexOf(view, &index) { holder.children.removeAt(index) }
        holder = nil
    }

    func prepare(in environment: CoreWebView2Environment, isDark: Bool, owner: EmbeddedPage) async throws {
        self.owner = owner
        guard let options = try environment.createCoreWebView2ControllerOptions() else { throw WebPageHostError.noPage }
        options.profileName = Self.profileName
        options.isInPrivateModeEnabled = true
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed, let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        self.core = core
        setDark(isDark)
        restrict(core)
        follow(core, in: environment)
        try core.addWebResourceRequestedFilter("https://*.invalid/*", .all, .all)
        try core.addWebResourceRequestedFilter("*", .document, .all)
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(EmbeddedPageScript.wheel)?.get()
    }

    func navigate() throws {
        try core?.navigate(pages.outerURL.absoluteString)
    }

    func setDark(_ isDark: Bool) {
        core?.profile?.preferredColorScheme = isDark ? .dark : .light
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
        EmbeddedPages.shared.focus(nil, was: self)
        leaveHolder()
        try? view.close()
    }

    private func restrict(_ core: CoreWebView2) {
        guard let settings = core.settings else { return }
        settings.areBrowserAcceleratorKeysEnabled = false
        settings.areDefaultScriptDialogsEnabled = false
        settings.areDevToolsEnabled = false
        settings.areHostObjectsAllowed = false
        settings.isBuiltInErrorPageEnabled = false
        settings.isStatusBarEnabled = false
        settings.isZoomControlEnabled = false
    }

    private func follow(_ core: CoreWebView2, in environment: CoreWebView2Environment) {
        core.webResourceRequested.addHandler { [weak self] _, args in
            if let args { self?.answer(args, in: environment) }
        }
        core.webMessageReceived.addHandler { [weak self] _, args in
            guard let self, let args, self.pages.isOuter(URL(string: args.source)), let text = try? args.tryGetWebMessageAsString()
            else { return }
            self.owner?.received(text, from: self)
        }
        core.navigationStarting.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            if !self.lets(args.uri, page: self.pages.outerURL) { args.cancel = true }
        }
        core.frameNavigationStarting.addHandler { [weak self] _, args in
            guard let self, let args, !self.lets(args.uri, page: self.pages.viewURL) else { return }
            args.cancel = true
            if args.isUserInitiated { self.owner?.open(args.uri, from: self) }
        }
        core.newWindowRequested.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            args.handled = true
            if args.isUserInitiated { self.owner?.open(args.uri, from: self) }
        }
        core.navigationCompleted.addHandler { [weak self] _, args in
            guard let self, self.connector != nil, args?.isSuccess == true else { return }
            self.owner?.loaded()
        }
        core.contextMenuRequested.addHandler { [weak self] _, args in
            if let args { self?.owner?.fill(args, in: environment) }
        }
        core.downloadStarting.addHandler { _, args in args?.cancel = true }
        core.launchingExternalUriScheme.addHandler { _, args in args?.cancel = true }
        core.permissionRequested.addHandler { _, args in args?.state = .deny }
        core.processFailed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.owner?.ended(self)
        }
        view.gotFocus.addHandler { [weak self] _, _ in EmbeddedPages.shared.focus(self, was: nil) }
        view.lostFocus.addHandler { [weak self] _, _ in EmbeddedPages.shared.focus(nil, was: self) }
    }

    private func lets(_ address: String, page: URL) -> Bool {
        guard let url = URL(string: address), page == pages.outerURL ? pages.isOuter(url) : pages.isView(url) else { return false }
        return opened.insert(page).inserted
    }

    private func answer(_ args: CoreWebView2WebResourceRequestedEventArgs, in environment: CoreWebView2Environment) {
        guard let answer = pages.answer(to: args.request.flatMap { URL(string: $0.uri) }) else {
            args.response = try? environment.createWebResourceResponse(nil, 404, "Not Found", "")
            return
        }
        guard let deferral = try? args.getDeferral() else { return }
        Task {
            let headers = answer.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
            let stream = try? await ImageActions.stream(answer.body)
            args.response = try? environment.createWebResourceResponse(stream, 200, "OK", headers)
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
    private weak var focused: LivePage?
    private var heights: [String: Double] = [:]

    var hasKeyboard: Bool { focused != nil }
    var closeDialog: (@MainActor () -> Void)? { focused?.closeDialog }

    fileprivate func focus(_ page: LivePage?, was old: LivePage?) {
        if let page { focused = page } else if focused === old { focused = nil }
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

    private func parkBeyondLimit() {
        var live = entries.filter { [.live, .loading].contains($0.page.state) }.count
        for entry in entries where live > Self.limit && !entry.isSeen && !entry.page.isExpanded {
            entry.page.park()
            live -= 1
        }
    }
}
