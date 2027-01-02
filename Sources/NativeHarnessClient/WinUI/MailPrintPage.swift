import Foundation
import UWP
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailPrintPage: PageInDialog {
    private static let profileName = "Mail"
    private static let address = "http://mail.invalid/"
    private static let openingTime: Duration = .seconds(20)
    private static let previewTime: Duration = .seconds(10)

    let view = WebView2()
    var closeDialog: (@MainActor () -> Void)?
    var ended: @MainActor () -> Void = {}
    private(set) var hasKeyboard = false
    private let document: MailPrintDocument
    private var core: CoreWebView2?
    private var environment: CoreWebView2Environment?
    private var waiting: CheckedContinuation<Void, any Swift.Error>?
    private var deadline: Task<Void, Never>?
    private var isExpected = false
    private var isPreviewing = false
    private var isClosed = false

    init(_ document: MailPrintDocument) {
        self.document = document
        view.defaultBackgroundColor = UWP.Color(a: 255, r: 255, g: 255, b: 255)
        view.gotFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = true
            WebPageKeys.focusView(self, was: nil)
        }
        view.lostFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = false
            WebPageKeys.focusView(nil, was: self)
        }
    }

    func load() async throws {
        guard WebPageHost.installedRuntime != nil else { throw WebPageHostError.noRuntime }
        let pictures = await MailPrintPictures.load(document.wanted) { await WindowsWebImageFetch.load($0) }
        let filling = try await WindowsMailPrint.filling(document, with: pictures)
        let environment = try await WebPageHost.environment(in: AppBrowser.shared.root)
        let options = try WebViewCalls.options(profile: Self.profileName, isPrivate: true, in: environment)
        try goesOn()
        try await view.ensureCoreWebView2Async(environment, options)?.get()
        try goesOn()
        guard let core = view.coreWebView2 else { throw WebPageHostError.noPage }
        self.core = core
        self.environment = environment
        try await prepare(core, in: environment)
        try goesOn()
        isExpected = true
        try await wait(Self.openingTime) { try core.navigate(Self.address) }
        let reply = try await call("Runtime.evaluate", filling)
        guard WindowsMailPrint.filled(reply) == document.sections.count else { throw MailPrintDocument.failure }
    }

    func preview() async throws {
        guard let core else { throw MailPrintDocument.failure }
        let target = try await call("Target.getTargetInfo", "{}")
        if let context = WebPagePrintWindow.context(target) { WebPagePrints.leaveOut(context) }
        try goesOn()
        try await wait(Self.previewTime) { try core.showPrintUI(.browser) }
    }

    func pdf() async throws -> Data {
        guard let core, let settings = try environment?.createPrintSettings() else { throw MailPrintDocument.failure }
        let paper = WindowsMailPrint.Paper.of(WindowsLocale.paperSetting)
        settings.pageWidth = paper.width
        settings.pageHeight = paper.height
        settings.marginTop = WindowsMailPrint.margin
        settings.marginBottom = WindowsMailPrint.margin
        settings.marginLeft = WindowsMailPrint.margin
        settings.marginRight = WindowsMailPrint.margin
        settings.shouldPrintBackgrounds = true
        settings.shouldPrintHeaderAndFooter = false
        guard let stream = try await core.printToPdfStreamAsync(settings)?.get() ?? nil,
              let data = try await WindowsStreams.data(of: stream) else { throw MailPrintDocument.failure }
        try? stream.close()
        return data
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        finish(.failure(CancellationError()))
        core = nil
        environment = nil
        WebPageKeys.focusView(nil, was: self)
        try? view.close()
    }

    private func goesOn() throws {
        if isClosed { throw CancellationError() }
    }

    private func wait(_ time: Duration, for begin: () throws -> Void) async throws {
        try goesOn()
        try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            deadline = Task { [weak self] in
                try? await Task.sleep(for: time)
                if !Task.isCancelled { self?.finish(.failure(MailPrintDocument.failure)) }
            }
            do { try begin() } catch { finish(.failure(error)) }
        }
    }

    private func finish(_ result: Result<Void, any Swift.Error>) {
        deadline?.cancel()
        deadline = nil
        waiting?.resume(with: result)
        waiting = nil
    }

    private func call(_ method: String, _ words: String) async throws -> String {
        try await core?.callDevToolsProtocolMethodAsync(method, words)?.get() ?? ""
    }

    private func prepare(_ core: CoreWebView2, in environment: CoreWebView2Environment) async throws {
        try WebViewCalls.setDark(false, core)
        try QuietWebPage.restrict(core)
        try WebViewCalls.setMuted(true, core)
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
        }
        _ = try page.add_NavigationCompleted { [weak self] _, args in
            self?.finish(args?.isSuccess == true ? .success(()) : .failure(MailPrintDocument.failure))
        }
        _ = try page.add_FrameNavigationStarting { _, args in args?.cancel = true }
        _ = try page.add_NewWindowRequested { _, args in args?.handled = true }
        _ = try page11.add_ContextMenuRequested { _, args in args?.handled = true }
        _ = try page.add_ProcessFailed { [weak self] _, args in
            guard let self, WebPageRules.endsPage(args?.processFailedKind) else { return }
            self.finish(.failure(MailPrintDocument.failure))
            self.end()
        }
        try core.addWebResourceRequestedFilter("*", .all, .all)
        _ = try await core.addScriptToExecuteOnDocumentCreatedAsync(WindowsMailPrint.listener)?.get()
    }

    private func received(_ word: String) {
        switch word {
        case WindowsMailPrint.began:
            isPreviewing = true
            finish(.success(()))
        case WindowsMailPrint.ended: end()
        default: break
        }
    }

    private func end() {
        guard isPreviewing else { return }
        isPreviewing = false
        Task { ended() }
    }

    private func answer(_ args: CoreWebView2WebResourceRequestedEventArgs, in environment: CoreWebView2Environment) {
        guard let address = args.request?.uri else { return }
        if address == Self.address, args.resourceContext == .document, let deferral = try? args.getDeferral() {
            let page = Data(document.page.utf8)
            let headers = ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store", "Referrer-Policy: no-referrer",
                           "Content-Security-Policy: " + MailHTMLDocument.policy(allowsRemoteContent: false)]
                .joined(separator: "\r\n")
            Task {
                let stream = try? await WindowsStreams.stream(page)
                try? WebViewCalls.answer(environment.createWebResourceResponse(stream, 200, "OK", headers), args)
                try? deferral.complete()
            }
            return
        }
        guard !["data", "blob", "about"].contains(URL(string: address)?.scheme?.lowercased() ?? "") else { return }
        args.response = try? environment.createWebResourceResponse(nil, 403, "Blocked", "")
    }
}
