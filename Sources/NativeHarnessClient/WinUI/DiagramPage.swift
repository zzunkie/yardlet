import Foundation
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI

extension MermaidDiagrams {
    private static let renderLimit = Duration.seconds(25)
    static let shared = MermaidDiagrams(limits: Limits(render: renderLimit)) { DiagramRenderer(isForDrawings: false) }
    static let drawings = MermaidDiagrams(
        limits: Limits(keptCount: 8, sourceLength: DrawingPictures.sizeLimit * 3 / 2, render: renderLimit)
    ) {
        DiagramRenderer(isForDrawings: true)
    }
}

@MainActor
private final class DiagramRenderer: MermaidRendering {
    private let isForDrawings: Bool
    private var page: DiagramPage?

    init(isForDrawings: Bool) { self.isForDrawings = isForDrawings }

    func draw(_ key: MermaidDiagrams.Key) async -> MermaidDiagrams.Result {
        let page = page.flatMap { $0.isClosed ? nil : $0 } ?? DiagramPage(isForDrawings: isForDrawings)
        self.page = page
        let started = ContinuousClock.now
        do {
            let diagram = try await page.draw(key)
            let size = diagram.map {
                "\(Int(saturating: $0.size.width))x\(Int(saturating: $0.size.height)), \($0.png.count) bytes"
            } ?? "not one"
            QAEventLog.shared.write("diagram: \(size) after \((ContinuousClock.now - started) / .milliseconds(1)) ms")
            return diagram.map { .diagram($0) } ?? .failed
        } catch {
            QAEventLog.shared.write("diagram: no page: \(QAEventLog.masked(error))")
            page.close()
            return page.wasOpened ? .unfinished : .unavailable
        }
    }

    func tearDown() {
        guard let page else { return }
        page.close()
        self.page = nil
        QAEventLog.shared.write("diagram: page closed")
    }
}

@MainActor
private final class DiagramPage {
    private static let profileName = "Diagrams"
    private static let longestSide: CGFloat = 16_000

    private let isForDrawings: Bool
    private let view = WebView2()
    private let parking = WebPageParking()
    private var core: CoreWebView2?
    private var world: Int?
    private var isOpaque = false
    private var loaded: CheckedContinuation<Bool, Never>?
    private(set) var isClosed = false
    private(set) var wasOpened = false

    init(isForDrawings: Bool) { self.isForDrawings = isForDrawings }

