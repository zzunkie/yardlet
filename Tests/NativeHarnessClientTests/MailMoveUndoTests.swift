import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class MailMoveUndoTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)

    override func setUp() async throws { NewDesign.isOn = true }

    override func tearDown() async throws { NewDesign.isOn = false }

    func testUndoTakesBackOnlyTheMessagesThatMoved() async throws {
        let mail = GraphConversations(["plan": [("a", "F-inbox"), ("b", "F-archive"), ("c", "F-inbox")]])
        let center = try await center(mail.transport(account))
        let key = MailThreadKey(accountID: account.id, threadID: "plan")
        await center.load(.folder(accountID: account.id, folderID: "F-archive"))
        await center.change([key], .archived)
        XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-archive", "c": "F-archive"])
        await center.undoLast()
        XCTAssertEqual(mail.places("plan"), ["a": "F-inbox", "b": "F-archive", "c": "F-inbox"], "What was archived before stays there")
        XCTAssertEqual(center.threads(for: .folder(accountID: account.id, folderID: "F-archive")).map(\.id), [key])
        XCTAssertFalse(center.undo.canUndo)
    }

    func testUndoPutsEachMessageBackInItsOwnMailboxThroughAnotherComputer() async throws {
        let mail = GraphConversations(["plan": [("a", "F-clients"), ("b", "F-inbox"), ("c", "F-trash"), ("d", "F-sent")],
                                       "mine": [("e", "F-sent")]])
        let client = elsewhere(await mail.transport(account))
        let center = try await center(client)
        let keys = ["plan", "mine"].map { MailThreadKey(accountID: account.id, threadID: $0) }
        let trashed = await center.change(keys, .trashed)
        XCTAssertEqual(trashed.failed, [:])
        XCTAssertEqual(mail.places("plan"), ["a": "F-trash", "b": "F-trash", "c": "F-trash", "d": "F-sent"])
        XCTAssertEqual(mail.places("mine"), ["e": "F-trash"])
        let undone = await center.undoLast()
        XCTAssertEqual(undone?.failed, [:])
        XCTAssertEqual(mail.places("plan"), ["a": "F-clients", "b": "F-inbox", "c": "F-trash", "d": "F-sent"])
        XCTAssertEqual(mail.places("mine"), ["e": "F-sent"], "Undo may put mail back into Sent")

        let older = await client.change(["mine"], .moved(from: "F-sent", to: "F-trash"))
        let back = try XCTUnwrap(older.done["mine"]?.undo)
        XCTAssertEqual(back, .moved(from: "F-trash", to: "F-sent"))
        let plain = await client.change(["mine"], back)
        XCTAssertEqual(plain.failed, [:], "An older Yardlet's undo names no messages")
        let into = await client.change(["plan"], .moved(from: "F-clients", to: "F-sent"))
        XCTAssertNotNil(into.failed["plan"], "Nothing else moves into Sent")
        XCTAssertEqual(mail.places("plan")["a"], "F-clients")
    }

    func testUndoAfterUndoFollowsTheNewIDsOfTheMessages() async throws {
        for isRemote in [false, true] {
            let mail = GraphConversations(["plan": [("a", "F-inbox"), ("b", "F-archive"), ("c", "F-inbox")]])
            let host = await mail.transport(account)
            let center = try await center(isRemote ? elsewhere(host) : host)
            let key = MailThreadKey(accountID: account.id, threadID: "plan")
            let clients = MailboxSelection.folder(accountID: account.id, folderID: "F-clients")
            _ = try await center.move([key], from: nil, to: clients)
            _ = try await center.move([key], from: clients, to: .folder(accountID: account.id, folderID: "F-archive"))
            XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-archive", "c": "F-archive"])
            async let first = center.undoLast()
            async let second = center.undoLast()
            let outcomes = await [first, second]
            XCTAssertEqual(outcomes.map { $0?.failed }, [[:], [:]])
            XCTAssertEqual(mail.places("plan"), ["a": "F-inbox", "b": "F-archive", "c": "F-inbox"])
            XCTAssertFalse(center.undo.canUndo)
        }
    }

    func testAMoveRefusedHalfwayKeepsTheUndoOfWhatMoved() async throws {
        for isRemote in [false, true] {
            let mail = GraphConversations(["plan": [("a", "F-inbox"), ("b", "F-inbox"), ("c", "F-inbox")]])
            let host = await mail.transport(account)
            let center = try await center(isRemote ? elsewhere(host) : host)
            let key = MailThreadKey(accountID: account.id, threadID: "plan")
            mail.refuse("b")
            let halfway = await center.change([key], .archived)
            XCTAssertNotNil(halfway.failed[key])
            XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-inbox", "c": "F-inbox"])
            XCTAssertEqual(center.threads.map(\.id), [key], "The rest is still in the inbox")
            XCTAssertEqual(center.undo.steps.map(\.count), [1])
            mail.refuse(nil)
            let rest = await center.change([key], .archived)
            XCTAssertEqual(rest.failed, [:])
            XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-archive", "c": "F-archive"])

            mail.refuse("c")
            let back = await center.undoLast()
            XCTAssertNotNil(back?.failed[key])
            XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-inbox", "c": "F-archive"])
            mail.refuse(nil)
            await center.undoLast()
            XCTAssertEqual(mail.places("plan"), ["a": "F-archive", "b": "F-inbox", "c": "F-inbox"])
            await center.undoLast()
            XCTAssertEqual(mail.places("plan"), ["a": "F-inbox", "b": "F-inbox", "c": "F-inbox"])
            XCTAssertFalse(center.undo.canUndo)
        }
    }

    func testMailAlreadyThereStaysInTheSearchWithNothingToUndo() async throws {
        let mail = GraphConversations(["plan": [("a", "F-inbox")], "done": [("b", "F-clients")]])
        let center = try await center(mail.transport(account))
        let window = MailWindowState()
        window.searchText = "plan"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.count == 2 }
        mail.put("a", in: "F-trash")
        let keys = window.rows(in: center).map(\.id)
        window.apply(.trashed, to: keys, in: center)
        try await waitUntil { center.undo.steps.count == 1 }
        try await waitUntil { window.rows(in: center).map(\.id.threadID) == ["plan"] }
        XCTAssertEqual(center.undo.steps.last?.actions.flatMap(\.threadIDs), ["done"])
        XCTAssertEqual(window.changeFailures, 0)

        mail.put("a", in: "F-clients")
        window.runSearch(in: center)
        try await waitUntil { !window.isSearching }
        let rows = window.rows(in: center).filter { $0.id.threadID == "plan" }
        mail.put("a", in: "F-archive")
        window.move(window.origins(of: rows, in: center), to: .folder(accountID: account.id, folderID: "F-archive"), in: center)
        try await waitUntil { mail.asked("plan") >= 2 && window.rows(in: center).contains { $0.id.threadID == "plan" } }
        XCTAssertEqual(center.undo.steps.count, 1)
        XCTAssertEqual(window.changeFailures, 0)
    }

    func testMailWhoseMailboxIsNotKnownIsNeitherDeletedNorReported() async throws {
        let mail = GraphConversations(["split": [("a", "F-clients"), ("b", "F-archive")]])
        let center = try await center(mail.transport(account))
        let window = MailWindowState()
        window.searchText = "split"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.count == 1 }
        let rows = window.rows(in: center)
        XCTAssertNil(window.role(of: rows[0], in: center))
        let menu = MailThreadMenu(rows, in: window, center)
        XCTAssertFalse(menu.deletes || menu.reportsSpam || menu.moves || menu.archives)
        window.apply(.trashed, to: rows.map(\.id), in: center)
        window.apply(.spam, to: rows.map(\.id), in: center)
        XCTAssertEqual(window.rows(in: center), rows)
        XCTAssertEqual(mail.places("split"), ["a": "F-clients", "b": "F-archive"])
        XCTAssertFalse(center.undo.canUndo)
    }

    private func elsewhere(_ host: OutlookMailTransport) -> RemoteMailTransport {
        RemoteMailTransport(accountID: account.id, told: RemoteMailWire.Abilities(host.abilities, readsAttachments: false),
                            call: { action, data, _ in
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            if action == "folders" { return RemoteMailWire.encode(try await host.folders()) }
            if action == "inbox" { return RemoteMailWire.encode(try await host.inbox(pageToken: call.pageToken)) }
            if action == "list", let folder = call.folder {
                return RemoteMailWire.encode(try await host.list(folder, pageToken: call.pageToken))
            }
            guard let answer = try await AppModelRemoteBridge.mail(action, call, through: host) else { throw MailFailure.unsupported }
            return answer
        })
    }

    private func center(_ transport: any MailAccountTransport) async throws -> MailboxCenter {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailMoveUndo")))
        defaults.set(false, forKey: MailboxPreference.promotionsKey)
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts([(account, transport)])
        await center.refresh()
        return center
    }
}

