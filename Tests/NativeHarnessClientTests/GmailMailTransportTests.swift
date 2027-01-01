import Foundation
import PDFKit
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class GmailMailTransportTests: XCTestCase {
    func testTheInboxListsHeadersAndOpeningReadsWithoutChangingLabels() async throws {
        let gmail = FakeGmailThreads()
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: gmail,
                                      now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        let transport = GmailMailTransport(api: GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!,
                                                         session: session), account: account)

        let page = try await transport.inbox(pageToken: nil)
        XCTAssertEqual(page.threads.map(\.id.threadID), ["t-quote", "t-ci"], "Gmail's order")
        XCTAssertEqual(page.nextPageToken, "page-2")
        let quote = try XCTUnwrap(page.threads.first)
        XCTAssertEqual(quote.subject, "견적서 회신 부탁드립니다")
        XCTAssertEqual(quote.senders.map(\.displayName), ["김하늘"], "Each sender once; a draft's writer is no sender yet")
        XCTAssertEqual(quote.messageCount, 2, "The draft is not a message of the count")
        XCTAssertTrue(quote.isUnread)
        XCTAssertTrue(quote.hasDraft)
        XCTAssertTrue(quote.hasAttachments)
        XCTAssertEqual(quote.snippet, "수정본을 첨부합니다")
        XCTAssertEqual(quote.date, Date(timeIntervalSince1970: 1_762_060_440))
        let list = try XCTUnwrap(gmail.requests.first)
        XCTAssertEqual(list.path, "/gmail/v1/users/me/threads")
        XCTAssertEqual(list.query["labelIds"], ["INBOX"])
        XCTAssertEqual(Set(gmail.requests.dropFirst().compactMap { $0.query["format"]?.first }), ["metadata"],
                       "A list reads headers only")

        let thread = try await transport.thread("t-quote")
        XCTAssertEqual(thread.messages.map(\.text), ["안녕하세요. 견적서를 보내 드립니다.", "수정본을 첨부합니다.", "잘 받았습니다."])
        XCTAssertEqual(thread.messages.map(\.isDraft), [false, false, true])
        XCTAssertEqual(thread.messages[1].to.map(\.address), ["dana@example.com"])
        XCTAssertEqual(thread.messages[1].cc.map(\.displayName), ["Lee, Doyun"])
        XCTAssertEqual(thread.messages[1].attachments.map(\.name), ["견적서_v3.pdf"])
        XCTAssertEqual(thread.messages[1].attachments.map(\.size), [186_400])
        XCTAssertEqual(thread.webURL?.absoluteString, "https://mail.google.com/mail/?authuser=dana@example.com#all/t-quote")
        XCTAssertTrue(gmail.requests.allSatisfy { $0.method == "GET" }, "Reading changes nothing")
        XCTAssertTrue(transport.readsAttachments)
        let shares = MailProgressLog()
        var listed = try XCTUnwrap(thread.messages[2].attachments.first)
        let file = try await transport.attachment(listed, of: "q3", limit: MailAttachmentFiles.largest,
                                                  progress: { shares.add($0) })
        XCTAssertEqual(file, Data("%PDF-1.4".utf8))
        XCTAssertEqual(shares.values.last, 1)
        listed.size = 1
        do {
            _ = try await transport.attachment(listed, of: "q3", limit: 4, progress: { _ in })
            XCTFail("A file larger than its listed size stops at the asked limit")
        } catch is ConnectorResponseLimit {}

        let pictured = try await transport.thread("t-inline")
        XCTAssertEqual(pictured.messages.first?.attachments.map(\.name), ["notes.txt"], "A picture the body shows is no file")
        XCTAssertTrue(pictured.messages.first?.html?.contains("data:image/png;base64,") == true)

        for change in [MailThreadChange.read(true), .read(false), .starred(true), .archived] {
            try await transport.change("t-quote", change)
        }
        let modifies = gmail.requests.filter { $0.method == "POST" }
        XCTAssertEqual(modifies.map(\.path), Array(repeating: "/gmail/v1/users/me/threads/t-quote/modify", count: 4))
        XCTAssertEqual(modifies.map { $0.labels("addLabelIds") }, [[], ["UNREAD"], ["STARRED"], []])
        XCTAssertEqual(modifies.map { $0.labels("removeLabelIds") }, [["UNREAD"], [], [], ["INBOX"]])
    }

    func testDownloadsExternalAndInlinePDFsByTheirMessageMetadata() async throws {
        let pdf = try mailAttachmentPDF("Quarterly results")
        let gmail = FakeGmailThreads(pdf: pdf)
        let session = OAuthAPISession(id: UUID(), credentials: InMemoryConnectorCredentialStore(), http: gmail, now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        let api = GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!, session: session)

        let metadata = try await api.attachmentMetadata(messageID: "download")
        XCTAssertEqual(metadata.map(\.partID), ["0", "1.0", "2"])
        XCTAssertEqual(metadata.map { $0.file.id }, [FakeGmailThreads.longAttachmentID, "part:1.0", "oversized"])
        XCTAssertEqual(metadata.prefix(2).map { $0.file.size }, [pdf.count - 1, pdf.count + 1])
        let fields = try XCTUnwrap(gmail.requests.first?.query["fields"]?.first)
        XCTAssertFalse(fields.contains("data"))
        let taskID = UUID()
        for part in metadata.prefix(2) {
            let result = try await api.downloadAttachment(messageID: "download", attachment: part.file, taskID: taskID)
            let url = try checkedMailDownload(result, taskID: taskID)
            XCTAssertEqual(result["filename"], .string("report.pdf"))
            XCTAssertEqual(result["mimeType"], .string("application/pdf"))
            XCTAssertEqual(result["size"], .integer(Int64(pdf.count)))
            XCTAssertEqual(try Data(contentsOf: url), pdf)
            XCTAssertTrue(try XCTUnwrap(PDFDocument(url: url)?.string).contains("Quarterly results"))
        }
        XCTAssertEqual(gmail.requests.map(\.path), ["/gmail/v1/users/me/messages/download",
            "/gmail/v1/users/me/messages/download/attachments/" + FakeGmailThreads.longAttachmentID,
            "/gmail/v1/users/me/messages/download"])

        let underreported = try XCTUnwrap(metadata.first?.file)
        do {
            _ = try await api.attachmentData(messageID: "download", attachment: underreported, limit: pdf.count - 1)
            XCTFail("Expected the actual byte count to exceed the limit")
        } catch let error as ConnectorResponseLimit {
            XCTAssertEqual(error.maximumBytes, pdf.count - 1)
        }

        let rootParts = try await api.attachmentMetadata(messageID: "inline-root")
        let root = try XCTUnwrap(rootParts.first)
        XCTAssertEqual(root.partID, "0")
        XCTAssertEqual(root.file.id, "part:root")
        let rootResult = try await api.downloadAttachment(messageID: "inline-root", attachment: root.file, taskID: taskID)
        let rootFile = try checkedMailDownload(rootResult, taskID: taskID)
        XCTAssertEqual(try Data(contentsOf: rootFile), pdf)

        let count = gmail.requests.count
        let oversized = try XCTUnwrap(metadata.last?.file)
        do {
            _ = try await api.downloadAttachment(messageID: "download", attachment: oversized, taskID: taskID)
            XCTFail("Expected the size check before fetching the file")
        } catch let error as ConnectorResponseLimit {
            XCTAssertEqual(error.maximumBytes, MailAttachmentDownload.maximumBytes)
        }
        for value in ["..", "an/id", "part:1..0"] {
            let invalid = MailAttachment(id: value, name: "x", size: 0, mimeType: "application/octet-stream")
            do {
                _ = try await api.downloadAttachment(messageID: "download", attachment: invalid, taskID: taskID)
                XCTFail("Expected an invalid attachment ID")
            } catch GmailAPI.Failure.invalidID(let id) { XCTAssertEqual(id, value) }
        }
        do {
            _ = try await api.attachmentMetadata(messageID: "..")
            XCTFail("Expected an invalid message ID")
        } catch GmailAPI.Failure.invalidID(let id) { XCTAssertEqual(id, "..") }
        XCTAssertEqual(gmail.requests.count, count)
    }

    func testARepliesDraftCarriesItsThreadAndIsSentByItsID() async throws {
        let gmail = FakeGmailThreads()
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: gmail,
                                      now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        let transport = GmailMailTransport(api: GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!,
                                                         session: session), account: account)
        let thread = try await transport.thread("t-quote")
        let original = thread.messages[1]

        var reply = MailComposition.answering(original, in: thread, as: .replyAll, from: account)
        XCTAssertEqual(reply.to, "김하늘 <haneul@example.com>")
        XCTAssertEqual(reply.cc, #""Lee, Doyun" <doyun@example.com>"#, "Everyone else on the message, never the account itself")
        XCTAssertEqual(reply.subject, "Re: 견적서 회신 부탁드립니다", "An existing Re: is not doubled")
        XCTAssertEqual(reply.inReplyTo, "<q2@example.com>")
        XCTAssertEqual(reply.references, "<q1@example.com> <q2@example.com>")
        XCTAssertTrue(reply.body.contains("> 수정본을 첨부합니다."))
        reply.body = "목요일까지 회신드리겠습니다." + reply.body

        reply.draftID = try await transport.saveDraft(reply)
        reply.body = "금요일까지 회신드리겠습니다."
        _ = try await transport.saveDraft(reply)
        _ = try await transport.sendDraft(try XCTUnwrap(reply.draftID))
        try await transport.discardDraft("d-other")

        let writes = gmail.requests.filter { $0.method != "GET" }
        XCTAssertEqual(writes.map { "\($0.method) \($0.path)" }, [
            "POST /gmail/v1/users/me/drafts", "PUT /gmail/v1/users/me/drafts/d1",
            "POST /gmail/v1/users/me/drafts/send", "DELETE /gmail/v1/users/me/drafts/d-other"])
        let created = try XCTUnwrap(writes.first?.body?["message"])
        XCTAssertEqual(created["threadId"]?.stringValue, "t-quote")
        let mime = try XCTUnwrap(created["raw"]?.stringValue.flatMap(Self.decodedMIME))
        XCTAssertTrue(mime.contains("In-Reply-To: <q2@example.com>\r\n"))
        XCTAssertTrue(mime.contains("References: <q1@example.com> <q2@example.com>\r\n"))
        XCTAssertTrue(mime.contains("Cc: doyun@example.com\r\n"), "A name a header cannot carry is left to the address")
        XCTAssertEqual(writes[2].body?["id"]?.stringValue, "d1")
    }

    @MainActor
    func testAnEditedDraftKeepsItsBlindCopiesAndFiles() async throws {
        let gmail = FakeGmailThreads()
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: gmail,
                                      now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        let transport = GmailMailTransport(api: GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!,
                                                         session: session), account: account)
        let center = MailboxCenter(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxEditDraft"))))
        center.setAccounts([(account, transport)])
        let thread = try await transport.thread("t-quote")
        let draft = try XCTUnwrap(thread.messages.last)
        XCTAssertTrue(draft.isDraft)

        var edited = try await center.composition(editing: draft, in: thread)
        XCTAssertEqual(edited.draftID, "d-q3")
        XCTAssertEqual(edited.kind, .reply)
        XCTAssertEqual(edited.bcc, "boss@example.com")
        XCTAssertTrue(edited.keepsDraftFiles)
        edited.body = "금요일까지 회신드리겠습니다."
        _ = try await transport.saveDraft(edited)

        let write = try XCTUnwrap(gmail.requests.last)
        XCTAssertEqual("\(write.method) \(write.path)", "PUT /upload/gmail/v1/users/me/drafts/d-q3", "Replaced in place, not deleted first")
        XCTAssertFalse(gmail.requests.contains { $0.method == "DELETE" })
        let mime = String(decoding: write.raw ?? Data(), as: UTF8.self)
        XCTAssertTrue(mime.contains("Bcc: boss@example.com\r\n"))
        XCTAssertTrue(mime.contains("filename=\"=?UTF-8?B?"), "The draft's file goes with it")
        XCTAssertTrue(gmail.requests.contains { $0.path.hasSuffix("/attachments/" + FakeGmailThreads.longAttachmentID) })
    }

    private static func decodedMIME(_ raw: String) -> String? {
        var base64 = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        return Data(base64Encoded: base64).flatMap { String(data: $0, encoding: .utf8) }
    }

    func testAddressHeadersAsGmailGivesThem() {
        let parsed = MailAddressList.parse(#""Lee, Doyun" <doyun@example.com>, 김하늘 <haneul@example.com>, plain@example.com, Team: a@example.com;"#)
        XCTAssertEqual(parsed, [MailAddress(name: "Lee, Doyun", address: "doyun@example.com"),
                                MailAddress(name: "김하늘", address: "haneul@example.com"),
                                MailAddress(address: "plain@example.com"),
                                MailAddress(address: "a@example.com")])
        XCTAssertEqual(MailAddressList.parse("undisclosed-recipients:;"), [])
    }

    func testAPastedListOfAddressesIsReadWhole() {
        XCTAssertEqual(MailAddressList.joined("ana@example.com\nben@example.com;\n\n"), "ana@example.com, ben@example.com")
        XCTAssertEqual(MailComposition.recipients("ana@example.com\nBen Oh <ben@example.com>"),
                       ["ana@example.com", "Ben Oh <ben@example.com>"])
    }
}

