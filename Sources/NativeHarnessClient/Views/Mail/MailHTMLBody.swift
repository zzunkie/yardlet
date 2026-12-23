import AppKit
import SwiftUI
@preconcurrency import WebKit

struct MailHTMLBody: NSViewRepresentable {
    let html: String
    var fallbackText = ""
    let allowsRemoteContent: Bool
    let openLink: (URL) -> Void
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MailWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = MailWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.appearance = NSAppearance(named: .aqua)
        context.coordinator.load(into: view)
        return view
    }

    func updateNSView(_ view: MailWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.loadedHTML != html || coordinator.loadedRemote != allowsRemoteContent {
            coordinator.load(into: view)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: MailHTMLBody
        private(set) var loadedHTML: String?
        private(set) var loadedRemote = false

        init(_ parent: MailHTMLBody) { self.parent = parent }

        func load(into view: WKWebView) {
            loadedHTML = parent.html
            loadedRemote = parent.allowsRemoteContent
            let html = parent.html
            let controller = view.configuration.userContentController
            controller.removeAllContentRuleLists()
            guard !parent.allowsRemoteContent else {
                view.loadHTMLString(MailHTMLDocument.page(html, allowsRemoteContent: true), baseURL: nil)
                return
            }
            let fallback = parent.fallbackText
            Task {
                let rules = await MailRemoteContentRules.blockingAll()
                guard loadedHTML == html, !loadedRemote else { return }
                guard let rules else {
                    view.loadHTMLString(MailHTMLDocument.page(text: fallback), baseURL: nil)
                    return
                }
                controller.add(rules)
                view.loadHTMLString(MailHTMLDocument.page(html, allowsRemoteContent: false), baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .other, action.request.url?.absoluteString == "about:blank" { return .allow }
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                parent.openLink(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.documentElement.scrollHeight", in: nil, in: .defaultClient) { [weak self] result in
                guard let self, case let .success(value) = result, let height = (value as? NSNumber)?.doubleValue else { return }
                let fitted = CGFloat(height).rounded(.up)
                if abs(self.parent.height - fitted) > 0.5 { self.parent.height = fitted }
            }
        }
    }
}

final class MailWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

@MainActor
enum MailRemoteContentRules {
    private static var compiled: WKContentRuleList?

    static func blockingAll() async -> WKContentRuleList? {
        if let compiled { return compiled }
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        let folder = FileManager.default.temporaryDirectory.appending(path: "YardletMailRules")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let list = try? await WKContentRuleListStore(url: folder)?.compileContentRuleList(
            forIdentifier: "yardlet-mail-remote-content", encodedContentRuleList: rules)
        compiled = list
        return list
    }
}
