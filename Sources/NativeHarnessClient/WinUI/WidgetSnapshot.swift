import Foundation
import UWP
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI
import YardletAgentTools
import YardletRemote

@MainActor
final class WidgetSnapshot {
    static let width = WindowsTheme.conversationColumnWidth
    static let maximumHeight = EmbeddedPageBlock.maximumHeight
    private static let profileName = "Widget pictures"
    private static let firstHeight = 600.0
    private static let openingTime: Duration = .seconds(10)
    private static let pictureTime: Duration = .milliseconds(500)
    private static var last: Task<WidgetRender?, Never>?

    private let view = WebView2()
    private let parking = WebPageParking()
    private var pages: MCPAppPages?
    private var opened: Set<URL> = []
    private var core: CoreWebView2?
    private var readings = WidgetReadings()
    private var isLoaded = false
    private var isClosed = false
    private var ready: CheckedContinuation<Bool, Never>?
    private var settling: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    static func render(_ code: String) async -> WidgetRender? {
        let before = last
        let task = Task { @MainActor in
            _ = await before?.value
            return await WidgetSnapshot().render(code)
        }
        last = task
        return await task.value
    }

    private func render(_ code: String) async -> WidgetRender? {
        let html = await Task.detached(priority: .userInitiated) {
            CodexVisualizationPage.page(code, kit: nil, state: nil, stylesheet: YardletWidgetTheme.stylesheet)
        }.value
        let isDark = WindowsTheme.isDark
        let began = ContinuousClock.now
        defer { close() }
        guard await settled(html, isDark: isDark), let core, let height = readings.height else {
            QAEventLog.shared.write("widget picture: the page did not settle")
            return nil
        }
        let shown = min(max(height.rounded(.up), 24), Self.maximumHeight)
        let left = max(WidgetReadings.timeLimit - (ContinuousClock.now - began), Self.pictureTime)
        let jpeg = await within(left) { try await Self.picture(of: core, height: shown) }
        QAEventLog.shared.write("widget picture: \(Int(Self.width))x\(Int(shown)), \(jpeg?.count ?? 0) bytes, "
            + "\(readings.errorCount) errors after \((ContinuousClock.now - began) / .milliseconds(1)) ms")
        return WidgetRender(width: Int(Self.width), height: Int(height.rounded(.up)), maximumHeight: Int(Self.maximumHeight),
                            isDark: isDark, errors: readings.errors, errorCount: readings.errorCount, jpeg: jpeg)
    }

    private func settled(_ html: String, isDark: Bool) async -> Bool {
        wait(Self.openingTime)
        Task {
            do {
                try await open(html, isDark: isDark)
                if ready != nil { wait(WidgetReadings.timeLimit) }
            } catch {
                QAEventLog.shared.write("widget picture: no page: \(QAEventLog.masked(error))")
                finish(false)
            }
        }
        return await withCheckedContinuation { ready = $0 }
    }

