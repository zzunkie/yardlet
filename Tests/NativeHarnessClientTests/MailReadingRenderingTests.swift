import AppKit
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailReadingRenderingTests: XCTestCase {
    private let fixture = MailFixture()
    private let news = MailAddress(name: "Northwind News", address: "news@northwind.example")

    override func setUp() async throws { show(true) }
    override func tearDown() async throws { show(false) }

    func testPrintingSavesAPDFAndAsksForNoBlockedPicture() async throws {
        let message = self.message(html: "<p>Quarterly report</p><img src='https://img.northwind.example/a.png' width='40' height='40'>")
        let thread = fixture.thread(MailFixture.work.id, "t", [message])
        let asked = Asked()
        for isAllowed in [false, true] {
            let document = MailPrintDocument(thread, account: MailFixture.work, messages: [message]) { _ in isAllowed }
            let job = MailPrintJob(document) { url in
                await asked.note(url)
                return nil
            }
            try await job.load()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let file = FileManager.default.temporaryDirectory.appending(path: "mail-print-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: file) }
            let isHiddenSaved = await job.run(from: window, savingTo: file)
            XCTAssertFalse(isHiddenSaved, "A window that closed meanwhile is not printed from")
            window.alphaValue = 0
            window.orderFrontRegardless()
            defer { window.close() }
            let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
            sheet.isReleasedWhenClosed = false
            sheet.alphaValue = 0
            window.beginSheet(sheet) { _ in }
            let isBusySaved = await job.run(from: window, savingTo: file)
            XCTAssertFalse(isBusySaved, "Nor is one that shows another sheet")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            window.endSheet(sheet)
            try await waitUntil { window.attachedSheet == nil }
            let isSaved = await job.run(from: window, savingTo: file)
            XCTAssertTrue(isSaved)
            let text = try XCTUnwrap(PDFDocument(url: file)?.string)
            XCTAssertTrue(text.contains("Quarterly report") && text.contains("news@northwind.example"), text)
            let count = await asked.count
            XCTAssertEqual(count, isAllowed ? 1 : 0, "Only an allowed message's images are fetched")
        }
    }

    func testOnlyOnePrintRunsAtATime() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let first = Task { try await MailPrinting.alone {
            for await _ in gate.stream { break }
            return true
        } }
        try await waitUntil { MailPrinting.isPrinting }
        var ranAgain = false
        let second = try await MailPrinting.alone {
            ranAgain = true
            return true
        }
        XCTAssertFalse(second || ranAgain, "A second one does not start while the first still reads its images")
        gate.continuation.yield()
        let isDone = try await first.value
        XCTAssertTrue(isDone)
        do {
            _ = try await MailPrinting.alone { throw MailPrintDocument.failure }
            XCTFail("The failure is told")
        } catch {}
        XCTAssertFalse(MailPrinting.isPrinting, "A failed one lets the next one start")
    }

    func testAShortMessageKeepsItsOuterMargins() async throws {
        let html = "<p style=\"margin:30px 0;height:20px\">Short</p>"
        let size = NSSize(width: 480, height: 500), measured = Measured()
        let host = WindowlessRender.Host(AnyView(MailMessagePaper(message: message(html: html), loadsPictures: false, openLink: { _ in })
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured.height = $0 }
            .frame(width: size.width, height: size.height, alignment: .top)), size: size, appearance: .light, alpha: 0)
        defer { host.close() }
        try await waitUntil { measured.height == 80 }
        let web = try XCTUnwrap(Self.webView(in: host.hosting))
        web.setFrameSize(NSSize(width: 480, height: 400))
        let tall = try await web.evaluateJavaScript(MailHTMLDocument.heightScript) as? Double
        XCTAssertEqual(tall, 80, "A page with room to spare is as tall as its message with its margins")
    }

    func testHTMLStaysOnWhitePaperInTheDarkPlainTextDoesNotAndBothGrow() async throws {
        let words = "Words of a letter that runs on for long enough to take more than a single line of it. "
        for (body, isWhite) in [(message(html: "<p>\(words)\(words)</p>"), true), (message(text: words + words), false)] {
            var heights: [CGFloat] = []
            for scale in [1.0, 1.4] as [CGFloat] {
                let size = NSSize(width: 480, height: 500), measured = Measured()
                let host = WindowlessRender.Host(AnyView(MailMessagePaper(message: body, loadsPictures: false, openLink: { _ in })
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured.height = $0 }
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.canvas)
                    .environment(\.yardletInterfaceScale, scale)
                    .environment(\.colorScheme, .dark)), size: size, appearance: .dark, alpha: 0)
                defer { host.close() }
                await host.settle(until: { measured.height > (isWhite ? 80 : 30) })
                host.settle(passes: 12)
                heights.append(measured.height)
                let bitmap = try host.capture().bitmap
                let row = (0..<bitmap.pixelsWide).compactMap {
                    bitmap.colorAt(x: $0, y: 12)?.usingColorSpace(.sRGB)?.brightnessComponent
                }
                let bright = row.count { $0 > 0.9 }
                XCTAssertEqual(row.count, bitmap.pixelsWide)
                XCTAssertEqual(bright > row.count / 2, isWhite, "\(bright) of \(row.count) are bright")
            }
            XCTAssertGreaterThan(heights[1], heights[0] * 1.15, "The body follows the app's text size")
        }
    }

    func testAnEnclosedMessageFetchesNothingAndOffersNoChange() async throws {
        let server = try await PixelServer.start()
        defer { server.stop() }
        let raw = ["From: Ana <ana@vendor.example>", "To: dana@acme.example", "Subject: Terms",
                   "List-Unsubscribe: <https://news.example.com/u>", "Content-Type: text/html; charset=utf-8", "",
                   "<p>Enclosed words</p><img src=\"http://127.0.0.1:\(server.port)/pixel.gif\" width=\"9\" height=\"9\">"]
            .joined(separator: "\r\n")
        let file = MailAttachment(id: "f", name: "terms.eml", size: raw.utf8.count, mimeType: "message/rfc822")
        let center = MailboxCenter(defaults: UserDefaults(suiteName: testDefaultsSuite("MailEnclosed-\(UUID().uuidString)")))
        center.setAccounts([(MailFixture.work, StoredFiles(contents: ["f": Data(raw.utf8)]))])
        center.setLoadsPictures(true, from: MailAddress(address: "ana@vendor.example"), in: MailFixture.work.id)
        let window = MailWindowState()
        window.thread = fixture.single(MailFixture.work.id, "t", from: news, date: .now, subject: "Fwd", text: "", attachments: [file])
        window.attachments.follow(window.thread, in: center)
        window.attachments.show(try XCTUnwrap(window.attachments.items.first))
        let size = NSSize(width: 900, height: 640)
        let host = WindowlessRender.Host(AnyView(VStack {
            MailDesignTools(center: center, window: window)
            MailContent(center: center, window: window, actions: MailActions())
        }.frame(width: size.width, height: size.height)), size: size, alpha: 0)
        defer { host.close() }
        let labels = { Set(host.accessibilityElements().flatMap { [$0.label, $0.value] }) }
        await host.settle(until: { labels().contains(L10n.string("Images are blocked")) })
        try await waitUntil {
            guard let web = Self.webView(in: host.hosting), !web.isLoading else { return false }
            return (try? await web.evaluateJavaScript("document.body.innerText") as? String)?.contains("Enclosed words") == true
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests, 0, "Even a sender always shown stays blocked in a file")
        for label in ["Load Images Once", "Unsubscribe", "Mail reply", "Mail forward", "Archive", "Delete", "Move to…"] {
            XCTAssertFalse(labels().contains(L10n.string(label)), label)
        }
    }

    private func show(_ isOn: Bool) {
        NewDesign.isOn = isOn
        ThemeResolution.invalidate()
    }

    private func message(html: String? = nil, text: String = "") -> MailMessage {
        var message = fixture.message("m", from: news, to: [MailFixture.me], date: .now, subject: "Autumn", text: text)
        message.html = html
        return message
    }

    private static func webView(in view: NSView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}

private actor Asked {
    private(set) var count = 0
    func note(_ url: URL) { count += 1 }
}

@MainActor
private final class Measured {
    var height: CGFloat = 0
}