private final class GraphConversations: @unchecked Sendable {
    private struct Message {
        let name: String
        let thread: String
        var id: String
        var folder: String
    }

    private let lock = NSLock()
    private var messages: [Message]
    private var reads: [String: Int] = [:]
    private var refused: String?
    private static let known = ["inbox": "F-inbox", "sentitems": "F-sent", "drafts": "F-drafts", "archive": "F-archive",
                                "junkemail": "F-junk", "deleteditems": "F-trash"]

    init(_ threads: [String: [(String, String)]]) {
        messages = threads.flatMap { thread, list in list.map { Message(name: $0.0, thread: thread, id: $0.0, folder: $0.1) } }
    }

    func places(_ thread: String) -> [String: String] {
        lock.withLock { Dictionary(uniqueKeysWithValues: messages.filter { $0.thread == thread }.map { ($0.name, $0.folder) }) }
    }

    func asked(_ thread: String) -> Int { lock.withLock { reads[thread] ?? 0 } }

    func refuse(_ name: String?) { lock.withLock { refused = name } }

    func put(_ name: String, in folder: String) {
        lock.withLock { for index in messages.indices where messages[index].name == name { messages[index].folder = folder } }
    }

    private func move(_ id: String, to folder: String) -> String? {
        lock.withLock {
            guard let index = messages.firstIndex(where: { $0.id == id && $0.name != refused }) else { return nil }
            messages[index].folder = Self.known[folder] ?? folder
            messages[index].id += "x"
            return messages[index].id
        }
    }

