import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class MailServiceChangesTests: XCTestCase {
    func testGmailMovesManagesLabelsAndSplitsWithinTheGrantedScope() async throws {
        let http = RoutedMailHTTP { http, call in
            switch (call.method, call.path) {
            case ("POST", "/gmail/v1/users/me/threads/t2/trash"): return (400, .object(["error": .object(["message": .string("Backend Error")])]))
            case ("GET", "/gmail/v1/users/me/labels/Label_7"): return (200, .object(["id": .string("Label_7"), "name": .string("Clients"),
                                                                                    "threadsTotal": .integer(12)]))
            case ("GET", "/gmail/v1/users/me/labels/Label_8"): return (200, .object(["id": .string("Label_8"),
                                                                                    "name": .string("Clients/Receipts")]))
            case ("GET", "/gmail/v1/users/me/labels"):
                return (200, .object(["labels": .array([
                    .object(["id": .string("INBOX"), "name": .string("INBOX"), "type": .string("system")]),
                    .object(["id": .string("Label_7"), "name": .string("Clients"), "type": .string("user")]),
                    .object(["id": .string("Label_8"), "name": .string("Clients/Receipts"), "type": .string("user")]),
                ])]))
            case ("POST", "/gmail/v1/users/me/labels"): return (200, .object(["id": .string("Label_9")]))
            case ("GET", let path) where path.hasPrefix("/gmail/v1/users/me/threads/"):
                return (200, .object(["messages": .array([.object(["labelIds": .array(http.labels.map { .string($0) })])])]))
            case ("GET", "/gmail/v1/users/me/threads"): return (200, .object(["threads": .array([])]))
            default: return (200, .object([:]))
            }
        }
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
        let transport = GmailMailTransport(api: GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!,
                                                         session: await http.session(account.id)), account: account)

        let trashed = await transport.change(["t1", "t2", "t3"], .trashed)
        XCTAssertEqual(Set(trashed.done.keys), ["t1", "t3"])
        XCTAssertEqual(trashed.done["t1"]?.undo, .moved(from: "TRASH", to: "INBOX"))
        XCTAssertEqual(Array(trashed.failed.keys), ["t2"], "Only the refused thread comes back")
        XCTAssertEqual(Set(http.calls.filter { $0.method == "POST" }.map(\.path)),
                       Set(["t1", "t2", "t3"].map { "/gmail/v1/users/me/threads/\($0)/trash" }))

        http.forget()
        let spam = await transport.change(["t1"], .spam)
        let moved = await transport.change(["t1"], .moved(from: "INBOX", to: "Label_7"))
        let archived = await transport.change(["t1"], .archived)
        XCTAssertEqual(spam.done["t1"]?.undo, .notSpam)
        XCTAssertEqual(moved.done["t1"]?.undo, .moved(from: "Label_7", to: "INBOX"))
        XCTAssertEqual(archived.done["t1"]?.undo, .moved(from: GmailMailTransport.allMail, to: "INBOX"))
        for (labels, from, to) in [([], GmailMailTransport.allMail, "INBOX"), (["TRASH"], "TRASH", "Label_7"),
                                   (["TRASH"], "TRASH", "INBOX"), (["TRASH"], "TRASH", GmailMailTransport.allMail),
                                   (["SENT"], "SENT", "Label_7")] {
            http.labels = labels
            _ = await transport.change(["t1"], .moved(from: from, to: to))
        }
        let writes = http.calls.filter { $0.method == "POST" }
        XCTAssertEqual(writes.map(\.path).map { $0.replacingOccurrences(of: "/gmail/v1/users/me/threads/t1/", with: "") },
                       ["modify", "modify", "modify", "modify", "untrash", "modify", "untrash", "modify", "untrash", "modify",
                        "modify"])
        XCTAssertEqual(writes.map { $0.labels("addLabelIds") },
                       [["SPAM"], ["Label_7"], [], ["INBOX"], [], ["Label_7"], [], ["INBOX"], [], [], ["Label_7"]])
        XCTAssertEqual(writes.map { $0.labels("removeLabelIds") }, [["INBOX"], ["INBOX"], ["INBOX"], [], [], [], [], [], [], ["INBOX"], []],
                       "Out of the Trash a thread goes where it was moved, and Sent and Draft are never sent as labels")

        http.forget()
        http.labels = ["Label_7"]
        for change in [MailThreadChange.archived, .notSpam, .untrash, .moved(from: "INBOX", to: "Label_7")] {
            let result = await transport.change(["t1"], change)
            XCTAssertEqual(result.done["t1"], MailChangeResult.Done(threadID: "t1", undo: nil, isUnchanged: true), "\(change) has nothing to do")
        }
        XCTAssertFalse(http.calls.contains { $0.method == "POST" }, "Mail already archived is left as it is")
        let deleted = await transport.change(["t1"], .trashed)
        XCTAssertEqual(deleted.done["t1"]?.undo, .moved(from: "TRASH", to: GmailMailTransport.allMail),
                       "Undo does not bring archived mail to the inbox")
        http.labels = ["INBOX"]

        XCTAssertFalse(transport.abilities.canEmptyFolder, "Emptying needs a wider grant than gmail.modify")
        XCTAssertEqual(transport.abilities.folderDeletion, .keepsMessages)
        do {
            _ = try await transport.emptyFolder("TRASH")
            XCTFail("Gmail's Trash is not emptied here")
        } catch let failure as MailFailure { XCTAssertEqual(failure, .unsupported) }
        let trash = MailFolder(id: "TRASH", name: "Trash", role: .trash)
        let trashPage = await transport.folderWebURL(trash)
        XCTAssertEqual(trashPage?.absoluteString, "https://mail.google.com/mail/?authuser=dana@example.com#trash")
        let nestedPage = await transport.folderWebURL(MailFolder(id: "Label_8", name: "Receipts", role: .label, depth: 1))
        XCTAssertEqual(nestedPage?.absoluteString, "https://mail.google.com/mail/?authuser=dana@example.com#label/Clients/Receipts")

        http.forget()
        let created = try await transport.createFolder("Receipts 2027", under: "Label_7")
        XCTAssertEqual(created, "Label_9")
        try await transport.renameFolder("Label_7", to: "Partners")
        try await transport.deleteFolder("Label_7")
        let count = try await transport.messageCount(in: "Label_7")
        XCTAssertEqual(count, 12)
        let changes = http.calls.filter { $0.method != "GET" }
        XCTAssertEqual(changes.map { "\($0.method) \($0.path)" }, [
            "POST /gmail/v1/users/me/labels", "PATCH /gmail/v1/users/me/labels/Label_7",
            "PATCH /gmail/v1/users/me/labels/Label_8", "DELETE /gmail/v1/users/me/labels/Label_7",
        ])
        XCTAssertEqual(changes.map { $0.body?["name"]?.stringValue }, ["Clients/Receipts 2027", "Partners", "Partners/Receipts", nil],
                       "A nested label keeps its place under the renamed one")
        for name in ["a/b", "", "bad\r\nname", "*"] {
            do {
                _ = try await transport.createFolder(name, under: nil)
                XCTFail("\(name.debugDescription) is not a label name")
            } catch is MailFailure {}
        }

        http.forget()
        _ = try await transport.inbox(.primary, pageToken: nil)
        _ = try await transport.inbox(.promotions, pageToken: nil)
        var query = MailSearchQuery(text: "from:boss quarterly", to: "team@example.com", hasAttachment: true,
                                    after: Self.day(2026, 12, 1, in: .current), before: Self.day(2027, 1, 1, in: .current))
        query.folderID = "Label_7"
        _ = try await transport.find(query, pageToken: nil)
        let lists = http.calls.filter { $0.path == "/gmail/v1/users/me/threads" }
        XCTAssertEqual(lists.map { $0.query["labelIds"] }, [["INBOX"], ["INBOX"], ["Label_7"]])
        XCTAssertEqual(lists.map { $0.query["q"]?.first }, [
            "-category:promotions -category:social", "category:promotions OR category:social",
            "from:boss quarterly to:team@example.com has:attachment after:2026/12/01 before:2027/01/01",
        ], "Only Promotions and Social leave the inbox; Updates and Forums stay")
        XCTAssertFalse(http.calls.contains { $0.path.hasSuffix("/delete") || $0.path.contains("batchDelete") },
                       "Nothing is deleted for good")
    }

    func testGraphMovesThreadsEmptiesInBatchesAndManagesFolders() async throws {
        let http = RoutedMailHTTP { http, call in
            let folders = ["inbox": "F-inbox", "deleteditems": "F-trash", "junkemail": "F-junk", "sentitems": "F-sent",
                           "drafts": "F-drafts", "archive": "F-archive"]
            let parts = call.path.split(separator: "/").map(String.init)
            if call.method == "GET", parts.count == 4, parts[2] == "mailFolders", let id = folders[parts[3]] {
                return (200, .object(["id": .string(id), "totalItemCount": .integer(25)]))
            }
            switch (call.method, call.path) {
            case ("GET", "/v1.0/me/messages"):
                switch call.query["$filter"]?.first {
                case "conversationId eq 'c1'"?:
                    return (200, .object(["value": .array([Self.graphMessage("m1", "F-inbox"), Self.graphMessage("m1s", "F-sent")])]))
                case "conversationId eq 'c2'"?: return (200, .object(["value": .array([Self.graphMessage("m2", "F-custom")])]))
                case "conversationId eq 'c3'"?: return (400, .object(["error": .object(["message": .string("Busy")])]))
                case "conversationId eq 'c4'"?: return (200, .object(["value": .array([Self.graphMessage("m4", "F-sent")])]))
                default: return (200, .object(["value": .array([])]))
                }
            case ("GET", "/v1.0/me/mailFolders/F-trash/messages"):
                let left = http.trashLeft
                let skip = Int(call.query["$skip"]?.first ?? "") ?? 0
                let page = left.dropFirst(skip).prefix(100)
                var answer: [String: ToolJSON] = ["value": .array(page.map { .object(["id": .string($0)]) })]
                if skip + 100 < left.count {
                    answer["@odata.nextLink"] = .string("https://graph.microsoft.com/v1.0/me/mailFolders/F-trash/messages?$skip=\(skip + 100)")
                }
                return (200, .object(answer))
            case ("POST", "/v1.0/$batch"):
                let requests = call.body?["requests"]?.arrayValue ?? []
                let responses = requests.compactMap { request -> ToolJSON? in
                    guard let id = request["id"]?.stringValue, let url = request["url"]?.stringValue else { return nil }
                    let message = url.split(separator: "/")[2]
                    let status = message == "x7" || message.hasPrefix("r") ? 500 : 204
                    if status == 204 { http.deleted(String(message)) }
                    return .object(["id": .string(id), "status": .integer(Int64(status))])
                }
                return (200, .object(["responses": .array(responses)]))
            case ("POST", "/v1.0/me/mailFolders/F-clients/childFolders"): return (201, .object(["id": .string("F-receipts")]))
            default: return (200, .object([:]))
            }
        }
        http.trashLeft = (1...25).map { "x\($0)" }
        let account = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        let transport = OutlookMailTransport(api: GraphAPI(base: URL(string: "https://graph.microsoft.com/v1.0/")!,
                                                           session: await http.session(account.id)), account: account)

        let trashed = await transport.change(["c1", "c2", "c3", "c4"], .trashed)
        XCTAssertEqual(trashed.done["c1"]?.undo, .moved(from: "F-trash", to: "F-inbox"))
        XCTAssertEqual(trashed.done["c2"]?.undo, .moved(from: "F-trash", to: "F-custom"), "Back where it was, by the folder's own ID")
        XCTAssertEqual(trashed.done["c4"]?.undo, .moved(from: "F-trash", to: "F-sent"), "A conversation only in Sent Items can go too")
        XCTAssertEqual(Array(trashed.failed.keys), ["c3"])
        let moves = http.calls.filter { $0.method == "POST" }
        XCTAssertEqual(Set(moves.map(\.path)), ["/v1.0/me/messages/m1/move", "/v1.0/me/messages/m2/move", "/v1.0/me/messages/m4/move"],
                       "Sent copies stay when the conversation has more")
        XCTAssertEqual(Set(moves.compactMap { $0.body?["destinationId"]?.stringValue }), ["deleteditems"])

        http.forget()
        let spam = await transport.change(["c2"], .spam)
        let moved = await transport.change(["c2"], .moved(from: "F-custom", to: "F-clients"))
        XCTAssertEqual(spam.done["c2"]?.undo, .moved(from: "F-junk", to: "F-custom"))
        let archived = await transport.change(["c1"], .archived)
        XCTAssertEqual(archived.done["c1"]?.undo, .moved(from: "F-archive", to: "F-inbox"))
        let again = await transport.change(["c2"], .archived)
        XCTAssertEqual(again.done["c2"], MailChangeResult.Done(threadID: "c2", undo: nil, isUnchanged: true), "Nothing in the inbox, nothing to undo")
        XCTAssertEqual(moved.done["c2"]?.undo, .moved(from: "F-clients", to: "F-custom"))
        XCTAssertEqual(http.calls.filter { $0.method == "POST" }.compactMap { $0.body?["destinationId"]?.stringValue },
                       ["junkemail", "F-clients", "archive"])

        http.forget()
        _ = try await transport.inbox(.promotions, pageToken: nil)
        _ = try await transport.find(MailSearchQuery(text: "quarterly report", from: "Dana Kim"), pageToken: nil)
        _ = try await transport.find(MailSearchQuery(hasAttachment: true), pageToken: nil)
        let lists = http.calls.filter { $0.method == "GET" }
        XCTAssertEqual(lists[0].query["$filter"], ["inferenceClassification eq 'other'"])
        XCTAssertEqual(lists[0].query["$orderby"], ["inferenceClassification,receivedDateTime desc"])
        XCTAssertEqual(lists[1].query["$search"], [#""quarterly AND report AND from:\"Dana Kim\"""#])
        XCTAssertEqual(lists[2].query["$filter"], ["receivedDateTime ge 1900-01-01T00:00:00Z and hasAttachments eq true"])

        http.forget()
        let emptied = try await transport.emptyFolder("deleteditems")
        XCTAssertEqual(emptied, MailEmptyResult(deleted: 24, failed: 1), "A refused message is not told as deleted")
        let batches = http.calls.filter { $0.path == "/v1.0/$batch" }
        XCTAssertEqual(batches.map { $0.body?["requests"]?.arrayValue?.count }, [20, 5], "Graph takes 20 requests a batch")
        XCTAssertEqual(batches.first?.body?["requests"]?.arrayValue?.first?["url"]?.stringValue, "/me/messages/x1/permanentDelete")
        http.forget()
        http.trashLeft = (1...100).map { "r\($0)" } + (1...30).map { "y\($0)" }
        let past = try await transport.emptyFolder("deleteditems")
        XCTAssertEqual(past, MailEmptyResult(deleted: 30, failed: 100), "A page of refused mail doesn't hide the mail after it")
        do {
            _ = try await transport.emptyFolder("F-clients")
            XCTFail("Only the Deleted Items and Junk Email are emptied")
        } catch let failure as MailFailure { XCTAssertEqual(failure, .unsupported) }

        http.forget()
        let created = try await transport.createFolder("Receipts", under: "F-clients")
        XCTAssertEqual(created, "F-receipts")
        try await transport.renameFolder("F-clients", to: "Partners")
        try await transport.deleteFolder("F-clients")
        XCTAssertEqual(http.calls.filter { $0.method != "GET" }.map { "\($0.method) \($0.path)" }, [
            "POST /v1.0/me/mailFolders/F-clients/childFolders", "PATCH /v1.0/me/mailFolders/F-clients",
            "DELETE /v1.0/me/mailFolders/F-clients",
        ])
        do {
            try await transport.deleteFolder("F-inbox")
            XCTFail("The inbox is not deleted")
        } catch let failure as MailFailure { XCTAssertEqual(failure, .unsupported) }
        XCTAssertEqual(transport.abilities.folderDeletion, .deletesMessages)
    }

    func testSearchConditionsBecomeEachServicesOwnWords() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let query = MailSearchQuery(text: "from:boss \"budget plan\" has:attachment", subject: "Q4", after: Self.day(2026, 12, 1),
                                    before: Self.day(2027, 1, 1))
        XCTAssertEqual(query.imapCriteria(calendar: calendar),
                       #"FROM "boss" TEXT "budget plan" SUBJECT "Q4" SINCE 1-Dec-2026 BEFORE 1-Jan-2027"#)
        XCTAssertEqual(MailSearchQuery(text: "a\"b\r\nc").imapCriteria(calendar: calendar), #"TEXT "abc""#,
                       "Typed quotes and line breaks never reach the server as syntax")
        XCTAssertEqual(MailSearchQuery(from: "x\" OR ALL").imapCriteria(calendar: calendar), #"FROM "x OR ALL""#)
        XCTAssertTrue(MailSearchQuery().isEmpty)
        let withFile = MailThreadSummary(id: MailThreadKey(accountID: UUID(), threadID: "1"), subject: "Q4 budget",
                                         senders: [MailAddress(name: "Boss", address: "boss@example.com")], snippet: "",
                                         date: Self.day(2026, 12, 15), messageCount: 1, isUnread: false, isStarred: false,
                                         hasAttachments: true, hasDraft: false)
        var without = withFile
        without.hasAttachments = false
        XCTAssertTrue(query.admits(withFile))
        XCTAssertFalse(query.admits(without), "IMAP has no attachment search, so found mail is filtered here")
        XCTAssertEqual(MailSearchQuery(text: "re: 10:30 https://a.example/x").graphRequest(),
                       .search(#""\"re:\" AND \"10:30\" AND \"https://a.example/x\"""#), "A colon in a word is not KQL's")
        XCTAssertEqual(MailSearchQuery(from: "-boss").gmailQuery(), #"from:"-boss""#)
    }

    static func day(_ year: Int, _ month: Int, _ day: Int, in calendar: Calendar = seoul) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    static let seoul: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }()

    private static func graphMessage(_ id: String, _ folder: String) -> ToolJSON {
        .object(["id": .string(id), "parentFolderId": .string(folder), "isRead": .bool(true), "isDraft": .bool(false),
                 "receivedDateTime": .string("2026-12-01T09:00:00Z")])
    }
}

final class RoutedMailHTTP: ConnectorHTTPTransport, @unchecked Sendable {
    struct Call {
        var method: String
        var path: String
        var query: [String: [String]]
        var body: ToolJSON?

        func labels(_ key: String) -> [String] { body?[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    }

    private let lock = NSLock()
    private var seen: [Call] = []
    private var left: [String] = []
    private let route: (RoutedMailHTTP, Call) -> (Int, ToolJSON)

    init(_ route: @escaping (RoutedMailHTTP, Call) -> (Int, ToolJSON)) {
        self.route = route
    }

    var calls: [Call] { lock.withLock { seen } }
    func forget() { lock.withLock { seen = [] } }
    var trashLeft: [String] {
        get { lock.withLock { left } }
        set { lock.withLock { left = newValue } }
    }
    private var held = ["INBOX"]
    var labels: [String] {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    func deleted(_ id: String) { lock.withLock { left.removeAll { $0 == id } } }

    func session(_ id: UUID) async -> OAuthAPISession {
        let session = OAuthAPISession(id: id, credentials: InMemoryConnectorCredentialStore(), http: self, now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        return session
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        var query: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }
        let call = Call(method: request.httpMethod ?? "GET", path: url.path(percentEncoded: false), query: query,
                        body: request.httpBody.flatMap { try? JSONDecoder().decode(ToolJSON.self, from: $0) })
        lock.withLock { seen.append(call) }
        let (status, answer) = route(self, call)
        return (try JSONEncoder().encode(answer), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
