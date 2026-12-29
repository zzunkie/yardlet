import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

private struct PictureGraph: ConnectorHTTPTransport {
    let png: Data
    let isDraft: Bool

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        func file(_ id: String, _ type: String, inline: Bool = true) -> ToolJSON {
            .object(["id": .string(id), "name": .string(id + ".x"), "size": .integer(Int64(png.count)), "contentType": .string(type),
                     "isInline": .bool(inline), "contentId": .string(id == "logo" ? "logo@mail" : id),
                     "contentBytes": .string(png.base64EncodedString())])
        }
        let answer: ToolJSON = switch url.lastPathComponent {
        case "messages":
            .object(["value": .array([.object([
                "id": .string("m1"), "conversationId": .string("c1"), "hasAttachments": .bool(false), "isDraft": .bool(isDraft),
                "body": .object(["contentType": .string("html"), "content": .string(#"<img src="cid:logo@mail">"#)]),
            ])])])
        case "attachments":
            .object(["value": .array([file("logo", "image/png"), file("other", "image/png"), file("paper", "application/pdf")])])
        default: file(url.lastPathComponent, "image/png")
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONEncoder().encode(answer), response)
    }
}

private struct RefusingGraph: ConnectorHTTPTransport {
    let status: Int

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}

final class WindowsMailPicturesTests: XCTestCase {
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    private var shown: String { "data:image/png;base64,\(png.base64EncodedString())" }

    func testAPictureInsideAMessageIsPutWhereTheMessageNamesIt() {
        let html = #"<IMG alt=a SRC='cid:Logo%40mail'><td background=cid:Logo@mail style="background:url(cid:Logo@mail)">"#
            + #"<a href="cid:Logo@mail">a</a><img src="cid:gone">"#
        XCTAssertEqual(MailPictures.names(in: html), ["Logo@mail", "gone"])
        XCTAssertEqual(MailPictures.placed([MailPictures.name("<Logo@mail>"): png], in: html),
                       "<IMG alt=a SRC='\(shown)'><td background=\(shown) style=\"background:url(\(shown))\">"
                           + #"<a href="cid:Logo@mail">a</a><img src="cid:gone">"#)
        XCTAssertNil(MailPictures.placed(["a": png], in: nil))
    }

    func testDrawingsAndHugePicturesStayOut() {
        let html = #"<img src="cid:a">"#
        XCTAssertEqual(MailPictures.placed(["a": Data("<svg onload='x()'/>".utf8)], in: html), html)
        XCTAssertEqual(MailPictures.placed(["a": png + Data(count: MailPictures.pictureLimit)], in: html), html)
        let large = png + Data(count: MailPictures.pictureLimit - png.count)
        let placed = MailPictures.placed(["a": large], in: html + html + html)
        XCTAssertEqual(placed?.components(separatedBy: "cid:a").count, 2)
    }

    func testAPictureOfAMessageOnAMailServerIsShown() {
        let raw = """
        Content-Type: multipart/related; boundary=b\r\n\r\n--b\r\nContent-Type: text/html\r\n\r\n<img src="cid:logo">\r\n\
        --b\r\nContent-Type: image/png\r\nContent-ID: <logo>\r\nContent-Transfer-Encoding: base64\r\n\r\n\
        \(png.base64EncodedString())\r\n--b--\r\n
        """
        let message = IMAPMailSession.message(MIMEMessage.parse(Data(raw.utf8)), id: "1", flags: [], date: Date())
        XCTAssertEqual(message.html?.contains(shown), true)
    }

    func testADraftThatIsGoneCountsAsDiscarded() async throws {
        let base = try XCTUnwrap(URL(string: "https://mail.example.com/v1.0/"))
        for (status, isRefused) in [(404, false), (403, true)] {
            let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .outlook)
            let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(),
                                          http: RefusingGraph(status: status), now: { Date() })
            await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
            do {
                try await OutlookMailTransport(api: GraphAPI(base: base, session: session), account: account).discardDraft("d1")
                XCTAssertFalse(isRefused)
            } catch {
                XCTAssertTrue(isRefused, error.localizedDescription)
            }
        }
    }

    func testOutlookShowsNamedPicturesAndListsTheOthers() async throws {
        for isDraft in [false, true] {
            let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .outlook)
            let graph = PictureGraph(png: png, isDraft: isDraft)
            let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: graph, now: { Date() })
            await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
            let base = try XCTUnwrap(URL(string: "https://graph.example.com/v1.0/"))
            let thread = try await OutlookMailTransport(api: GraphAPI(base: base, session: session), account: account).thread("c1")
            XCTAssertEqual(thread.messages.first?.html, "<img src=\"\(shown)\">")
            XCTAssertEqual(thread.messages.first?.attachments.map(\.id), isDraft ? [] : ["other", "paper"])
            XCTAssertEqual(MailPictures.fitting(thread, bytes: 10).messages.first?.html, #"<img src="cid:">"#)
            XCTAssertEqual(MailPictures.fitting(thread, bytes: 10_000), thread)
        }
    }
}
