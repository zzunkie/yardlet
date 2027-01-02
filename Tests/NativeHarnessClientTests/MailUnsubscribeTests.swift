import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class MailUnsubscribeTests: XCTestCase {
    private let oneClick = "List-Unsubscribe=One-Click"

    private func way(_ list: String?, _ post: String? = nil) -> MailUnsubscribe.Way? {
        MailUnsubscribe(list: list, post: post)?.way
    }

    func testTheHeaderGivesOneClickThenMailThenAPage() throws {
        let page = try XCTUnwrap(URL(string: "https://news.example.com/u?id=1&t=a"))
        let both = "<mailto:leave@news.example.com?subject=Stop%20it&body=One%0D%0ATwo>,\r\n <https://news.example.com/u?id=1&t=a>"
        let letter = MailUnsubscribe.Letter(to: "leave@news.example.com", subject: "Stop it", body: "One\nTwo")
        XCTAssertEqual(way(both, oneClick), .oneClick(page))
        XCTAssertEqual(way(both, " list-unsubscribe=one-click "), .oneClick(page))
        XCTAssertEqual(way(both), .mail(letter), "Without the Post header an address is not posted to")
        XCTAssertEqual(way(both, "List-Unsubscribe=Yes"), .mail(letter))
        XCTAssertEqual(way("<https://news.example.com/u?id=1&t=a>"), .page(page))
        XCTAssertEqual(way("<http://news.example.com/u>", oneClick), .page(try XCTUnwrap(URL(string: "http://news.example.com/u"))),
                       "One click needs https")
        XCTAssertEqual(way("(Leave) <mailto:leave+7@news.example.com>"),
                       .mail(.init(to: "leave+7@news.example.com", subject: "unsubscribe", body: "")))
        XCTAssertEqual(way("<mailto:?to=leave@news.example.com>"),
                       .mail(.init(to: "leave@news.example.com", subject: "unsubscribe", body: "")))
    }

    func testAMissingBrokenOrUnsafeHeaderGivesNothing() {
        let refused: [String?] = [
            nil, "", "leave@news.example.com", "https://news.example.com/u", "<>", "<https://news.example.com/u", "<ftp://news.example.com/u>",
            "<javascript:alert(1)>", "<file:///etc/passwd>", "<https://127.0.0.1/u>", "<https://localhost/u>", "<https://10.0.0.8/u>",
            "<https://192.168.0.1/u>", "<https://169.254.169.254/latest>", "<https://[::1]/u>", "<https://printer.local/u>",
            "<https://user:pass@news.example.com/u>", "<mailto:>", "<mailto:nobody>", "<mailto:a@x.example,b@x.example>",
            "<mailto:a@x.example?to=b@x.example>", "<mailto:a@x.example?cc=b@x.example>", "<mailto:a@x.example?bcc=b@x.example>",
            "<mailto:a@x.example?subject=Hi%0D%0ABcc:%20b@x.example>", "<mailto:a@x.example%0ABcc:b@x.example>",
            "<mailto:a@x.example?subject=One&subject=Two>", "<mailto:a@x.example?attach=/etc/passwd>", "<mailto:a@x.example?body=%00>",
            "<mailto:a@x.example?subject=%ZZ>", "<https://news.example.com/" + String(repeating: "a", count: 9_000) + ">",
        ]
        for header in refused { XCTAssertNil(way(header, oneClick), header ?? "missing") }
    }

    func testEachServiceReadsTheHeaderAndAnOlderHostLeavesItOut() throws {
        let list = "<https://news.example.com/u>"
        let expected = MailUnsubscribe.Way.oneClick(try XCTUnwrap(URL(string: "https://news.example.com/u")))
        let headers = ToolJSON.array([.object(["name": .string("list-unsubscribe"), "value": .string(list)]),
                                      .object(["name": .string("List-Unsubscribe-Post"), "value": .string(oneClick)])])
        let gmail = GmailMailTransport.message(GmailMessage(json: .object(["id": .string("g"), "payload": .object(["headers": headers])])))
        XCTAssertEqual(gmail?.unsubscribe?.way, expected)
        let outlook = OutlookMailTransport.message(.object(["id": .string("o"), "internetMessageHeaders": headers]))
        XCTAssertEqual(outlook?.message.unsubscribe?.way, expected)
        let raw = "From: News <news@news.example.com>\r\nList-Unsubscribe:\r\n \(list)\r\nList-Unsubscribe-Post: \(oneClick)\r\n\r\nHi"
        let imap = IMAPMailSession.message(MIMEMessage.parse(Data(raw.utf8)), id: "i", flags: [], date: .now)
        XCTAssertEqual(imap.unsubscribe?.way, expected)

        let sent = try JSONEncoder().encode(imap)
        XCTAssertEqual(try JSONDecoder().decode(MailMessage.self, from: sent), imap)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        object["unsubscribe"] = nil
        let older = try JSONDecoder().decode(MailMessage.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.unsubscribe)
        object["unsubscribe"] = ["list": "<https://127.0.0.1/u>", "post": oneClick]
        let hostile = try JSONDecoder().decode(MailMessage.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(hostile.unsubscribe?.way, "What a host sends is checked again here")
    }

    func testOneClickPostsOnceWithoutCookiesAndRefusesUnsafePlaces() async throws {
        UnsubscribeServer.reset()
        let request = MailUnsubscribeRequest(fetcher: PublicWebPageFetcher { $0 != "inside.example.com" }) {
            let configuration = PublicWebPageFetcher.configuration
            configuration.protocolClasses = [UnsubscribeServer.self]
            return configuration
        }
        func send(_ address: String) async throws -> String? {
            do {
                try await request.send(to: try XCTUnwrap(URL(string: address)))
                return nil
            } catch { return MailboxCenter.failure(error).message }
        }
        let accepted = try await send("https://news.example.com/ok")
        XCTAssertNil(accepted)
        let posted = try XCTUnwrap(UnsubscribeServer.requests.first)
        XCTAssertEqual(UnsubscribeServer.requests.count, 1)
        XCTAssertEqual(posted.method, "POST")
        XCTAssertEqual(posted.type, "application/x-www-form-urlencoded")
        XCTAssertEqual(posted.body, oneClick)
        XCTAssertNil(posted.cookie)
        let configuration = PublicWebPageFetcher.configuration
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)

        UnsubscribeServer.reset()
        let moved = try await send("https://news.example.com/kept")
        XCTAssertNil(moved, "A redirect that keeps the request is followed")
        XCTAssertEqual(UnsubscribeServer.requests.map(\.method), ["POST", "POST"])
        XCTAssertEqual(UnsubscribeServer.requests.last?.body, oneClick)

        UnsubscribeServer.reset()
        for (place, failure) in [
            ("http://news.example.com/ok", MailUnsubscribeRequest.refused), ("https://127.0.0.1/ok", MailUnsubscribeRequest.refused),
            ("https://inside.example.com/ok", MailUnsubscribeRequest.refused),
        ] {
            let message = try await send(place)
            XCTAssertEqual(message, failure.message, place)
        }
        XCTAssertEqual(UnsubscribeServer.requests, [], "Nothing leaves for an address that is not public https")
        for (path, failure) in [
            ("insecure", MailUnsubscribeRequest.refused), ("loopback", MailUnsubscribeRequest.refused),
            ("private", MailUnsubscribeRequest.refused), ("seen", MailUnsubscribeRequest.moved), ("loop", MailUnsubscribeRequest.moved),
            ("broken", MailUnsubscribeRequest.answered(500)), ("gone", MailUnsubscribeRequest.answered(404)),
        ] {
            let message = try await send("https://news.example.com/\(path)")
            XCTAssertEqual(message, failure.message, path)
        }
        XCTAssertEqual(Set(UnsubscribeServer.requests.map(\.host)), ["news.example.com"])
    }

    func testAMailedRequestGoesThroughTheReceivingAccountAndReportsAFailure() async throws {
        let transport = FixtureMailTransport(account: MailFixture.work, threads: [])
        let center = MailboxCenter(defaults: nil)
        center.setAccounts([(MailFixture.work, transport)])
        let reading = MailReadingState()
        let message = MailFixture().message("m", from: MailFixture.haneul, to: [], date: .now, subject: "News", text: "")
        let way = MailUnsubscribe.Way.mail(.init(to: "leave@news.example.com", subject: "Stop", body: "Please"))
        XCTAssertEqual(MailReadingWords.unsubscribe(way, from: "dana@acme.example"),
                       L10n.format("An email with the subject “%2$@” goes to %1$@ from %3$@.", "leave@news.example.com", "Stop", "dana@acme.example"))
        await reading.unsubscribe(message, by: way, in: MailFixture.work.id, center)
        XCTAssertEqual(center.unsubscribing(from: message, in: MailFixture.work.id), .done)
        await reading.unsubscribe(message, by: way, in: MailFixture.work.id, center)
        let sent = await transport.sent
        XCTAssertEqual(sent.count, 1, "Asking twice sends one")
        let other = MailFixture().message("n", from: MailFixture.haneul, to: [], date: .now, subject: "", text: "")
        await reading.unsubscribe(other, by: way, in: MailFixture.personal.id, center)
        XCTAssertEqual(center.unsubscribing(from: other, in: MailFixture.personal.id), .failed(MailFailure.accountGone.message))
        XCTAssertNil(reading.missedFailure, "The message still shows it")

        XCTAssertFalse(MailReadingWords.offersUnsubscribe(message, me: "HANEUL@vendor.example", role: .inbox))
        XCTAssertFalse(MailReadingWords.offersUnsubscribe(message, me: "dana@acme.example", role: .spam))
        XCTAssertTrue(MailReadingWords.offersUnsubscribe(message, me: "dana@acme.example", role: .inbox))
    }
}

