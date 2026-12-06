import AppKit
import SwiftUI
@preconcurrency import WebKit
import YardletAgentTools
import YardletRemote

@MainActor @Observable
final class MCPAppViewDisplay {
    var state: MCPAppViewController.State = .idle
    var height: CGFloat = 120
    var prefersBorder: Bool? = nil
    var uri: String? = nil
}

@MainActor
final class MCPAppViewController: NSObject {
    enum State: Equatable {
        case idle
        case loading
        case live
        case failed
        case parked
    }

    static let scheme = "yardlet-mcp-view"
    private static let handlerName = "yardletMCPApp"
    static let initializeLimit: Duration = .seconds(10)

    let display = MCPAppViewDisplay()
    private var state: State {
        get { display.state }
        set { if display.state != newValue { display.state = newValue } }
    }
    private var height: CGFloat {
        get { display.height }
        set { if display.height != newValue { display.height = newValue } }
    }
    weak var container: NSView? {
        didSet { attach() }
    }
    weak var expandedContainer: NSView? {
        didSet {
            attach()
            updateScrolling()
        }
    }
    private var reportedHeight: CGFloat = 0
    private(set) var webView: MCPAppWebView?
    private var bridge: MCPAppBridge?
    private var visualization: CodexVisualizationBridge?
    private var schemeHandler: MCPAppSchemeHandler?
    private var world: WKContentWorld?
    private var loading: Task<Void, Never>?
    private var isDark = false
    private var maximumHeight: CGFloat = 600
    private var restart: (@MainActor () -> Void)?
    private var sourceHTML: String?
    var expand: (@MainActor () -> Void)?
    var openFile: (@MainActor () -> Void)?

    func start(_ view: ConversationConnectorView, host: ConnectorViewHost, isDark: Bool,
               openLink: @escaping @MainActor (URL) -> Void) {
        guard state == .idle || state == .parked else { return }
        if display.uri != view.uri { display.uri = view.uri }
        self.isDark = isDark
        restart = { [weak self] in
            guard let self else { return }
            self.start(view, host: host, isDark: self.isDark, openLink: openLink)
        }
        state = .loading
        loading = Task { [weak self] in
            do {
                let (read, bridgeHost) = try await host.load(view, openLink: openLink)
                guard let self, !Task.isCancelled, self.state == .loading else { return }
                self.show(read, host: bridgeHost)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed
            }
        }
    }

    func startVisualization(_ visualization: CodexVisualization, key: String, workspace: URL?, isDark: Bool,
                            maximumHeight: CGFloat, openLink: @escaping @MainActor (URL) -> Void,
                            followUp: (@MainActor (String) -> Void)?) {
        startPage(uri: visualization.file, key: key, isDark: isDark, maximumHeight: maximumHeight, openLink: openLink,
                  followUp: followUp) { state in
            try await CodexVisualizationPage.load(file: visualization.file, workspace: workspace, state: state)
        }
    }

    func startWidget(_ widget: ConversationWidget, key: String, isDark: Bool, maximumHeight: CGFloat,
                     openLink: @escaping @MainActor (URL) -> Void, followUp: (@MainActor (String) -> Void)?) {
        sourceHTML = widget.code
        startPage(uri: WidgetToolCatalog.showWidget, key: key, isDark: isDark, maximumHeight: maximumHeight,
                  openLink: openLink, followUp: followUp) { state in
            await Task.detached(priority: .userInitiated) {
                CodexVisualizationPage(html: CodexVisualizationPage.page(widget.code, kit: nil, state: state,
                                                                          stylesheet: YardletWidgetTheme.stylesheet),
                                       policy: CodexVisualizationPage.policy)
            }.value
        }
    }

    private func startPage(uri: String, key: String, isDark: Bool, maximumHeight: CGFloat,
                           openLink: @escaping @MainActor (URL) -> Void, followUp: (@MainActor (String) -> Void)?,
                           page makePage: @escaping @Sendable (String?) async throws -> CodexVisualizationPage) {
        guard state == .idle || state == .parked else { return }
        if display.uri != uri { display.uri = uri }
        self.isDark = isDark
        self.maximumHeight = maximumHeight
        restart = { [weak self] in
            guard let self else { return }
            self.startPage(uri: uri, key: key, isDark: self.isDark, maximumHeight: maximumHeight, openLink: openLink,
                           followUp: followUp, page: makePage)
        }
        state = .loading
        let states = CodexVisualizationStates.shared
        loading = Task { [weak self] in
            do {
                let page = try await makePage(states.state(key))
                guard let self, !Task.isCancelled, self.state == .loading else { return }
                let bridge = CodexVisualizationBridge(openLink: openLink, followUp: followUp,
                                                      saveState: { states.save($0, for: key) })
                self.show(html: page.html, policy: page.policy, prefersBorder: true, bridge: .visualization(bridge))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed
            }
        }
    }