    private func list(_ include: (Message) -> Bool) -> (Int, ToolJSON) {
        let found = lock.withLock { messages.filter(include) }
        return (200, .object(["value": .array(found.map { message in
            .object(["id": .string(message.id), "conversationId": .string(message.thread), "subject": .string(message.thread),
                     "from": .object(["emailAddress": .object(["address": .string("ana@acme.example")])]),
                     "receivedDateTime": .string("2026-12-01T09:00:00Z"), "isRead": .bool(true), "isDraft": .bool(false),
                     "parentFolderId": .string(message.folder)])
        })]))
    }

    func transport(_ account: MailAccount) async -> OutlookMailTransport {
        let http = RoutedMailHTTP { [self] _, call in
            let parts = call.path.split(separator: "/").map(String.init)
            if call.method == "POST", parts.last == "move" {
                guard let id = move(parts[3], to: call.body?["destinationId"]?.stringValue ?? "") else { return (404, .object([:])) }
                return (201, .object(["id": .string(id)]))
            }
            if parts.last == "messages", parts.count == 5 { return list { $0.folder == Self.known[parts[3]] ?? parts[3] } }
            if parts.last == "messages" {
                guard let filter = call.query["$filter"]?.first, filter.hasPrefix("conversationId") else { return list { _ in true } }
                let thread = filter.split(separator: "'").last.map(String.init) ?? ""
                lock.withLock { reads[thread, default: 0] += 1 }
                return list { $0.thread == thread }
            }
            if parts.count == 4, let id = Self.known[parts[3]] {
                return (200, .object(["id": .string(id), "displayName": .string(parts[3])]))
            }
            if parts.last == "mailFolders" {
                return (200, .object(["value": .array([.object(["id": .string("F-clients"), "displayName": .string("Clients")])])]))
            }
            return (404, .object([:]))
        }
        return OutlookMailTransport(api: GraphAPI(base: URL(string: "https://graph.microsoft.com/v1.0/")!,
                                                  session: await http.session(account.id)), account: account)
    }
}
