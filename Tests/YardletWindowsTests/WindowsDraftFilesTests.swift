import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

private final class DraftGraph: ConnectorHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [(id: String, name: String)]
    private var calls: [String] = []
    private var isStuck = false
    private var refusesFiles = false
    private var isGone = false

    init(_ names: [String]) {
        held = names.enumerated().map { ("held-\($0.offset)", $0.element) }
    }

    var names: [String] { lock.withLock { held.map(\.name) } }
    var writes: [String] { lock.withLock { calls } }
    func refuseDeleting(_ refuses: Bool) { lock.withLock { isStuck = refuses } }
    func refuseFiles(_ refuses: Bool) { lock.withLock { refusesFiles = refuses } }
    func loseDraft() { lock.withLock { isGone = true } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(ToolJSON.self, from: $0) }
        return try lock.withLock {
            var status = 200
            var answer = ToolJSON.object(["id": .string("draft-1")])
            if method != "GET" { calls.append("\(method) \(url.lastPathComponent)") }
            switch (method, url.lastPathComponent) {
            case ("GET", "attachments"):
                answer = .object(["value": .array(held.map {
                    .object(["id": .string($0.id), "name": .string($0.name), "size": .integer(3), "isInline": .bool(false)])
                })])
            case ("PATCH", "draft-1") where isGone, ("PUT", "draft-1") where isGone, ("POST", "send") where isGone: status = 404
            case ("POST", "drafts") where isGone && body?["message"]?["threadId"] != nil,
                 ("PUT", "draft-2") where body?["message"]?["threadId"] != nil: status = 404
            case ("PUT", "draft-2"): answer = .object(["id": .string("draft-2")])
            case ("POST", "messages") where isGone, ("POST", "drafts") where isGone:
                answer = .object(["id": .string("draft-2")])
            case ("POST", "attachments") where refusesFiles: status = 503
            case ("POST", "attachments"):
                held.append(("held-\(calls.count)-\(held.count)", body?["name"]?.stringValue ?? ""))
            case ("DELETE", let id):
                if isStuck { status = 503 } else { held.removeAll { $0.id == id } }
            default: break
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (try JSONEncoder().encode(answer), response)
        }
    }
}

