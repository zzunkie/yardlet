import AppKit
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import WebKit

extension MermaidDiagram {
    func bitmap() async -> MermaidBitmap? {
        let png = png
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return nil }
            return MermaidBitmap(image: image)
        }.value
    }

    func opaquePNG(isDark: Bool) async -> Data? {
        let png = png, size = size
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), size.width > 0 else { return nil }
            let scale = CGFloat(image.width) / size.width
            let margin = (16 * scale).rounded()
            let width = image.width + Int(margin) * 2, height = image.height + Int(margin) * 2
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.setFillColor(CGColor(gray: isDark ? 0.075 : 0.995, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: margin, y: margin, width: CGFloat(image.width), height: CGFloat(image.height)))
            return context.makeImage().flatMap { MermaidDiagrams.png($0, scale: scale) }
        }.value
    }
}

struct MermaidBitmap: @unchecked Sendable {
    let image: CGImage
}

extension MermaidDiagrams {
    static let shared = MermaidDiagrams { MermaidRenderer() }

    nonisolated static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let dpi = 72 * scale
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

@MainActor
private final class MermaidRenderer: NSObject, MermaidRendering, WKNavigationDelegate, WKUIDelegate {
    static let scheme = "yardlet-mermaid"

    private var webView: WKWebView?
    private var world: WKContentWorld?
    private var loading: Task<WKWebView?, Never>?
    private var loaded: CheckedContinuation<Bool, Never>?

    func draw(_ key: MermaidDiagrams.Key) async -> MermaidDiagrams.Result {
        guard let webView = await ready(), let world else { return .failed }
        do {
            webView.frame = NSRect(origin: .zero, size: MermaidPage.layoutSize)
            let reply = try await webView.callAsyncJavaScript(MermaidPage.renderScript, arguments: ["source": key.source, "dark": key.isDark],
                                                              in: nil, contentWorld: world)
            guard let measured = MermaidPage.Measured(reply as? [String: Any]), let pixelScale = measured.pictureScale(),
                  self.webView === webView else { return .failed }
            let size = measured.size, layout = MermaidPage.layoutSize
            webView.frame = NSRect(x: 0, y: 0, width: max(layout.width, size.width), height: max(layout.height, size.height))
            _ = try await webView.callAsyncJavaScript("return 0", arguments: [:], in: nil, contentWorld: world)
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: size)
            configuration.snapshotWidth = NSNumber(value: Double(size.width * pixelScale / max(measured.deviceScale, 1)))
            let picture = try await webView.takeSnapshot(configuration: configuration)
            guard self.webView === webView,
                  let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .failed }
            let bitmap = MermaidBitmap(image: image)
            let png = await Task.detached(priority: .userInitiated) {
                MermaidDiagrams.png(bitmap.image, scale: CGFloat(bitmap.image.width) / size.width)
            }.value
            guard let png else { return .failed }
            let diagram = MermaidDiagram(png: png, size: size)
            guard key.isOpaque else { return .diagram(diagram) }
            guard let opaque = await diagram.opaquePNG(isDark: key.isDark) else { return .failed }
            let margin = 2 * MermaidPage.opaqueMargin
            return .diagram(MermaidDiagram(png: opaque, size: CGSize(width: size.width + margin, height: size.height + margin)))
        } catch {
            return .failed
        }
    }

    private func ready() async -> WKWebView? {
        if let webView, loading == nil { return webView }
        if let loading { return await loading.value }
        let loading = Task { () -> WKWebView? in
            guard let script = await MermaidPage.script() else { return nil }
            let world = WKContentWorld.world(name: MermaidPage.worldName)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(MermaidSchemeHandler(), forURLScheme: Self.scheme)
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            configuration.preferences.isElementFullscreenEnabled = false
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            configuration.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
            let webView = WKWebView(frame: NSRect(origin: .zero, size: MermaidPage.layoutSize), configuration: configuration)
            webView.setValue(false, forKey: "drawsBackground")
            webView.underPageBackgroundColor = .clear
            webView.navigationDelegate = self
            webView.uiDelegate = self
            self.webView = webView
            self.world = world
            let didLoad = await withCheckedContinuation { continuation in
                loaded = continuation
                webView.load(URLRequest(url: URL(string: "\(Self.scheme)://diagram/")!))
            }
            guard didLoad, self.webView === webView else { return nil }
            return webView
        }
        self.loading = loading
        let webView = await loading.value
        self.loading = nil
        if webView == nil { tearDown() }
        return webView
    }

    func tearDown() {
        loaded?.resume(returning: false)
        loaded = nil
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
        }
        webView = nil
        world = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .cancel }
        guard action.request.url?.scheme == Self.scheme, action.targetFrame?.isMainFrame == true,
              loaded != nil else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume(returning: true)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(returning: false)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(returning: false)
        loaded = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        tearDown()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {}

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool { false }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? { nil }
}

private final class MermaidSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "diagram", url.path.isEmpty || url.path == "/" else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": MermaidPage.policy,
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff"
        ])!
        task.didReceive(response)
        task.didReceive(Data(MermaidPage.document().utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