private final class FakeGmailThreads: ConnectorHTTPTransport, @unchecked Sendable {
    struct Seen {
        var method: String
        var path: String
        var query: [String: [String]]
        var body: ToolJSON?
        var raw: Data?

        func labels(_ key: String) -> [String] { body?[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    }

    private let pdf: Data

    init(pdf: Data = Data("%PDF-1.4".utf8)) { self.pdf = pdf }

    private let lock = NSLock()
    private var seen: [Seen] = []
    var requests: [Seen] { lock.withLock { seen } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        var query: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(ToolJSON.self, from: $0) }
        let call = Seen(method: request.httpMethod ?? "GET", path: url.path, query: query, body: body, raw: request.httpBody)
        lock.withLock { seen.append(call) }
        let answer: ToolJSON
        switch (call.method, url.path) {
        case ("GET", "/gmail/v1/users/me/threads"):
            answer = .object(["threads": .array([.object(["id": .string("t-quote")]), .object(["id": .string("t-ci")])]),
                              "nextPageToken": .string("page-2")])
        case ("GET", "/gmail/v1/users/me/threads/t-quote"):
            answer = .object(["id": .string("t-quote"), "messages": .array(Self.quote(full: query["format"] == ["full"]))])
        case ("GET", "/gmail/v1/users/me/threads/t-ci"):
            answer = .object(["id": .string("t-ci"), "messages": .array([
                Self.message("c1", from: "GitHub <ci@example.com>", subject: "CI passed", labels: ["INBOX"],
                             date: 1_762_050_000, snippet: "All checks passed")])])
        case ("GET", "/gmail/v1/users/me/threads/t-inline"):
            answer = .object(["id": .string("t-inline"), "messages": .array([Self.pictured])])
        case ("POST", "/gmail/v1/users/me/drafts"):
            answer = .object(["id": .string("d1")])
        case ("GET", "/gmail/v1/users/me/drafts"):
            answer = .object(["drafts": .array([.object(["id": .string("d-q3"), "message": .object(["id": .string("q3")])])])])
        case ("GET", "/gmail/v1/users/me/drafts/d-q3"):
            answer = .object(["id": .string("d-q3"), "message": .object(["id": .string("q3")])])
        case ("GET", "/gmail/v1/users/me/messages/inline-root"):
            var body: [String: ToolJSON] = ["size": .integer(Int64(pdf.count))]
            if query["fields"]?.first?.components(separatedBy: ",parts(").first?.contains(",data)") == true {
                body["data"] = .string(ConnectorOAuth.base64URL(pdf))
            }
            answer = .object(["id": .string("inline-root"), "payload": .object([
                "mimeType": .string("application/pdf"), "filename": .string("root.pdf"), "partId": .string("0"), "body": .object(body)
            ])])
        case ("GET", "/gmail/v1/users/me/messages/download"):
            let external = ToolJSON.object(["filename": .string("../../report.pdf"), "mimeType": .string("application/pdf"),
                "partId": .string("0"), "body": .object(["size": .integer(Int64(pdf.count - 1)), "attachmentId": .string(Self.longAttachmentID)])])
            var inline: [String: ToolJSON] = ["size": .integer(Int64(pdf.count + 1))]
            if query["fields"]?.first?.contains(",data)") == true {
                inline["size"] = .integer(Int64(pdf.count))
                inline["data"] = .string(ConnectorOAuth.base64URL(pdf))
            }
            let nested = ToolJSON.object(["mimeType": .string("multipart/related"), "parts": .array([
                .object(["filename": .string("report.pdf"), "mimeType": .string("application/pdf"),
                         "partId": .string("1.0"), "body": .object(inline)])
            ])])
            let huge = ToolJSON.object(["filename": .string("big.pdf"), "mimeType": .string("application/pdf"),
                "body": .object(["size": .integer(Int64(MailAttachmentDownload.maximumBytes) + 1), "attachmentId": .string("oversized")])])
            answer = .object(["id": .string("download"), "payload": .object([
                "mimeType": .string("multipart/mixed"), "parts": .array([external, nested, huge])])])
        case ("GET", "/gmail/v1/users/me/messages/download/attachments/" + Self.longAttachmentID):
            let base64 = ConnectorOAuth.base64URL(pdf)
            answer = .object(["data": .string(base64.prefix(4) + " \r\n\t" + base64.dropFirst(4)), "size": .integer(Int64(pdf.count))])
        case ("GET", "/gmail/v1/users/me/messages/q3"):
            answer = Self.quote(full: true)[2]
        case ("GET", "/gmail/v1/users/me/messages/q3/attachments/" + Self.longAttachmentID):
            answer = .object(["data": .string(Data("%PDF-1.4".utf8).base64EncodedString())])
        case ("PUT", _):
            answer = .object(["id": .string(url.lastPathComponent)])
        case ("POST", _), ("DELETE", _):
            answer = .object([:])
        default:
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        return (try JSONEncoder().encode(answer), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    static let longAttachmentID = String(repeating: "ANGjdJ8x", count: 50)

    private static var pictured: ToolJSON {
        func part(_ type: String, _ name: String, _ data: Data, contentID: String? = nil) -> ToolJSON {
            var headers: [ToolJSON] = []
            if let contentID { headers.append(.object(["name": .string("Content-ID"), "value": .string("<\(contentID)>")])) }
            return .object(["mimeType": .string(type), "filename": .string(name), "headers": .array(headers),
                            "body": .object(["size": .integer(Int64(data.count)), "data": .string(ConnectorOAuth.base64URL(data))])])
        }
        let html = part("text/html", "", Data(#"<p>Our logo <img src="cid:logo@example"></p>"#.utf8))
        let logo = part("image/png", "logo.png", Data(base64Encoded: FakeGmailPNG.base64)!, contentID: "logo@example")
        let notes = part("text/plain", "notes.txt", Data("notes".utf8))
        return .object(["id": .string("p1"), "threadId": .string("t-inline"), "labelIds": .array([.string("INBOX")]),
                        "internalDate": .string("1762000000000"), "snippet": .string("Our logo"),
                        "payload": .object(["mimeType": .string("multipart/mixed"), "headers": .array([
                            .object(["name": .string("From"), "value": .string("Ana <ana@example.com>")]),
                            .object(["name": .string("Subject"), "value": .string("Logo")])]),
                            "parts": .array([.object(["mimeType": .string("multipart/related"), "parts": .array([html, logo])]),
                                             notes])])])
    }

    private static func quote(full: Bool) -> [ToolJSON] {
        [message("q1", from: "김하늘 <haneul@example.com>", subject: "견적서 회신 부탁드립니다", labels: ["INBOX"],
                 date: 1_762_000_000, snippet: "견적서를 보내 드립니다", body: full ? "안녕하세요. 견적서를 보내 드립니다." : nil),
         message("q2", from: "김하늘 <haneul@example.com>", subject: "Re: 견적서 회신 부탁드립니다", labels: ["INBOX", "UNREAD"],
                 date: 1_762_060_440, snippet: "수정본을 첨부합니다", body: full ? "수정본을 첨부합니다." : nil,
                 cc: #""Lee, Doyun" <doyun@example.com>"#, attachment: true),
         message("q3", from: "Dana Park <dana@example.com>", subject: "Re: 견적서 회신 부탁드립니다", labels: ["DRAFT"],
                 date: 1_762_060_800, snippet: "잘 받았습니다", body: full ? "잘 받았습니다." : nil,
                 bcc: "boss@example.com", attachment: true, attachmentID: longAttachmentID)]
    }

    private static func message(_ id: String, from: String, subject: String, labels: [String], date: Int,
                                snippet: String, body: String? = nil, cc: String? = nil, bcc: String? = nil,
                                attachment: Bool = false, attachmentID: String = "att-1") -> ToolJSON {
        func header(_ name: String, _ value: String) -> ToolJSON {
            .object(["name": .string(name), "value": .string(value)])
        }
        var headers = [header("From", from), header("Subject", subject), header("To", "Dana Park <dana@example.com>"),
                       header("Message-ID", "<\(id)@example.com>")]
        if id == "q2" { headers.append(header("References", "<q1@example.com>")) }
        if let cc { headers.append(header("Cc", cc)) }
        if let bcc { headers.append(header("Bcc", bcc)) }
        var payload: [String: ToolJSON] = ["mimeType": .string(attachment ? "multipart/mixed" : "text/plain"),
                                           "headers": .array(headers)]
        if let body {
            let text = ToolJSON.object(["mimeType": .string("text/plain"),
                                        "body": .object(["data": .string(Data(body.utf8).base64EncodedString())])])
            let file = ToolJSON.object(["mimeType": .string("application/pdf"), "filename": .string("견적서_v3.pdf"),
                                        "body": .object(["attachmentId": .string(attachmentID), "size": .integer(id == "q3" ? 8 : 186_400)])])
            payload["parts"] = .array(attachment ? [text, file] : [text])
        }
        return .object(["id": .string(id), "threadId": .string("t"), "labelIds": .array(labels.map { .string($0) }),
                        "internalDate": .string(String(date * 1000)), "snippet": .string(snippet),
                        "payload": .object(payload)])
    }
}


final class MailProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Double] = []
    var values: [Double] { lock.withLock { seen } }
    func add(_ value: Double) { lock.withLock { seen.append(value) } }
}

enum FakeGmailPNG {
    static let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
}