    private func wait(_ time: Duration) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self else { return }
            self.finish(self.isLoaded && self.readings.height != nil)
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
        ready?.resume(returning: isReady)
        ready = nil
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        finish(false)
        core = nil
        try? view.close()
        parking.close()
    }

    private func open(_ html: String, isDark: Bool) async throws {
        guard WebPageHost.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        let environment = try await WebPageHost.environment(in: AppBrowser.shared.root)
        guard !isClosed else { throw WebPageHostError.noPage }
        let options = try WebViewCalls.options(profile: Self.profileName, isPrivate: true, in: environment)
        view.width = Self.width
        view.height = Self.firstHeight
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        view.isTabStop = false
        parking.opened().children.append(view)
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        guard !isClosed, let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        let pages = MCPAppPages(scheme: "https", domain: ".invalid", html: html, policy: CodexVisualizationPage.policy,
                                script: EmbeddedPageScript.visualization)
        self.core = core
        self.pages = pages
        try WebViewCalls.setDark(isDark, core)
        try QuietWebPage.restrict(core)
        try WebViewCalls.setMuted(true, core)
        try follow(core, pages, in: environment)
        try core.addWebResourceRequestedFilter("https://*.invalid/*", .all, .all)
        try core.addWebResourceRequestedFilter("*", .document, .all)
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(WidgetReadings.errorScript)?.get()
        try await Self.setSize(height: Self.firstHeight, of: core)
        try await Self.setBackground(of: core)
        guard !isClosed else { throw WebPageHostError.noPage }
        try core.navigate(pages.outerURL.absoluteString)
    }

    private func follow(_ core: CoreWebView2, _ pages: MCPAppPages, in environment: CoreWebView2Environment) throws {
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        _ = try page.add_WebResourceRequested { _, args in
            if let args { pages.answer(args, in: environment) }
        }
        _ = try page.add_WebMessageReceived { [weak self] _, args in
            guard let self, let args, pages.isOuter(URL(string: args.source)), let text = try? args.tryGetWebMessageAsString()
            else { return }
            if self.readings.receive(String(text.dropFirst())) { self.settleIfReady() }
        }
        _ = try page.add_NavigationStarting { [weak self] _, args in
            if let args, self?.lets(args.uri, page: pages.outerURL) != true { args.cancel = true }
        }
        _ = try page.add_FrameNavigationStarting { [weak self] _, args in
            if let args, self?.lets(args.uri, page: pages.viewURL) != true { args.cancel = true }
        }
        _ = try page.add_NewWindowRequested { _, args in args?.handled = true }
        _ = try page.add_NavigationCompleted { [weak self] _, args in
            guard let self else { return }
            guard args?.isSuccess == true else { return self.finish(false) }
            self.isLoaded = true
            self.settleIfReady()
        }
        _ = try page.add_ProcessFailed { [weak self] _, args in
            if WebPageRules.endsPage(args?.processFailedKind) { self?.finish(false) }
        }
    }

    private func lets(_ address: String, page: URL) -> Bool {
        guard let url = URL(string: address), url.host == page.host, url.scheme == page.scheme else { return false }
        return opened.insert(page).inserted
    }

    private func within(_ time: Duration, _ work: @escaping @MainActor () async throws -> Data?) async -> Data? {
        let once = FirstAnswer()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in once.answer(try? await work()) }
            Task { @MainActor in
                try? await Task.sleep(for: time)
                once.answer(nil)
            }
        }
    }

    private static func picture(of core: CoreWebView2, height: Double) async throws -> Data? {
        try await setSize(height: height, of: core)
        guard let ratio = Double(try await core.executeScriptAsync("devicePixelRatio")?.get() ?? ""), ratio > 0 else { return nil }
        for (scale, quality) in WidgetReadings.pictures {
            let reply = try await call(core, "Page.captureScreenshot", [
                "format": "jpeg", "quality": Int(quality * 100),
                "clip": ["x": 0, "y": 0, "width": width, "height": height, "scale": scale / ratio]
            ])
            guard let picture = await data(in: reply) else { return nil }
            if picture.count <= WidgetReadings.maximumImageBytes { return picture }
        }
        return nil
    }

    private static func setSize(height: Double, of core: CoreWebView2) async throws {
        _ = try await call(core, "Emulation.setDeviceMetricsOverride", [
            "width": Int(width), "height": Int(height), "deviceScaleFactor": 0, "mobile": false
        ])
    }

    private static func setBackground(of core: CoreWebView2) async throws {
        let base = WindowsThemeSurface.canvas.native(in: WindowsTheme.isDark ? .dark : .light)
        let canvas = UWP.Color(ThemeTone(WindowsTheme.canvas.color).over(base))
        _ = try await call(core, "Emulation.setDefaultBackgroundColorOverride", [
            "color": ["r": Int(canvas.r), "g": Int(canvas.g), "b": Int(canvas.b), "a": 1]
        ])
    }

    private static func call(_ core: CoreWebView2, _ method: String, _ fields: [String: Any]) async throws -> String {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        return try await core.callDevToolsProtocolMethodAsync(method, text)?.get() ?? ""
    }

    private struct Shot: Decodable {
        let data: Data
    }

    @concurrent private nonisolated static func data(in reply: String) async -> Data? {
        try? JSONDecoder().decode(Shot.self, from: Data(reply.utf8)).data
    }
}

@MainActor
private final class FirstAnswer {
    var continuation: CheckedContinuation<Data?, Never>?

    func answer(_ data: Data?) {
        continuation?.resume(returning: data)
        continuation = nil
    }
}
