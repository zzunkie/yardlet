import Foundation
import XCTest
@testable import NativeHarnessClient

final class IMAPMailChangesTests: XCTestCase {
    func testManyMessagesMoveInOneCommandPerFolderAndCanBeMovedBack() async throws {
        let server = ScriptedMailbox(capabilities: ["MOVE", "UIDPLUS", "X-GM-EXT-1"])
        server.put("INBOX", [21, 22, 23])
        server.put("Clients", [5])
        let (transport, _) = makeTransport(server)

        let trashed = await transport.change(["7:21:INBOX", "7:22:INBOX", "9:5:Clients", "3:23:INBOX"], .trashed)
        XCTAssertEqual(trashed.failed.keys.sorted(), ["3:23:INBOX"], "A message from an older UIDVALIDITY is gone")
        XCTAssertEqual(trashed.done["7:21:INBOX"]?.threadID, "11:1:[Gmail]/Trash")
        XCTAssertEqual(trashed.done["7:22:INBOX"]?.threadID, "11:2:[Gmail]/Trash")
        XCTAssertEqual(trashed.done["9:5:Clients"]?.undo, .moved(from: "[Gmail]/Trash", to: "Clients"))
        XCTAssertEqual(server.commands(starting: "UID MOVE"), [#"UID MOVE 21:22 "[Gmail]/Trash""#, #"UID MOVE 5 "[Gmail]/Trash""#],
                       "One command for each folder's messages")

        let back = await transport.change(["11:1:[Gmail]/Trash", "11:2:[Gmail]/Trash"], .moved(from: "[Gmail]/Trash", to: "INBOX"))
        XCTAssertEqual(back.failed, [:])
        XCTAssertEqual(server.uids(in: "INBOX"), [23, 24, 25])
        XCTAssertEqual(server.commands(starting: "UID MOVE").last, #"UID MOVE 1:2 "INBOX""#)

        let filed = await transport.change(["7:23:INBOX"], .moved(from: "INBOX", to: "Clients"))
        XCTAssertEqual(filed.done["7:23:INBOX"]?.threadID, "9:6:Clients")
        let nowhere = await transport.change(["7:24:INBOX"], .moved(from: "INBOX", to: "Elsewhere\r\nDELETE INBOX"))
        XCTAssertEqual(nowhere.failed["7:24:INBOX"], .noSuchFolder, "Only a folder the server listed is a destination")
        XCTAssertFalse(server.all.contains { $0.contains("DELETE") })

        let flagged = await transport.change(["7:24:INBOX", "7:25:INBOX"], .starred(true))
        XCTAssertEqual(flagged.done.count, 2)
        XCTAssertEqual(server.commands(starting: "UID STORE").last, #"UID STORE 24:25 +FLAGS.SILENT (\Flagged)"#)

        server.put("Archive", Array(1000...1449))
        let many = await transport.change((1000...1449).map { "13:\($0):Archive" }, .trashed)
        XCTAssertEqual(many.done.count, 450)
        XCTAssertEqual(Set(many.done.values.map(\.threadID)).count, 450, "Each message keeps its own new place")
        XCTAssertEqual(server.commands(starting: "UID MOVE").suffix(2), [#"UID MOVE 1000:1399 "[Gmail]/Trash""#,
                                                                      #"UID MOVE 1400:1449 "[Gmail]/Trash""#],
                       "A long set goes in parts a server accepts")
    }

    func testWithoutMoveAMessageIsCopiedAndOnlyItsOwnCopyIsExpunged() async throws {
        let server = ScriptedMailbox(capabilities: [])
        server.put("INBOX", [21, 30])
        server.markDeleted("INBOX", 30)
        let (transport, _) = makeTransport(server, host: "imap.example.com")

        let spam = await transport.change(["7:21:INBOX"], .spam)
        XCTAssertEqual(spam.done["7:21:INBOX"]?.undo, nil, "Without COPYUID the copy can't be found to move back")
        XCTAssertEqual(server.commands(starting: "UID"), [#"UID COPY 21 "Junk""#, #"UID STORE 21 +FLAGS.SILENT (\Deleted)"#,
                                                          "UID SEARCH DELETED"])
        XCTAssertFalse(server.all.contains("EXPUNGE"), "Another message marked deleted in the inbox is left alone")
        let listed = try await transport.inbox(pageToken: nil)
        XCTAssertEqual(listed.threads, [], "A message marked deleted and not yet expunged is not listed")

        server.put("Clients", [5])
        _ = await transport.change(["9:5:Clients"], .trashed)
        XCTAssertEqual(server.all.last, "EXPUNGE", "Only this message was marked, so the folder is expunged")
        XCTAssertEqual(transport.abilities.supportsPromotionsSplit, false)
    }

    func testFoldersAreMadeRenamedDeletedAndEmptiedByTheirOwnNames() async throws {
        let server = ScriptedMailbox(capabilities: ["MOVE", "UIDPLUS"])
        server.put("[Gmail]/Trash", [1, 2])
        server.put("INBOX", [21])
        let (transport, _) = makeTransport(server, host: "imap.example.com")

        let made = try await transport.createFolder("거래처 2027", under: "Clients")
        XCTAssertEqual(made, "Clients/&rHC3mMyY- 2027")
        _ = try await transport.createFolder(#"He said "hi""#, under: nil)
        for name in ["a/b", "x\r\nDELETE INBOX", "", "%", "inbox"] {
            do {
                _ = try await transport.createFolder(name, under: nil)
                XCTFail("\(name.debugDescription) is not made")
            } catch is MailFailure {}
        }
        try await transport.renameFolder("Clients", to: "Partners")
        try await transport.deleteFolder("Clients")
        for folder in ["INBOX", "[Gmail]/Trash", "[Gmail]"] {
            do {
                try await transport.deleteFolder(folder)
                XCTFail("\(folder) is not the person's own folder")
            } catch is MailFailure {}
        }
        XCTAssertEqual(server.commands(starting: "CREATE") + server.commands(starting: "RENAME") + server.commands(starting: "DELETE"), [
            #"CREATE "Clients/&rHC3mMyY- 2027""#, #"CREATE "He said \"hi\"""#, #"RENAME "Clients" "Partners""#, #"DELETE "Clients""#,
        ], "Names go as quoted, escaped strings in modified UTF-7")

        let emptied = try await transport.emptyFolder("[Gmail]/Trash")
        XCTAssertEqual(emptied, MailEmptyResult(deleted: 2, failed: 0))
        do {
            _ = try await transport.emptyFolder("INBOX")
            XCTFail("Only the Trash and spam are emptied")
        } catch let failure as MailFailure { XCTAssertEqual(failure, .unsupported) }
        XCTAssertEqual(server.uids(in: "INBOX"), [21])
        XCTAssertEqual(server.commands(starting: "UID STORE"), [#"UID STORE 1:2 +FLAGS.SILENT (\Deleted)"#])
        XCTAssertEqual(server.commands(starting: "UID EXPUNGE"), ["UID EXPUNGE 1:2"])
        let count = try await transport.messageCount(in: "INBOX")
        XCTAssertEqual(count, 1)
    }

    func testGmailAppPasswordsSplitPromotionsWithXGMRAWAndOtherServersKeepOneInbox() async throws {
        let gmail = ScriptedMailbox(capabilities: ["MOVE", "UIDPLUS", "X-GM-EXT-1"])
        gmail.put("INBOX", [21, 22, 23])
        gmail.promotions = [22]
        let (transport, _) = makeTransport(gmail)
        XCTAssertTrue(transport.abilities.supportsPromotionsSplit)
        XCTAssertEqual(transport.abilities.folderDeletion, .keepsMessages, "Deleting a Gmail label keeps its mail")

        let promoted = try await transport.inbox(.promotions, pageToken: nil)
        let primary = try await transport.inbox(.primary, pageToken: nil)
        XCTAssertEqual(promoted.threads.map(\.id.threadID), ["7:22:INBOX"])
        XCTAssertEqual(primary.threads.map(\.id.threadID), ["7:23:INBOX", "7:21:INBOX"])
        XCTAssertEqual(gmail.commands(starting: "UID SEARCH"), [
            #"UID SEARCH X-GM-RAW "category:promotions OR category:social""#,
            #"UID SEARCH X-GM-RAW "-category:promotions -category:social""#,
        ])
        _ = try await transport.find(MailSearchQuery(text: "견적", from: "boss", hasAttachment: true), pageToken: nil)
        XCTAssertTrue(gmail.all.contains { $0.hasPrefix("SEARCH CHARSET UTF-8 X-GM-RAW {") }, "\(gmail.all)")

        let plain = ScriptedMailbox(capabilities: ["MOVE", "UIDPLUS"])
        plain.put("INBOX", [21, 22])
        plain.withFiles = [21]
        let (other, _) = makeTransport(plain, host: "imap.example.com")
        let none = try await other.inbox(.promotions, pageToken: nil)
        XCTAssertEqual(none.threads, [], "A server that does not sort mail keeps all of it in the inbox")
        let found = try await other.find(MailSearchQuery(from: "boss", hasAttachment: true), pageToken: nil)
        XCTAssertEqual(found.threads.map(\.id.threadID), ["7:21:INBOX"], "Attachments are found among what the server found")
        XCTAssertEqual(plain.commands(starting: "SEARCH"), [#"SEARCH FROM "boss""#])
        let served = try await other.find(MailSearchQuery(subject: "nothing like it"), pageToken: nil)
        XCTAssertEqual(served.threads.count, 2, "What the server found is not searched again here")
    }

    func testALostConnectionFailsTheBatchAndTheNextChangeConnectsAgain() async throws {
        let server = ScriptedMailbox(capabilities: ["MOVE", "UIDPLUS"])
        server.put("INBOX", [21, 22])
        let (transport, opener) = makeTransport(server, host: "imap.example.com")
        _ = try await transport.folders()
        opener.imapServers.first?.drop()

        let lost = await transport.change(["7:21:INBOX", "7:22:INBOX"], .archived)
        XCTAssertEqual(lost.failed.count, 2)
        XCTAssertEqual(lost.failed.values.first?.kind, .unavailable)
        XCTAssertEqual(server.uids(in: "INBOX"), [21, 22], "Nothing moved, so both come back to the list")

        let again = await transport.change(["7:21:INBOX"], .read(true))
        XCTAssertEqual(again.done.count, 1)
        XCTAssertEqual(opener.imapServers.count, 2)
    }

    private func makeTransport(_ server: ScriptedMailbox, host: String = "imap.gmail.com") -> (IMAPMailTransport, FakeMailOpener) {
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: server.answer) })
        let settings = MailServerSettings(preset: nil, imapHost: host, imapPort: 993, imapSecurity: .tls, imapUsername: "dana",
                                          smtpHost: "smtp.example.com", smtpPort: 465, smtpSecurity: .tls, smtpUsername: "dana")
        let id = UUID()
        let session = IMAPMailSession(id: id, address: "dana@example.com", settings: settings,
                                      credentials: InMemoryConnectorCredentialStore([id: .password("app password")]), sockets: opener)
        return (IMAPMailTransport(session: session, account: MailAccount(id: id, address: "dana@example.com", provider: .imap)), opener)
    }
}

final class ScriptedMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private let capabilities: String
    private var boxes: [String: [(uid: UInt32, deleted: Bool)]] = [:]
    private var next: [String: UInt32] = [:]
    private var selected = ""
    private var log: [String] = []
    private var _promotions: Set<UInt32> = []
    private var _withFiles: Set<UInt32> = []

    static let validity = ["INBOX": UInt32(7), "Clients": 9, "[Gmail]/Trash": 11, "Junk": 12, "Archive": 13]
    static let listed = [("INBOX", ""), ("Clients", ""), ("[Gmail]", #"\Noselect"#), ("[Gmail]/Trash", #"\Trash"#),
                         ("Junk", #"\Junk"#), ("Archive", #"\Archive"#)]

    init(capabilities: [String]) {
        self.capabilities = (["IMAP4rev1", "AUTH=PLAIN"] + capabilities).joined(separator: " ")
    }

    var all: [String] { lock.withLock { log } }
    func commands(starting prefix: String) -> [String] { all.filter { $0.hasPrefix(prefix + " ") } }
    func uids(in box: String) -> [UInt32] { lock.withLock { boxes[box, default: []].filter { !$0.deleted }.map(\.uid) } }
    var promotions: Set<UInt32> {
        get { lock.withLock { _promotions } }
        set { lock.withLock { _promotions = newValue } }
    }
    var withFiles: Set<UInt32> {
        get { lock.withLock { _withFiles } }
        set { lock.withLock { _withFiles = newValue } }
    }

    func put(_ box: String, _ uids: [UInt32]) {
        lock.withLock {
            boxes[box] = uids.map { ($0, false) }
            next[box] = (uids.max() ?? 0) + 1
        }
    }

    func markDeleted(_ box: String, _ uid: UInt32) {
        lock.withLock { boxes[box] = boxes[box]?.map { $0.uid == uid ? ($0.uid, true) : $0 } }
    }

    func answer(_ command: String, _ literal: Data?) -> (untagged: String, status: String) {
        lock.withLock {
            log.append(command)
            return respond(command)
        }
    }

    private func respond(_ command: String) -> (untagged: String, status: String) {
        let words = command.split(separator: " ").map(String.init)
        let quoted = command.split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        switch words.first ?? "" {
        case "AUTHENTICATE": return ("", "OK [CAPABILITY \(capabilities)] Signed in")
        case "LIST":
            return (Self.listed.map { #"* LIST (\HasNoChildren \#($0.1)) "/" "\#($0.0)""# + "\r\n" }.joined(), "OK List")
        case "SELECT":
            selected = quoted.first ?? ""
            let count = boxes[selected, default: []].count
            return ("* \(count) EXISTS\r\n* OK [UIDVALIDITY \(Self.validity[selected] ?? 5)] ok\r\n", "OK [READ-WRITE] Select")
        case "STATUS":
            let box = quoted.first ?? ""
            return ("* STATUS \"\(box)\" (MESSAGES \(boxes[box, default: []].count) UNSEEN 0 UIDNEXT \(next[box] ?? 1) "
                    + "UIDVALIDITY \(Self.validity[box] ?? 5))\r\n", "OK Status")
        case "CREATE", "RENAME", "DELETE": return ("", "OK Done")
        case "EXPUNGE":
            boxes[selected] = boxes[selected, default: []].filter { !$0.deleted }
            return ("", "OK Expunged")
        case "SEARCH":
            let here = boxes[selected, default: []]
            return ("* SEARCH\(here.indices.map { " \($0 + 1)" }.joined())\r\n", "OK Search")
        case "FETCH":
            let here = boxes[selected, default: []]
            let lines = IMAPClient.numbers(words[1]).compactMap { sequence -> String? in
                guard here.indices.contains(Int(sequence) - 1) else { return nil }
                return line(Int(sequence), here[Int(sequence) - 1])
            }
            return (lines.joined(), "OK Fetch")
        case "UID": return uid(Array(words.dropFirst()), quoted)
        default: return ("", "OK Done")
        }
    }

    private func uid(_ words: [String], _ quoted: [String]) -> (untagged: String, status: String) {
        let here = boxes[selected, default: []]
        switch words.first ?? "" {
        case "MOVE", "COPY":
            let wanted = IMAPClient.numbers(words[1]), target = quoted.first ?? ""
            let moving = here.filter { wanted.contains($0.uid) }.map(\.uid)
            let first = next[target] ?? 1
            let given = moving.indices.map { first + UInt32($0) }
            next[target] = first + UInt32(moving.count)
            boxes[target, default: []] += given.map { ($0, false) }
            if words[0] == "MOVE" { boxes[selected] = here.filter { !wanted.contains($0.uid) } }
            guard capabilities.contains("UIDPLUS") else { return ("", "OK Done") }
            let code = "COPYUID \(Self.validity[target] ?? 5) \(IMAPClient.sequenceSet(moving)) \(IMAPClient.sequenceSet(given))"
            return ("", "OK [\(code)] Done")
        case "STORE":
            let wanted = IMAPClient.numbers(words[1])
            if words.contains(where: { $0.contains("Deleted") }) {
                boxes[selected] = here.map { wanted.contains($0.uid) ? ($0.uid, true) : $0 }
            }
            return ("", "OK Stored")
        case "EXPUNGE":
            let wanted = IMAPClient.numbers(words[1])
            boxes[selected] = here.filter { !($0.deleted && wanted.contains($0.uid)) }
            return ("", "OK Expunged")
        case "SEARCH":
            let rest = words.dropFirst().joined(separator: " ")
            let found: [UInt32] = switch rest {
            case "DELETED": here.filter(\.deleted).map(\.uid)
            case "ALL": here.map(\.uid)
            case let raw where raw.hasPrefix("X-GM-RAW \"category"): here.map(\.uid).filter(_promotions.contains)
            case let raw where raw.hasPrefix("X-GM-RAW \"-category"): here.map(\.uid).filter { !_promotions.contains($0) }
            case let raw where raw.hasPrefix("UID "): here.map(\.uid).filter(IMAPClient.numbers(words[2]).contains)
            default: []
            }
            return ("* SEARCH\(found.map { " \($0)" }.joined())\r\n", "OK Search")
        case "FETCH":
            let wanted = IMAPClient.numbers(words[1])
            let lines = here.enumerated().filter { wanted.contains($0.element.uid) }.map { line($0.offset + 1, $0.element) }
            return (lines.joined(), "OK Fetch")
        default: return ("", "OK Done")
        }
    }

    private func line(_ sequence: Int, _ message: (uid: UInt32, deleted: Bool)) -> String {
        let uid = message.uid
        let plain = #"("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "8BIT" 48 1 NIL NIL NIL NIL)"#
        let structure = _withFiles.contains(uid)
            ? #"(\#(plain)("APPLICATION" "PDF" ("NAME" "quote.pdf") NIL NIL "BASE64" 8000 NIL ("ATTACHMENT" ("FILENAME" "quote.pdf")) NIL NIL) "MIXED" ("BOUNDARY" "b1") NIL NIL NIL)"#
            : plain
        let minute = String(format: "%02d", Int(uid % 60))
        return "* \(sequence) FETCH (UID \(uid) FLAGS (\(message.deleted ? "\\Deleted" : "")) INTERNALDATE \"02-Nov-2026 09:\(minute):00 +0900\" RFC822.SIZE 300 "
            + "ENVELOPE (\"Mon, 2 Nov 2026 09:00:00 +0900\" \"Message \(uid)\" ((\"Boss\" NIL \"boss\" \"example.com\")) NIL NIL "
            + "((NIL NIL \"dana\" \"example.com\")) NIL NIL NIL \"<m\(uid)@example.com>\") BODYSTRUCTURE \(structure))\r\n"
    }
}