    func reload() {
        Task { [weak self] in
            guard let self else { return }
            await self.park()
            self.restart?()
        }
    }

    func retry() {
        guard state == .failed else { return }
        state = .idle
    }

    func setDark(_ isDark: Bool) {
        guard self.isDark != isDark else { return }
        self.isDark = isDark
        webView?.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        bridge?.setDark(isDark)
    }

    func park() async {
        guard state == .live || state == .loading else { return }
        loading?.cancel()
        loading = nil
        await bridge?.tearDown()
        visualization = nil
        dismantle()
        if state != .failed { state = .parked }
    }

    private func dismantle() {
        bridge = nil
        visualization = nil
        if let webView {
            webView.stopLoading()
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.removeFromSuperview()
        }
        webView = nil
        schemeHandler = nil
        world = nil
    }

    private enum PageBridge {
        case mcp(MCPAppBridge.Host)
        case visualization(CodexVisualizationBridge)
    }

    private func show(_ view: MCPAppView, host: MCPAppBridge.Host) {
        sourceHTML = view.html
        show(html: view.html, policy: view.csp.header, prefersBorder: view.prefersBorder, bridge: .mcp(host))
    }

    private func show(html: String, policy: String, prefersBorder: Bool?, bridge kind: PageBridge) {
        let outer = "host-" + UUID().uuidString.lowercased()
        let inner = "view-" + UUID().uuidString.lowercased()
        let handler = MCPAppSchemeHandler(outerHost: outer, viewHost: inner, html: html, policy: policy)
        let world = WKContentWorld.world(name: "yardlet-mcp-app-" + inner)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let controller = configuration.userContentController
        switch kind {
        case .mcp:
            controller.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: world))
        case .visualization:
            controller.addUserScript(WKUserScript(source: CodexVisualizationBridge.outerScript(handler: Self.handlerName),
                                                  injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        controller.add(MCPAppMessageHandler(self), contentWorld: world, name: Self.handlerName)
        let webView = MCPAppWebView(frame: NSRect(x: 0, y: 0, width: 600, height: height), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .clear
        webView.setValue(false, forKey: "drawsBackground")
        webView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        webView.allowedHosts = [outer, inner]
        webView.controller = self
        display.prefersBorder = prefersBorder
        self.schemeHandler = handler
        self.world = world
        self.webView = webView
        let onHeight: @MainActor (Double) -> Void = { [weak self] reported in
            guard let self else { return }
            self.reportedHeight = CGFloat(reported)
            guard self.expandedContainer == nil else { return }
            self.height = min(max(CGFloat(reported).rounded(.up), 24), self.maximumHeight)
            self.updateScrolling()
        }
        let isWaiting: @MainActor () -> Bool
        switch kind {
        case let .mcp(host):
            let bridge = MCPAppBridge(host: host, context: MCPAppHostContext(isDark: isDark, maximumHeight: Int(maximumHeight))) {
                [weak self] message in self?.post(message)
            }
            bridge.onHeight = onHeight
            self.bridge = bridge
            isWaiting = { [weak self, weak bridge] in bridge != nil && self?.bridge === bridge && bridge?.phase == .loading }
        case let .visualization(bridge):
            bridge.onHeight = onHeight
            bridge.post = { [weak self] text in self?.postToVisualization(text) }
            bridge.copy = { [weak self] text in
                guard let webView = self?.webView, webView.consumeInteraction() else { return }
                TranscriptClipboard.copy(text)
            }
            self.visualization = bridge
            isWaiting = { [weak self, weak bridge] in bridge != nil && self?.visualization === bridge && bridge?.phase == .loading }
        }
        state = .live
        attach()
        webView.load(URLRequest(url: URL(string: "\(Self.scheme)://\(outer)/")!))
        Task { [weak self] in
            try? await Task.sleep(for: Self.initializeLimit)
            guard let self, isWaiting() else { return }
            self.dismantle()
            self.state = .failed
        }
    }

    private func attach() {
        guard let webView, let place = expandedContainer ?? container else { return }
        guard webView.superview !== place else { return }
        webView.removeFromSuperview()
        webView.frame = place.bounds
        webView.autoresizingMask = [.width, .height]
        place.addSubview(webView)
    }

    private func updateScrolling() {
        webView?.passesScrollToConversation = expandedContainer == nil && reportedHeight <= maximumHeight
    }

    fileprivate func receive(_ text: String) {
        bridge?.receive(text)
        visualization?.receive(text)
    }

    private func postToVisualization(_ text: String) {
        guard let webView, let world else { return }
        webView.callAsyncJavaScript(
            "const port = window.yardletVisualizationPort; if (port) { port.postMessage(JSON.parse(message)); }",
            arguments: ["message": text], in: nil, in: world, completionHandler: nil)
    }

    private func post(_ message: ToolJSON) {
        guard let webView, let world, let data = try? JSONEncoder().encode(message) else { return }
        let text = String(decoding: data, as: UTF8.self)
        webView.callAsyncJavaScript(
            "const frame = document.getElementById('view'); if (frame && frame.contentWindow) { frame.contentWindow.postMessage(JSON.parse(message), '*'); }",
            arguments: ["message": text], in: nil, in: world, completionHandler: nil)
    }

    func fill(_ menu: NSMenu, for webView: MCPAppWebView) {
        menu.removeAllItems()
        for (title, action) in [("Copy", "copy:"), ("Paste", "paste:"), ("Select All", "selectAll:")] {
            let item = NSMenuItem(title: L10n.string(title), action: Selector(action), keyEquivalent: "")
            item.target = webView
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if expandedContainer == nil, let expand {
            menu.addItem(ActionMenuItem(L10n.string("Expand visualization"), action: expand))
        }
        if let sourceHTML {
            menu.addItem(ActionMenuItem(L10n.string("Copy HTML")) { TranscriptClipboard.copy(sourceHTML) })
        }
        if let openFile {
            menu.addItem(ActionMenuItem(L10n.string("Open file"), action: openFile))
        }
        menu.addItem(ActionMenuItem(L10n.string("Reload")) { [weak self] in self?.reload() })
    }

    private static let bridgeScript = """
    (() => {
      const frame = document.getElementById('view');
      if (!frame) { return; }
      window.addEventListener('message', (event) => {
        if (event.source !== frame.contentWindow) { return; }
        let text;
        try { text = JSON.stringify(event.data); } catch (error) { return; }
        if (typeof text !== 'string' || text.length > \(MCPAppBridge.maximumMessageLength)) { return; }
        window.webkit.messageHandlers.\(handlerName).postMessage(text);
      });
    })();
    """
}

extension MCPAppViewController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let view = webView as? MCPAppWebView else { return .cancel }
        if action.shouldPerformDownload { return .cancel }
        if let url = action.request.url, url.scheme == Self.scheme, let host = url.host,
           view.allowedHosts.contains(host), action.navigationType == .other {
            view.allowedHosts.remove(host)
            return .allow
        }
        if action.navigationType == .linkActivated, let url = action.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            bridgeOpen(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        dismantle()
        state = .failed
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            bridgeOpen(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {}

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool { false }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? { nil }

    private func bridgeOpen(_ url: URL) {
        visualization?.open(url)
        bridge?.receive(.object(["jsonrpc": .string("2.0"), "id": .string("yardlet-link"),
                                 "method": .string("ui/open-link"), "params": .object(["url": .string(url.absoluteString)])]))
    }
}

private final class MCPAppMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var controller: MCPAppViewController?

    init(_ controller: MCPAppViewController) { self.controller = controller }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
        MainActor.assumeIsolated { controller?.receive(text) }
    }
}

final class MCPAppSchemeHandler: NSObject, WKURLSchemeHandler {
    let outerHost: String
    let viewHost: String
    private let html: Data
    private let policy: String

    init(outerHost: String, viewHost: String, html: String, policy: String) {
        self.outerHost = outerHost
        self.viewHost = viewHost
        self.html = Data(html.utf8)
        self.policy = policy
    }

    var outerDocument: String {
        """
        <!doctype html><html><head><meta charset="utf-8"><style>:root{color-scheme:light dark}\
        html,body{margin:0;padding:0;height:100%;background:transparent;overflow:hidden}iframe{display:block;border:0;\
        width:100%;height:100%;background:transparent;color-scheme:light dark}</style></head><body><iframe id="view" \
        sandbox="allow-scripts allow-same-origin" src="\(MCPAppViewController.scheme)://\(viewHost)/"></iframe>\
        </body></html>
        """
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.path.isEmpty || url.path == "/" else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let body: Data
        let policy: String
        switch url.host {
        case outerHost?:
            body = Data(outerDocument.utf8)
            policy = "default-src 'none'; style-src 'unsafe-inline'; frame-src \(MCPAppViewController.scheme):; "
                + "script-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
        case viewHost?:
            body = html
            policy = self.policy
        default:
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": policy,
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff"
        ])!
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

final class MCPAppWebView: WKWebView {
    var passesScrollToConversation = true
    var allowedHosts: Set<String> = []
    weak var controller: MCPAppViewController?
    private var interaction = PageInteractionGate()

    func consumeInteraction() -> Bool {
        interaction.consume(isFrontmost: window?.isKeyWindow == true && NSApp.isActive)
    }

    override func mouseDown(with event: NSEvent) {
        interaction.record()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        interaction.record()
        super.keyDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        controller?.fill(menu, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        if passesScrollToConversation { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}

struct PageInteractionGate {
    static let window: TimeInterval = 5
    private var last = Date.distantPast

    mutating func record(at date: Date = Date()) { last = date }

    mutating func consume(isFrontmost: Bool, at date: Date = Date()) -> Bool {
        defer { last = .distantPast }
        return isFrontmost && date.timeIntervalSince(last) < Self.window
    }
}

@MainActor
final class MCPAppViewPool {
    static let shared = MCPAppViewPool()
    static let limit = 4
    static let kept = 200

    private var controllers: [String: MCPAppViewController] = [:]
    private var seen: [String] = []
    private var onScreen: Set<String> = []

    func controller(_ key: String) -> MCPAppViewController {
        if let controller = controllers[key] { return controller }
        let controller = MCPAppViewController()
        controllers[key] = controller
        if controllers.count > Self.kept, let oldest = seen.first(where: { !onScreen.contains($0) }) {
            forget(oldest)
        }
        return controller
    }

    func setOnScreen(_ key: String, _ isOnScreen: Bool) {
        if isOnScreen {
            onScreen.insert(key)
            seen.removeAll { $0 == key }
            seen.append(key)
            parkBeyondLimit()
        } else {
            onScreen.remove(key)
        }
    }

    func controllers(forTask taskID: UUID) -> [String: MCPAppViewController] {
        controllers(withPrefix: taskID.uuidString)
    }

    func controllers(withPrefix prefix: String) -> [String: MCPAppViewController] {
        controllers.filter { $0.key.hasPrefix(prefix) }
    }

    var liveCount: Int {
        controllers.values.filter { $0.display.state == .live || $0.display.state == .loading }.count
    }

    private func parkBeyondLimit() {
        var live = seen.filter {
            [.live, .loading].contains(controllers[$0]?.display.state) && controllers[$0]?.expandedContainer == nil
        }
        while live.count > Self.limit, let oldest = live.first(where: { !onScreen.contains($0) }) {
            live.removeAll { $0 == oldest }
            let controller = controllers[oldest]
            Task { await controller?.park() }
        }
    }

    private func forget(_ key: String) {
        let controller = controllers.removeValue(forKey: key)
        seen.removeAll { $0 == key }
        Task { await controller?.park() }
    }
}

final class MCPAppContainerView: ConversationOnScreenView {}

class ConversationOnScreenView: NSView {
    var onScreenChanged: (@MainActor (Bool) -> Void)?
    private(set) var isOnScreen = false
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if window != nil {
            let center = NotificationCenter.default
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                    queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.checkOnScreen() }
                })
            }
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window,
                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkOnScreen() }
            })
        }
        checkOnScreen()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        checkOnScreen()
    }

    func checkOnScreen() {
        let now = window != nil && !isHiddenOrHasHiddenAncestor && !visibleRect.intersection(bounds).isEmpty
        guard now != isOnScreen else { return }
        isOnScreen = now
        onScreenChanged?(now)
    }
}
