import AppKit
@preconcurrency import WebKit
import YardletAgentTools
import YardletRemote

@MainActor
final class WidgetSnapshotRenderer: NSObject {
    static let width = ParityTheme.conversationColumnWidth(in: ParityTheme.contentWidth)
    static let maximumHeight = CodexVisualizationView.maximumHeight
    static let timeLimit = WidgetReadings.timeLimit
    nonisolated static let maximumImageBytes = WidgetReadings.maximumImageBytes
    static let maximumReportedHeight = WidgetReadings.maximumHeight

    private static let handlerName = "yardletWidgetSnapshot"

    private let timeLimit: Duration
    private(set) var webView: WKWebView?
    private var window: NSWindow?
    private var schemeHandler: MCPAppSchemeHandler?
    private var world: WKContentWorld?
    private var allowedHosts: Set<String> = []
    private var isLoaded = false
    private var readings = WidgetReadings()
    private var settling: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var ready: CheckedContinuation<Bool, Never>?
    private var snapshot: SnapshotOnce?

    init(timeLimit: Duration = WidgetSnapshotRenderer.timeLimit) {
        self.timeLimit = timeLimit
    }

    static func appAppearance(in defaults: UserDefaults = .yardlet) -> (isDark: Bool, background: NSColor) {
        let isDark: Bool = switch defaults.string(forKey: YardletPreferenceKeys.appearance)
            .flatMap(YardletAppearancePreference.init(rawValue:)) {
        case .dark?: true
        case .light?: false
        case .system?, nil: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        let mode: ThemeMode = isDark ? .dark : .light
        let background = MacColorTheme.current(in: defaults)[mode].background?.nsColor ?? ThemeSurface.canvas.native(in: mode)
        return (isDark, background)
    }

    func render(_ code: String, isDark: Bool, background: NSColor? = nil) async -> WidgetRender? {
        guard webView == nil else { return nil }
        let start = ContinuousClock.now
        let html = await Task.detached(priority: .userInitiated) {
            CodexVisualizationPage.page(code, kit: nil, state: nil, stylesheet: YardletWidgetTheme.stylesheet)
        }.value
        defer { dismantle() }
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            load(html, isDark: isDark)
            guard await settled(), let webView, let height = readings.height else { return nil }
            let shown = CGFloat(min(max(height.rounded(.up), 24), Double(Self.maximumHeight)))
            setSize(NSSize(width: Self.width, height: shown))
            let remaining = timeLimit - (ContinuousClock.now - start)
            let canvas = background ?? ThemeSurface.canvas.native(in: isDark ? .dark : .light)
            let jpeg = await picture(of: webView, height: shown, background: canvas,
                                     within: max(remaining, .milliseconds(500)))
            guard !Task.isCancelled else { return nil }
            return WidgetRender(width: Int(Self.width), height: Int(height.rounded(.up)),
                                maximumHeight: Int(Self.maximumHeight), isDark: isDark, errors: readings.errors,
                                errorCount: readings.errorCount, jpeg: jpeg)
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(false) }
        }
    }

    private func load(_ html: String, isDark: Bool) {
        let pages = MCPAppPages(scheme: MCPAppViewController.scheme, html: html, policy: CodexVisualizationPage.policy)
        let handler = MCPAppSchemeHandler(pages)
        let world = WKContentWorld.world(name: "yardlet-widget-snapshot-" + UUID().uuidString.lowercased())
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: MCPAppViewController.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let controller = configuration.userContentController
        let script = CodexVisualizationBridge.outerScript(receiver: "window.webkit.messageHandlers." + Self.handlerName)
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        controller.addUserScript(WKUserScript(source: WidgetReadings.errorScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
        controller.add(WidgetSnapshotMessageHandler(self), contentWorld: world, name: Self.handlerName)
        let size = NSSize(width: Self.width, height: 600)
        let webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = webView.appearance
        window.contentView = webView
        allowedHosts = pages.hosts
        schemeHandler = handler
        self.world = world
        self.webView = webView
        self.window = window
        webView.load(URLRequest(url: pages.outerURL))
    }

    private func settled() async -> Bool {
        let limit = timeLimit
        deadline = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self else { return }
            self.finish(self.isLoaded && self.readings.height != nil)
        }
        return await withCheckedContinuation { continuation in
            if webView == nil { continuation.resume(returning: false) } else { ready = continuation }
        }
    }

    private func settleIfReady() {
        guard isLoaded, readings.height != nil, ready != nil else { return }
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: WidgetReadings.quietPeriod)
            guard !Task.isCancelled else { return }
            self?.finish(true)
        }
    }

    private func finish(_ isReady: Bool) {
        settling?.cancel()
        settling = nil
        deadline?.cancel()
        deadline = nil
        let continuation = ready
        ready = nil
        continuation?.resume(returning: isReady)
        if !isReady { dismantle() }
    }

    fileprivate func receive(_ text: String) {
        if readings.receive(text) { settleIfReady() }
    }

    private func setSize(_ size: NSSize) {
        window?.setContentSize(size)
        webView?.frame = NSRect(origin: .zero, size: size)
    }

    private func picture(of webView: WKWebView, height: CGFloat, background: NSColor, within limit: Duration) async -> Data? {
        let once = SnapshotOnce()
        snapshot = once
        let image: NSImage? = await withCheckedContinuation { continuation in
            once.continuation = continuation
            once.timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.finish(nil)
            }
            let configuration = WKSnapshotConfiguration()
            configuration.rect = NSRect(x: 0, y: 0, width: Self.width, height: height)
            configuration.afterScreenUpdates = true
            webView.takeSnapshot(with: configuration) { image, _ in
                MainActor.assumeIsolated { once.finish(image) }
            }
        }
        if snapshot === once { snapshot = nil }
        var rect = NSRect(x: 0, y: 0, width: Self.width, height: height)
        guard !Task.isCancelled, let image, let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let color = background.usingColorSpace(.sRGB)?.cgColor else { return nil }
        let size = CGSize(width: Self.width, height: height)
        return await Task.detached(priority: .userInitiated) {
            Self.jpeg(source, size: size, background: color)
        }.value
    }

    nonisolated static func jpeg(_ image: CGImage, size: CGSize, background: CGColor) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        for (scale, quality) in WidgetReadings.pictures {
            let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(background)
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            let data = NSMutableData()
            guard let drawn = context.makeImage(),
                  let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, drawn,
                                       [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if data.length <= maximumImageBytes { return data as Data }
        }
        return nil
    }

    private func dismantle() {
        snapshot?.finish(nil)
        snapshot = nil
        settling?.cancel()
        settling = nil
        deadline?.cancel()
        deadline = nil
        if let webView {
            webView.stopLoading()
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            webView.configuration.userContentController.removeAllUserScripts()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.removeFromSuperview()
        }
        window?.contentView = nil
        window?.close()
        window = nil
        webView = nil
        schemeHandler = nil
        world = nil
    }
}

extension WidgetSnapshotRenderer: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .cancel }
        if let url = action.request.url, url.scheme == MCPAppViewController.scheme, let host = url.host,
           allowedHosts.contains(host), action.navigationType == .other {
            allowedHosts.remove(host)
            return .allow
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        settleIfReady()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(false)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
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
}

@MainActor
private final class SnapshotOnce {
    var continuation: CheckedContinuation<NSImage?, Never>?
    var timer: Task<Void, Never>?

    func finish(_ image: NSImage?) {
        timer?.cancel()
        timer = nil
        continuation?.resume(returning: image)
        continuation = nil
    }
}

private final class WidgetSnapshotMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var renderer: WidgetSnapshotRenderer?

    init(_ renderer: WidgetSnapshotRenderer) { self.renderer = renderer }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
        MainActor.assumeIsolated { renderer?.receive(text) }
    }
}
