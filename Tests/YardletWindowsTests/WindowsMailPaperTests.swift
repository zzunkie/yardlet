import XCTest
@testable import NativeHarnessClient

final class WindowsMailPaperTests: XCTestCase {
    private let remote = #"<IMG SRC = "https://example.org/a.png"><link rel="preconnect" href="https://example.org">"#
    private let plain = #"<img src="cid:logo"><a href="https://example.org">Open</a>"#

    private func large(_ html: String) -> String {
        #"<img src="data:image/png;base64,"# + String(repeating: "QUJD", count: 60_000) + #"">"# + html
    }

    func testAPaperSaysAndHoldsWhatTheSharedRulesSay() {
        for html in [remote, plain, large(remote), large(plain)] {
            let held = MailPaper(html, allowsRemoteContent: false)
            XCTAssertEqual(held.hasRemoteContent, MailHTMLDocument.hasRemoteContent(html))
            XCTAssertEqual(held.document, Data(MailHTMLDocument.page(html, allowsRemoteContent: false).utf8))
            let open = MailPaper(html, allowsRemoteContent: true)
            XCTAssertTrue(open.allowsRemoteContent && open.hasRemoteContent)
            XCTAssertEqual(open.document, Data(MailHTMLDocument.page(html, allowsRemoteContent: true).utf8))
        }
        XCTAssertTrue(MailPaper(remote, allowsRemoteContent: false).hasRemoteContent)
        XCTAssertFalse(MailPaper(plain, allowsRemoteContent: false).hasRemoteContent)
    }

    func testOnlyALongMailIsReadBesideTheWindow() async throws {
        XCTAssertTrue(MailPaper.isSmall(remote))
        XCTAssertFalse(MailPaper.isSmall(large(remote)))
        for html in [large(remote), large(plain)] {
            let read = try await MailPaper.reading(html, allowsRemoteContent: false)
            XCTAssertEqual(read, MailPaper(html, allowsRemoteContent: false))
        }
    }

    func testAPaperNobodyWaitsForIsNotMade() async {
        let html = large(plain)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await MailPaper.reading(html, allowsRemoteContent: false)
        }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }
}