@MainActor
final class WindowsDraftFilesTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .outlook)

    private func outlook(_ graph: DraftGraph) async -> OutlookMailTransport {
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: graph, now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        return OutlookMailTransport(api: GraphAPI(base: URL(string: "https://graph.example.com/v1.0/")!, session: session), account: account)
    }

    private func gmail(_ graph: DraftGraph) async -> GmailMailTransport {
        let session = OAuthAPISession(id: account.id, credentials: InMemoryConnectorCredentialStore(), http: graph, now: { Date() })
        await session.use(ConnectorCredential(kind: .oauth, accessToken: "token", expiresAt: .distantFuture))
        return GmailMailTransport(api: GmailAPI(base: URL(string: "https://gmail.example.com/v1/")!, session: session), account: account)
    }

    func testADraftThatWasDeletedElsewhereIsSavedAnew() async throws {
        for service in ["Outlook", "Gmail"] {
            let graph = DraftGraph([])
            let mail: any MailAccountTransport = if service == "Gmail" { await gmail(graph) } else { await outlook(graph) }
            var message = MailComposition(accountID: account.id, threadID: "thread-1", draftID: "draft-1", to: "jun@example.org",
                                          subject: "Offer", body: "Hello Jun")
            var saved = try await mail.saveDraft(message)
            XCTAssertEqual(saved, "draft-1", service)
            graph.loseDraft()
            do {
                _ = try await mail.sendDraft("draft-1")
                XCTFail("sent")
            } catch {
                XCTAssertEqual(error as? MailFailure, MailFailure.gone, service)
            }
            saved = try await mail.saveDraft(message)
            XCTAssertEqual(saved, "draft-2", service)
            message.draftID = saved
            let made = graph.writes.filter { $0.hasPrefix("POST") }.count
            saved = try await mail.saveDraft(message)
            XCTAssertEqual(saved, "draft-2", service)
            let madeAfter = graph.writes.filter { $0.hasPrefix("POST") }.count
            XCTAssertEqual(madeAfter, made, "\(service): one new draft, not one for each save")

            message.draftID = "draft-1"
            message.keepsDraftFiles = true
            do {
                _ = try await mail.saveDraft(message)
                XCTFail("saved without the files that only the lost draft held")
            } catch {}
        }
    }

    private func files(_ names: [String], in folder: URL) throws -> [URL] {
        try names.map { name in
            let url = folder.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("abc".utf8).write(to: url)
            return url
        }
    }

    private func settle(line: UInt = #line, _ isDone: () async -> Bool) async throws {
        for _ in 0..<3_000 {
            if await isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached in time", line: line)
    }

    func testAFileTakenOffAMessageLeavesItsOutlookDraftBeforeItIsSent() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try files(["plan.pdf", "old/list.txt", "new/list.txt"], in: folder)
        let graph = DraftGraph([])
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts([(account, await outlook(graph))])
        let window = MailWindowState()
        window.undoWindow = .zero
        window.write(.new, account: account, center: center)
        window.composition?.to = "jun@example.org"
        window.composition?.attachments = [urls[0], urls[1]]
        await window.save(in: center)
        XCTAssertEqual(graph.names, ["plan.pdf", "list.txt"])

        window.composition?.attachments = [urls[2]]
        await window.save(in: center)
        XCTAssertEqual(graph.names, ["list.txt"])
        XCTAssertEqual(graph.writes.filter { $0 == "POST attachments" }.count, 3)

        window.composition?.attachments = []
        graph.refuseDeleting(true)
        window.send(in: center)
        try await settle { !window.isLeaving && window.writingFailure != nil }
        XCTAssertFalse(graph.writes.contains("POST send"))
        XCTAssertNotNil(window.composition)

        graph.refuseDeleting(false)
        window.send(in: center)
        try await settle { graph.writes.last == "POST send" }
        XCTAssertEqual(graph.names, [])
    }

    func testANewOutlookDraftWhoseFilesAreRefusedDoesNotStay() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try files(["plan.pdf"], in: folder)
        let graph = DraftGraph([]), mail = await outlook(graph)
        var composition = MailComposition(accountID: account.id, kind: .new, attachments: urls)
        graph.refuseFiles(true)
        do {
            _ = try await mail.saveDraft(composition)
            XCTFail("saved without its file")
        } catch {}
        XCTAssertEqual(graph.writes, ["POST messages", "POST attachments", "DELETE draft-1"])

        composition.draftID = "draft-1"
        do {
            _ = try await mail.saveDraft(composition)
            XCTFail("saved without its file")
        } catch {}
        XCTAssertEqual(graph.writes.filter { $0 == "DELETE draft-1" }.count, 1)

        composition.draftID = nil
        composition.attachments = [folder.appending(path: "gone.pdf")]
        graph.refuseFiles(false)
        let gone = try? await mail.saveDraft(composition)
        XCTAssertNil(gone)
        XCTAssertEqual(graph.writes.last, "DELETE draft-1")
    }

    func testFilesThatCameWithAMessageStayInItsOutlookDraft() {
        func held(_ names: [String]) -> [MailAttachment] {
            names.enumerated().map { MailAttachment(id: "\($0.offset)", name: $0.element, size: 1, mimeType: "") }
        }
        let mine = URL(filePath: "C:/made-up/scan.png")
        var forward = MailComposition(accountID: account.id, kind: .forward, draftID: "draft-1", attachments: [mine],
                                      forwardedMessageID: "m1")
        let unknown = OutlookMailTransport.fileChanges(forward, held: held(["other.txt"]))
        XCTAssertEqual(unknown.remove, [])
        XCTAssertEqual(unknown.add, [mine])
        forward.originalFiles = ["scan.png", "terms.pdf"]
        forward.savedFiles = []
        let first = OutlookMailTransport.fileChanges(forward, held: held(["scan.png", "terms.pdf"]))
        XCTAssertEqual(first.remove, [])
        XCTAssertEqual(first.add, [mine])
        forward.savedFiles = [mine]
        let again = OutlookMailTransport.fileChanges(forward, held: held(["scan.png", "terms.pdf", "scan.png"]))
        XCTAssertEqual(again.remove, [])
        XCTAssertEqual(again.add, [])
        forward.attachments = []
        XCTAssertEqual(OutlookMailTransport.fileChanges(forward, held: held(["scan.png", "terms.pdf", "scan.png"])).remove, ["2"])
    }

    func testARewrittenDraftTakesOnlyTheFilesItCameWith() {
        var draft = MailComposition(accountID: account.id, draftID: "draft-1", attachments: [URL(filePath: "C:/made-up/a.txt")])
        draft.keepsDraftFiles = true
        XCTAssertEqual(draft.originals(among: ["a.txt", "b.txt"], named: { $0 }), ["a.txt", "b.txt"])
        draft.originalFiles = ["a.txt", "b.txt"]
        XCTAssertEqual(draft.originals(among: ["a.txt", "b.txt"], named: { $0 }), ["a.txt", "b.txt"])
        XCTAssertEqual(draft.originals(among: ["a.txt", "c.txt", "a.txt", "b.txt"], named: { $0 }), ["a.txt", "b.txt"])
        draft.savedFiles = [URL(filePath: "C:/made-up/c.txt")]
        XCTAssertEqual(draft.originals(among: ["c.txt", "a.txt", "B.TXT"], named: { $0 }), ["a.txt", "B.TXT"])
    }

    func testTheOtherComputerLearnsWhichFilesItHolds() throws {
        let urls = ["C:/made-up/a.txt", "C:/made-up/b.txt"].map { URL(filePath: $0) }
        var composition = MailComposition(accountID: account.id, draftID: "draft-1", attachments: urls)
        composition.originalFiles = ["c.txt"]
        composition.savedFiles = [urls[1], URL(filePath: "C:/made-up/gone.txt")]
        let wire = try RemoteMailWire.decode(RemoteMailWire.Composition.self, RemoteMailWire.encode(RemoteMailWire.Composition(composition)))
        let uploaded = ["C:/elsewhere/a.txt", "C:/elsewhere/b.txt"].map { URL(filePath: $0) }
        let there = wire.composition(accountID: account.id, files: uploaded)
        XCTAssertEqual(there.savedFiles, [uploaded[1]])
        XCTAssertEqual(there.originalFiles, ["c.txt"])
    }
}