@MainActor
final class MailUnsubscribeKeptTests: XCTestCase {
    private let fixture = MailFixture()
    private let way = MailUnsubscribe.Way.mail(.init(to: "leave@news.example.com", subject: "Stop", body: "Please"))

    private func thread(_ id: String) -> MailThread {
        fixture.single(MailFixture.work.id, id, from: MailFixture.haneul, date: .now, subject: "News", text: "")
    }

    func testAnUnsubscribeIsRememberedAfterItsMessageIsLeftAndInEveryWindow() async throws {
        let transport = FixtureMailTransport(account: MailFixture.work, threads: [thread("t"), thread("u")])
        let center = MailboxCenter(defaults: nil)
        center.setAccounts([(MailFixture.work, transport)])
        let window = MailWindowState(), other = MailWindowState()
        window.thread = thread("t")
        other.thread = thread("t")
        let message = try XCTUnwrap(window.thread?.messages.first)
        await window.reading.unsubscribe(message, by: way, in: MailFixture.work.id, center)
        window.thread = thread("u")
        window.thread = thread("t")
        XCTAssertEqual(center.unsubscribing(from: message, in: MailFixture.work.id), .done)
        for window in [window, other] { await window.reading.unsubscribe(message, by: way, in: MailFixture.work.id, center) }
        let sent = await transport.sent
        XCTAssertEqual(sent.count, 1)
        center.setAccounts([(MailFixture.personal, FixtureMailTransport(account: MailFixture.personal, threads: []))])
        XCTAssertNil(center.unsubscribing(from: message, in: MailFixture.work.id), "An account that left keeps nothing")
    }