    func draw(_ key: MermaidDiagrams.Key) async throws -> MermaidDiagram? {
        if world == nil { try await open() }
        guard let core, let world else { throw WebPageHostError.noPage }
        let layout = MermaidPage.layoutSize
        try await setSize(layout, scale: MermaidPage.pictureScale, of: core)
        let script = isForDrawings ? DrawingPictures.script : MermaidPage.renderScript
        let reply = try await call(core, "Runtime.callFunctionOn", await Self.rendering(key, by: script, in: world))
        guard let result = (Self.fields(reply)["result"] as? [String: Any])?["value"] as? [String: Any] else {
            throw WebPageHostError.noPage
        }
        guard let measured = MermaidPage.Measured(result),
              let scale = measured.pictureScale(longestSide: Self.longestSide) else { return nil }
        let margin = key.isOpaque ? MermaidPage.opaqueMargin : 0
        let size = CGSize(width: measured.size.width + 2 * margin, height: measured.size.height + 2 * margin)
        if key.isOpaque || isOpaque { try await setBackground(key, of: core, in: world) }
        try await setSize(CGSize(width: max(layout.width, size.width), height: max(layout.height, size.height)), scale: scale, of: core)
        let shot = try await call(core, "Page.captureScreenshot", [
            "format": "png", "captureBeyondViewport": true,
            "clip": ["x": 0, "y": 0, "width": Double(size.width), "height": Double(size.height), "scale": 1]
        ])
        let enlarged = (result["enlarged"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
        let shown = isForDrawings ? DrawingPictures.size(of: size, enlarged: enlarged) : size
        guard let png = await Self.picture(in: shot) else { throw WebPageHostError.noPage }
        return MermaidDiagram(png: png, size: shown)
    }

    private func setBackground(_ key: MermaidDiagrams.Key, of core: CoreWebView2, in world: Int) async throws {
        isOpaque = key.isOpaque
        _ = try await call(core, "Runtime.callFunctionOn", [
            "functionDeclaration": "function(margin, color) {\(MermaidPage.backgroundScript)}",
            "arguments": [["value": Double(key.isOpaque ? MermaidPage.opaqueMargin : 0)],
                          ["value": key.isOpaque ? MermaidPage.background(isDark: key.isDark) : "transparent"]],
            "executionContextId": world, "returnByValue": true
        ])
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        world = nil
        core = nil
        finishLoading(false)
        try? view.close()
        parking.close()
    }

    private func open() async throws {
        guard WebPageHost.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        let environment = try await WebPageHost.environment(in: AppBrowser.shared.root)
        guard !isClosed else { throw WebPageHostError.noPage }
        let options = try WebViewCalls.options(profile: Self.profileName, isPrivate: true, in: environment)
        view.width = Double(MermaidPage.layoutSize.width)
        view.height = Double(MermaidPage.layoutSize.height)
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        view.isTabStop = false
        parking.opened().children.append(view)
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed, let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        self.core = core
        try restrict(core)
        let isLoaded = await withCheckedContinuation { continuation in
            loaded = continuation
            do {
                try core.navigateToString(MermaidPage.document(statesPolicy: true))
            } catch {
                finishLoading(false)
            }
        }
        guard isLoaded, !isClosed else { throw WebPageHostError.noPage }
        try await readScript(into: core)
    }

    private func readScript(into core: CoreWebView2) async throws {
        let tree = Self.fields(try await call(core, "Page.getFrameTree", [:]))["frameTree"] as? [String: Any]
        guard let frame = (tree?["frame"] as? [String: Any])?["id"] as? String else { throw WebPageHostError.noPage }
        let made = try await call(core, "Page.createIsolatedWorld", ["frameId": frame, "worldName": MermaidPage.worldName])
        guard let world = Self.fields(made)["executionContextId"] as? Int else { throw WebPageHostError.noPage }
        if !isForDrawings {
            guard let reading = await Self.reading(in: world) else { throw WebPageHostError.noPage }
            _ = try await call(core, "Runtime.evaluate", reading)
        }
        _ = try await call(core, "Emulation.setDefaultBackgroundColorOverride", ["color": ["r": 0, "g": 0, "b": 0, "a": 0]])
        guard !isClosed else { throw WebPageHostError.noPage }
        self.world = world
        wasOpened = true
    }

    private func restrict(_ core: CoreWebView2) throws {
        let settings = try WebViewCalls.restrict(core)
        try settings.put_AreDefaultContextMenusEnabled(false)
        try settings.put_AreDevToolsEnabled(false)
        try settings.put_IsWebMessageEnabled(false)
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        let page4: WebViewABI.ICoreWebView2_4 = try WebViewCalls.interface(of: core)
        let page18: WebViewABI.ICoreWebView2_18 = try WebViewCalls.interface(of: core)
        _ = try page.add_NavigationStarting { [weak self] _, args in
            if self?.loaded == nil { args?.cancel = true }
        }
        _ = try page.add_NavigationCompleted { [weak self] _, args in self?.finishLoading(args?.isSuccess == true) }
        _ = try page.add_NewWindowRequested { _, args in args?.handled = true }
        _ = try page4.add_DownloadStarting { _, args in args?.cancel = true }
        _ = try page18.add_LaunchingExternalUriScheme { _, args in args?.cancel = true }
        _ = try page.add_PermissionRequested { _, args in args?.state = .deny }
        _ = try page.add_ProcessFailed { [weak self] _, args in
            if WebPageRules.endsPage(args?.processFailedKind) { self?.close() }
        }
    }

    private func finishLoading(_ isLoaded: Bool) {
        loaded?.resume(returning: isLoaded)
        loaded = nil
    }

    private func setSize(_ size: CGSize, scale: CGFloat, of core: CoreWebView2) async throws {
        _ = try await call(core, "Emulation.setDeviceMetricsOverride", [
            "width": Int(saturating: size.width), "height": Int(saturating: size.height),
            "deviceScaleFactor": Double(scale), "mobile": false
        ])
    }

    private func call(_ core: CoreWebView2, _ method: String, _ parameters: [String: Any]) async throws -> String {
        try await call(core, method, Self.text(parameters))
    }

    private func call(_ core: CoreWebView2, _ method: String, _ parameters: String) async throws -> String {
        guard !isClosed else { throw WebPageHostError.noPage }
        return try await core.callDevToolsProtocolMethodAsync(method, parameters)?.get() ?? ""
    }

    private nonisolated static func text(_ fields: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: fields)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func fields(_ reply: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] ?? [:]
    }

    @concurrent private nonisolated static func rendering(_ key: MermaidDiagrams.Key, by script: String, in world: Int) async -> String {
        text([
            "functionDeclaration": "async function(source, dark) {\(script)}",
            "arguments": [["value": key.source], ["value": key.isDark]],
            "executionContextId": world, "awaitPromise": true, "returnByValue": true
        ])
    }

    @concurrent private nonisolated static func reading(in world: Int) async -> String? {
        await MermaidPage.script().map { text(["expression": $0 + "\n;0", "contextId": world, "returnByValue": true]) }
    }

    private struct Shot: Decodable {
        let data: Data
    }

    @concurrent private nonisolated static func picture(in reply: String) async -> Data? {
        try? JSONDecoder().decode(Shot.self, from: Data(reply.utf8)).data
    }
}
