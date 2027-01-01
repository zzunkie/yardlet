import AppKit
import Network
import SwiftUI
import WebKit
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailHTMLBodyTests: XCTestCase {
    func testRemoteImagesAreFetchedOnlyOnceShown() async throws {
        let server = try await PixelServer.start()
        defer { server.stop() }
        let html = #"<p>Quarterly report</p><img src="http://127.0.0.1:\#(server.port)/pixel.gif" width="1" height="1">"#
        XCTAssertTrue(MailHTMLDocument.hasRemoteContent(html))

        let blocked = MeasuredHTML()
        let host = WindowlessRender.Host(MeasuredHTMLView(html: html, allowsRemoteContent: false, measured: blocked)
            .frame(width: 600, height: 400), size: NSSize(width: 600, height: 400))
        defer { host.close() }
        try await waitUntil { blocked.height != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests, 0, "Nothing is fetched before the person shows the images")

        let link = #"<link rel="stylesheet" href="http://127.0.0.1:\#(server.port)/style.css">"#
        let file = MailAttachment(id: "f", name: "letter", size: 200, mimeType: "text/html; charset=utf-8")
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let center = MailboxCenter(defaults: nil)
        center.setAccounts([(account, StoredFiles(contents: ["f": Data((link + html).utf8)]))])
        let message = MailMessage(id: "m1", from: MailAddress(address: "ana@example.com"), to: [], cc: [], date: Date(),
                                  subject: "Files", snippet: "", text: "", html: nil, attachments: [file], isDraft: false,
                                  isUnread: false)
        let summary = MailThreadSummary(id: MailThreadKey(accountID: account.id, threadID: "m1"), subject: "Files", senders: [],
                                        snippet: "", date: Date(), messageCount: 1, isUnread: false, isStarred: false,
                                        hasAttachments: true, hasDraft: false)
        let viewer = MailAttachmentViewer()
        viewer.follow(MailThread(summary: summary, messages: [message], webURL: nil), in: center)
        let item = try XCTUnwrap(viewer.items.first)
        viewer.show(item)
        let page = WindowlessRender.Host(MailAttachmentPreview(viewer: viewer, item: item).frame(width: 600, height: 400),
                                         size: NSSize(width: 600, height: 400))
        defer {
            page.close()
            viewer.follow(nil, in: center)
        }
        var text = ""
        try await waitUntil {
            guard let web = Self.webView(in: page.hosting), !web.isLoading,
                  let shown = try? await web.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String
            else { return false }
            text = shown
            return shown.contains("Quarterly report")
        }
        XCTAssertTrue(text.contains("Quarterly report"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests, 0, "An HTML file sent with a message fetches nothing either")

        let shown = MeasuredHTML()
        let second = WindowlessRender.Host(MeasuredHTMLView(html: html, allowsRemoteContent: true, measured: shown)
            .frame(width: 600, height: 400), size: NSSize(width: 600, height: 400))
        defer { second.close() }
        try await waitUntil { server.requests > 0 }
    }

    private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}

@MainActor @Observable
private final class MeasuredHTML {
    var height: CGFloat?
}

private struct MeasuredHTMLView: View {
    let html: String
    let allowsRemoteContent: Bool
    let measured: MeasuredHTML
    @State private var height: CGFloat = 0

    var body: some View {
        MailHTMLBody(html: html, allowsRemoteContent: allowsRemoteContent, openLink: { _ in }, height: $height)
            .onChange(of: height) { _, height in measured.height = height }
    }
}

private final class PixelServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var count = 0
    private(set) var port: UInt16 = 0

    var requests: Int { lock.withLock { count } }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> PixelServer {
        let server = try PixelServer()
        let ready = AsyncStream<UInt16>.makeStream()
        server.listener.stateUpdateHandler = { [listener = server.listener] state in
            if case .ready = state, let port = listener.port?.rawValue {
                ready.continuation.yield(port)
                ready.continuation.finish()
            }
        }
        server.listener.newConnectionHandler = { [server] connection in server.serve(connection) }
        server.listener.start(queue: .global())
        var iterator = ready.stream.makeAsyncIterator()
        let port = await iterator.next()
        server.port = try XCTUnwrap(port)
        return server
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else { connection.cancel(); return }
            self.lock.withLock { self.count += 1 }
            let gif = Data(base64Encoded: "R0lGODlhAQABAAAAACw=")!
            var response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: \(gif.count)\r\nConnection: close\r\n\r\n".utf8)
            response.append(gif)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