    func testAFailureIsToldWhenItsMessageIsNoLongerShown() async throws {
        let center = MailboxCenter(defaults: nil), window = MailWindowState(), gate = DispatchSemaphore(value: 0)
        window.thread = thread("t")
        let message = try XCTUnwrap(window.thread?.messages.first)
        let page = MailUnsubscribe.Way.oneClick(try XCTUnwrap(URL(string: "https://news.example.com/u")))
        let request = MailUnsubscribeRequest(fetcher: PublicWebPageFetcher { _ in
            gate.wait()
            return false
        })
        func ask(leaving next: String) async {
            let asked = Task { await window.reading.unsubscribe(message, by: page, in: MailFixture.work.id, center, request: request) }
            while center.unsubscribing(from: message, in: MailFixture.work.id) != .sending { await Task.yield() }
            window.thread = thread("u")
            window.thread = thread(next)
            gate.signal()
            await asked.value
        }
        await ask(leaving: "t")
        XCTAssertNil(window.failureNotice, "The message shows it itself")
        await ask(leaving: "u")
        let refusal = MailUnsubscribeRequest.refused.message
        XCTAssertEqual(window.failureNotice,
                       L10n.format("Unsubscribing from %@ failed", MailReadingWords.name(message.from)) + ". " + refusal)
        XCTAssertEqual(center.unsubscribing(from: message, in: MailFixture.work.id), .failed(refusal))
        window.closeFailureNotice()
        XCTAssertNil(window.failureNotice)
    }
}

private final class UnsubscribeServer: URLProtocol {
    struct Seen: Equatable {
        let host: String?
        let method: String?
        let type: String?
        let body: String
        let cookie: String?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [Seen] = []

    static var requests: [Seen] { lock.withLock { seen } }
    static func reset() { lock.withLock { seen = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let entry = Seen(host: url.host(), method: request.httpMethod, type: request.value(forHTTPHeaderField: "Content-Type"),
                         body: Self.body(of: request), cookie: request.value(forHTTPHeaderField: "Cookie"))
        Self.lock.withLock { Self.seen.append(entry) }
        switch url.lastPathComponent {
        case "ok": answer(200)
        case "gone": answer(404)
        case "broken": answer(500)
        case "kept": redirect(307, to: "https://news.example.com/ok")
        case "insecure": redirect(307, to: "http://news.example.com/ok")
        case "loopback": redirect(308, to: "https://127.0.0.1/ok")
        case "private": redirect(307, to: "https://inside.example.com/ok")
        case "seen": redirect(302, to: "https://news.example.com/ok")
        default: redirect(307, to: "https://news.example.com/loop")
        }
    }

    private func answer(_ status: Int) {
        client?.urlProtocol(self, didReceive: response(status), cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func redirect(_ status: Int, to address: String) {
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: address)!), redirectResponse: response(status, address))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(_ status: Int, _ location: String? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: location.map { ["Location": $0] })!
    }

    private static func body(of request: URLRequest) -> String {
        if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = stream.read(&bytes, maxLength: bytes.count)
        return String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
    }
}
