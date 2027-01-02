import AppKit
@preconcurrency import WebKit

@MainActor
enum MailPrinting {
    private(set) static var isPrinting = false

    static func alone(_ work: () async throws -> Bool) async throws -> Bool {
        guard !isPrinting else { return false }
        isPrinting = true
        defer { isPrinting = false }
        return try await work()
    }

    static func print(_ window: MailWindowState, _ center: MailboxCenter) {
        guard !isPrinting, let document = MailPrintDocument(window, center), let host = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        MailFolderDialogs.attempt {
            _ = try await alone {
                let job = MailPrintJob(document)
                try await job.load()
                return await job.run(from: host, savingTo: nil)
            }
        }
    }

    static func savePDF(_ window: MailWindowState, _ center: MailboxCenter) {
        guard !isPrinting, let document = MailPrintDocument(window, center), let host = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = MailAttachmentDownload.safeName(document.title + ".pdf")
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: host) { response in
            guard response == .OK, let url = panel.url else { return }
            MailFolderDialogs.attempt {
                let isSaved = try await alone {
                    let job = MailPrintJob(document)
                    try await job.load()
                    return await job.run(from: host, savingTo: url)
                }
                guard isSaved else { throw MailPrintJob.failure }
            }
        }
    }
}

@MainActor
final class MailPrintJob: NSObject, WKNavigationDelegate {
    typealias Fetch = @Sendable (URL) async -> Data?

    static let parallel = 6
    static let pictureTime: Duration = .seconds(15)
    static let margin: CGFloat = 42

    let view: WKWebView
    private let document: MailPrintDocument
    private let fetch: Fetch
    private var opened: CheckedContinuation<Void, any Error>?
    private var printed: CheckedContinuation<Bool, Never>?

    static var failure: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("This message could not be printed."))
    }

    init(_ document: MailPrintDocument, fetch: @escaping Fetch = { await TranscriptWebImageLoader.load($0) }) {
        self.document = document
        self.fetch = fetch
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 595, height: 842), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.appearance = NSAppearance(named: .aqua)
    }

    func load() async throws {
        guard let rules = await MailRemoteContentRules.blockingAll() else { throw Self.failure }
        view.configuration.userContentController.add(rules)
        let pictures = await Self.pictures(document.wanted, fetch: fetch)
        try await withCheckedThrowingContinuation { continuation in
            opened = continuation
            view.loadHTMLString(document.page, baseURL: nil)
        }
        let filled = try await view.callAsyncJavaScript(MailPrintDocument.fillScript, arguments: ["bodies": document.bodies(with: pictures)],
                                                        in: nil, contentWorld: .defaultClient) as? Int
        guard filled == document.sections.count else { throw Self.failure }
    }

    static func pictures(_ wanted: [String], fetch: @escaping Fetch) async -> [String: String] {
        guard !wanted.isEmpty else { return [:] }
        return await withTaskGroup(of: (written: String, picture: String?)?.self) { group in
            var rest = wanted[...], loaded: [String: String] = [:], running = 0
            group.addTask {
                try? await Task.sleep(for: pictureTime)
                return nil
            }
            while running > 0 || !rest.isEmpty {
                while running < parallel, let written = rest.popFirst() {
                    running += 1
                    group.addTask {
                        guard let url = MailPrintDocument.address(written), let data = await fetch(url) else { return (written, nil) }
                        return (written, MailPrintDocument.dataURI(data))
                    }
                }
                guard let answer = await group.next(), let answer else { break }
                running -= 1
                loaded[answer.written] = answer.picture
            }
            group.cancelAll()
            return loaded
        }
    }

    func run(from window: NSWindow, savingTo url: URL?) async -> Bool {
        guard window.isVisible, window.attachedSheet == nil else { return false }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.topMargin = Self.margin
        info.bottomMargin = Self.margin
        info.leftMargin = Self.margin
        info.rightMargin = Self.margin
        if let url {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        }
        let operation = view.printOperation(with: info)
        operation.jobTitle = document.title
        operation.showsPrintPanel = url == nil
        operation.showsProgressPanel = url == nil
        operation.view?.frame = view.bounds
        return await withCheckedContinuation { continuation in
            printed = continuation
            operation.runModal(for: window, delegate: self, didRun: #selector(didRun(_:success:context:)), contextInfo: nil)
        }
    }

    @objc nonisolated private func didRun(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        Task { @MainActor in
            printed?.resume(returning: success)
            printed = nil
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.navigationType == .other && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(.failure(error)) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(Self.failure)) }

    private func finish(_ result: Result<Void, any Error>) {
        opened?.resume(with: result)
        opened = nil
    }
}
