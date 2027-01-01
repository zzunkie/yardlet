import AppKit
import Foundation
import PDFKit
import XCTest
@testable import NativeHarnessClient
import YardletAgentTools

final class IMAPMailTransportTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_793_620_800)
    private static let drafts = "&x4TC3Lz0rQDVaA-"
    private static let sent = "&vPSwuNO4ycDVaA-"
    private static let settings = MailServerSettings(
        preset: nil, imapHost: "imap.example.com", imapPort: 993, imapSecurity: .tls, imapUsername: "dana@example.com",
        smtpHost: "smtp.example.com", smtpPort: 465, smtpSecurity: .tls, smtpUsername: "dana@example.com")

    func testFoldersListAndMessageOfAKoreanServerAndChangesAsFlagsAndMoves() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
        let session = makeSession(opener)
        let transport = IMAPMailTransport(session: session, account: MailAccount(id: session.id, address: "dana@example.com",
                                                                                 provider: .imap))

        let folders = try await transport.folders()
        XCTAssertEqual(folders.map(\.name), [L10n.string("Mail inbox"), "보낸편지함", "임시보관함", "스팸편지함", "휴지통", "거래처", "2026"])
        XCTAssertEqual(folders.map(\.role), [.inbox, .sent, .drafts, .spam, .trash, .label, .label])
        XCTAssertEqual(folders.map(\.depth), [0, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(folders.map(\.unreadCount), [1, nil, 0, 3, nil, nil, nil], "Unread in the inbox and spam; how many drafts")

        let page = try await transport.inbox(pageToken: nil)
        XCTAssertEqual(page.threads.map(\.subject), ["Price inside", "회의 자료"], "Newest first")
        XCTAssertEqual(page.threads.map(\.id.threadID), ["7:11:INBOX", "7:10:INBOX"])
        XCTAssertEqual(page.threads[1].senders, [MailAddress(name: "김철수", address: "chulsoo@example.kr")])
        XCTAssertEqual(page.threads[1].snippet, "내일 회의 자료 보내 드립니다.")
        XCTAssertEqual(page.threads[0].snippet, "Quote attached")
        XCTAssertEqual(page.threads.map(\.isUnread), [true, false])
        XCTAssertEqual(page.threads.map(\.isStarred), [true, false])
        XCTAssertEqual(page.threads.map(\.hasAttachments), [true, false])
        XCTAssertNil(page.nextPageToken)

        let thread = try await transport.thread("7:10:INBOX")
        let message = try XCTUnwrap(thread.messages.first)
        XCTAssertEqual(message.subject, "회의 자료")
        XCTAssertEqual(message.from, MailAddress(name: "김철수", address: "chulsoo@example.kr"))
        XCTAssertEqual(message.text, "내일 회의 자료 보내 드립니다.\n")
        XCTAssertEqual(message.messageID, "<a1@example.kr>")
        XCTAssertNil(thread.webURL)

        try await transport.change("7:11:INBOX", .read(true))
        try await transport.change("7:11:INBOX", .starred(false))
        try await transport.change("7:10:INBOX", .archived)

        let server = try XCTUnwrap(opener.imapServers.first)
        XCTAssertEqual(opener.opened, ["imap.example.com:993 tls"], "One connection for everything")
        XCTAssertEqual(server.commands, [
            "AUTHENTICATE PLAIN AGRhbmFAZXhhbXBsZS5jb20AY29ycmVjdCBob3JzZQ==",
            #"LIST "" "*""#,
            #"STATUS "INBOX" (MESSAGES UNSEEN UIDNEXT UIDVALIDITY)"#,
            #"STATUS "&x4TC3Lz0rQDVaA-" (MESSAGES UNSEEN UIDNEXT UIDVALIDITY)"#,
            #"STATUS "&wqTTONO4ycDVaA-" (MESSAGES UNSEEN UIDNEXT UIDVALIDITY)"#,
            #"SELECT "INBOX""#,
            "FETCH 1:2 (UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE BODY.PEEK[TEXT]<0.2048>)",
            "UID FETCH 10 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE)",
            "UID FETCH 10 (BODY.PEEK[])",
            #"UID STORE 11 +FLAGS.SILENT (\Seen)"#,
            #"UID STORE 11 -FLAGS.SILENT (\Flagged)"#,
            #"CREATE "Archive""#,
            #"LIST "" "*""#,
            #"UID MOVE 10 "Archive""#,
        ], "Reading peeks, so only the mailbox's own change marks a message read")
    }

    @MainActor
    func testMessageAttachmentIDsSaveTheSelectedPDFAndBoundTheServerResponse() async throws {
        let pdf = try mailAttachmentPDF("December statement")
        let encoded = pdf.base64EncodedString()
        let filename = "../../evil.pdf"
        let part = #"("APPLICATION" "PDF" NIL NIL NIL "BASE64" \#(encoded.utf8.count - 1) NIL ("ATTACHMENT" ("FILENAME" "\#(filename)")))"#
        let oversized = #"("APPLICATION" "ZIP" NIL NIL NIL "BINARY" 1000000000 NIL ("ATTACHMENT" ("FILENAME" "large.zip")))"#
        let raw = "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"\(filename)\"\r\n"
            + "Content-Transfer-Encoding: base64\r\n\r\n\(encoded)"
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: {
            FakeIMAPServer { command, literal in
                switch command {
                case "UID FETCH 11 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE)":
                    return ("* 1 FETCH (UID 11 RFC822.SIZE \(raw.utf8.count) BODYSTRUCTURE \(part))\r\n", "OK")
                case "UID FETCH 11 (BODY.PEEK[])":
                    return ("* 1 FETCH (UID 11 BODY[] {\(raw.utf8.count)}\r\n\(raw))\r\n", "OK")
                case "UID FETCH 12 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE)",
                     "UID FETCH 13 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE)":
                    let uid = command.split(separator: " ")[2]
                    return ("* 2 FETCH (UID \(uid) RFC822.SIZE 1000010000 BODYSTRUCTURE (\(oversized)\(part) \"MIXED\"))\r\n", "OK")
                case "UID FETCH 12 (BODY.PEEK[HEADER])":
                    return ("* 2 FETCH (UID 12 BODY[HEADER] {0}\r\n)\r\n", "OK")
                case "UID FETCH 12 (BODY.PEEK[2])":
                    return ("* 2 FETCH (UID 12 BODY[2] {\(encoded.utf8.count)}\r\n\(encoded))\r\n", "OK")
                case "UID FETCH 13 (BODY.PEEK[2])":
                    return ("* 3 FETCH (UID 13 BODY[2] {1000000000}\r\n", "OK")
                case "UID FETCH 14 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE)":
                    return ("* 4 FETCH (UID 14 RFC822.SIZE 5000000 BODYSTRUCTURE (\(Self.pictured(encoded))))\r\n", "OK")
                case "UID FETCH 14 (BODY.PEEK[HEADER] BODY.PEEK[1])":
                    let html = Self.picturedHTML
                    return ("* 4 FETCH (UID 14 BODY[HEADER] {0}\r\n BODY[1] {\(html.utf8.count)}\r\n\(html))\r\n", "OK")
                case "UID FETCH 14 (BODY.PEEK[2])":
                    let png = FakeGmailPNG.base64
                    return ("* 4 FETCH (UID 14 BODY[2] {\(png.utf8.count)}\r\n\(png))\r\n", "OK")
                default:
                    return state.answer(command, literal)
                }
            }
        })
        let center = ConnectorCenter(environment: .init(repository: InMemoryConnectorRepository(),
            credentials: InMemoryConnectorCredentialStore(), http: FakeAppStoreConnect(), userAgent: nil,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9", mailSockets: opener))
        let account = "dana@example.com"
        let record = try await center.addMailAccount(address: account, password: "correct horse",
                                                     settings: Self.settings, name: "Example Mail")
        await center.waitForConnection(record.id)
        let taskID = UUID()
        func read(_ messageID: String, attachmentID: ToolJSON? = nil) async throws -> AgentToolResult {
            var args: [String: ToolJSON] = ["account": .string(account), "messageId": .string(messageID)]
            args["attachmentId"] = attachmentID ?? .null
            let answer = await center.callConnectorTool(named: "mail_get_message", arguments: .object(args),
                                                        for: .init(taskID: taskID))
            return try XCTUnwrap(answer)
        }
        for (uid, attachmentID, size) in [(11, "0", pdf.count), (12, "2", encoded.utf8.count - 1)] {
            let id = "7:\(uid):INBOX"
            let listed = try await read(id)
            let message = try JSONDecoder().decode(ToolJSON.self, from: Data(listed.text.utf8))["messages"]?.arrayValue?.first
            let file = try XCTUnwrap(message?["attachments"]?.arrayValue?.last)
            let listedID = try XCTUnwrap(file["attachmentId"])
            XCTAssertEqual(listedID, .string(attachmentID))
            XCTAssertEqual(file["filename"], .string(filename))
            XCTAssertEqual(file["size"], .integer(Int64(size)))
            XCTAssertEqual(file["mimeType"], .string("application/pdf"))

            let saved = try await read(id, attachmentID: listedID)
            let answer = try JSONDecoder().decode(ToolJSON.self, from: Data(saved.text.utf8))
            let url = try checkedMailDownload(answer, taskID: taskID)
            XCTAssertEqual(url.lastPathComponent, "evil.pdf")
            XCTAssertEqual(answer["size"], .integer(Int64(pdf.count)))
            XCTAssertEqual(answer["mimeType"], .string("application/pdf"))
            XCTAssertEqual(try Data(contentsOf: url), pdf)
            XCTAssertTrue(PDFDocument(url: url)?.string?.contains("December statement") == true)
        }

        let tooLarge = L10n.string("Attachment exceeds the download size limit.")
        let missing = L10n.string("No attachment with that ID on this message.")
        for (message, attachment, detail) in [("7:12:INBOX", "1", tooLarge), ("7:12:INBOX", "../2", missing),
                                              ("7:13:INBOX", "2", tooLarge)] {
            let result = try await read(message, attachmentID: .string(attachment))
            XCTAssertTrue(result.isError && result.text.contains(detail), result.text)
        }
        let transport = try XCTUnwrap(center.mailAccounts().first?.1)
        XCTAssertTrue(transport.readsAttachments)
        let shares = MailProgressLog()
        let wanted = MailAttachment(id: "2", name: filename, size: encoded.utf8.count - 1, mimeType: "application/pdf")
        let large = try await transport.attachment(wanted, of: "7:12:INBOX", limit: MailAttachmentFiles.largest, progress: { shares.add($0) })
        XCTAssertEqual(large, pdf, "A file past the agents' limit is read whole for the mailbox")
        XCTAssertEqual(shares.values, shares.values.sorted())
        XCTAssertGreaterThan(shares.values.count, 0)
        let small = try await transport.attachment(MailAttachment(id: "0", name: filename, size: pdf.count, mimeType: "application/pdf"),
                                                   of: "7:11:INBOX", limit: MailAttachmentFiles.largest, progress: { _ in })
        XCTAssertEqual(small, pdf)
        do {
            _ = try await transport.attachment(MailAttachment(id: "1", name: "large.zip", size: 1_000_000_000, mimeType: "application/zip"),
                                               of: "7:12:INBOX", limit: MailAttachmentFiles.largest, progress: { _ in })
            XCTFail("A file larger than the mailbox opens is not read")
        } catch {}

        do {
            _ = try await transport.attachment(wanted, of: "7:12:INBOX", limit: 16, progress: { _ in })
            XCTFail("A file over the asked limit is not read")
        } catch is ConnectorResponseLimit {}

        let pictured = try await transport.thread("7:14:INBOX")
        let message = try XCTUnwrap(pictured.messages.first)
        XCTAssertEqual(message.attachments.map(\.name), ["contract.pdf"],
                       "A large message keeps an inline file and leaves out the picture its body shows")
        XCTAssertEqual(message.attachments.map(\.id), ["3"])
        XCTAssertTrue(message.html?.contains("data:image/png;base64,") == true)

        let commands = opener.imapServers.flatMap(\.commands)
        XCTAssertFalse(commands.contains("UID FETCH 12 (BODY.PEEK[1])"))
        XCTAssertFalse(commands.contains { $0.contains("../2") || $0.contains("STORE") })
    }

    private static let picturedHTML = #"<p>Logo <img src="cid:logo@example"></p>"#

    private static func pictured(_ pdf: String) -> String {
        #"("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "7BIT" \#(picturedHTML.utf8.count) 1 NIL NIL NIL)"#
            + #"("IMAGE" "PNG" NIL "<logo@example>" NIL "BASE64" \#(FakeGmailPNG.base64.utf8.count) NIL ("INLINE" NIL) NIL)"#
            + #"("APPLICATION" "PDF" NIL NIL NIL "BASE64" \#(pdf.utf8.count) NIL ("INLINE" ("FILENAME" "contract.pdf")) NIL)"#
            + #" "MIXED""#
    }

    func testAPictureTheBodyShowsIsNotListedAsAFile() {
        let png = FakeGmailPNG.base64
        let raw = "Content-Type: multipart/mixed; boundary=\"m\"\r\n\r\n--m\r\nContent-Type: multipart/related; boundary=\"r\"\r\n\r\n"
            + "--r\r\nContent-Type: text/html\r\n\r\n<p>Logo <img src=\"cid:logo@example\"></p>\r\n"
            + "--r\r\nContent-Type: image/png; name=\"logo.png\"\r\nContent-ID: <logo@example>\r\n"
            + "Content-Disposition: inline; filename=\"logo.png\"\r\nContent-Transfer-Encoding: base64\r\n\r\n\(png)\r\n--r--\r\n"
            + "--m\r\nContent-Type: text/plain; name=\"notes.txt\"\r\nContent-Disposition: attachment; filename=\"notes.txt\"\r\n\r\n"
            + "notes\r\n--m--\r\n"
        let message = IMAPMailSession.message(MIMEMessage.parse(Data(raw.utf8)), id: "7:1:INBOX", flags: [], date: Date())
        XCTAssertEqual(message.attachments.map(\.name), ["notes.txt"])
        XCTAssertEqual(message.attachments.map(\.id), ["1"], "A file keeps its place among the message's parts")
        XCTAssertTrue(message.html?.contains("data:image/png;base64,") == true)
    }

    func testGmailThreadReferenceUsesTheAPIIdentifier() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: {
            FakeIMAPServer { command, literal in
                if command.hasSuffix(" X-GM-THRID)") {
                    return ("* 1 FETCH (UID 10 X-GM-THRID 18446744073709551614 RFC822.SIZE 300)\r\n", "OK")
                }
                let (data, status) = state.answer(command, literal)
                return (data, status.replacingOccurrences(of: "IMAP4rev1", with: "IMAP4rev1 X-GM-EXT-1"))
            }
        })
        let thread = try await makeSession(opener).thread("7:10:INBOX")
        XCTAssertEqual(thread.gmailThreadID, "fffffffffffffffe")
        XCTAssertEqual(thread.summary.id.threadID, "7:10:INBOX")
    }

    func testADraftIsSavedInDraftsAndSentWithoutItsBccWithACopyInSent() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) }, sent: { state.sent($0) })
        let session = makeSession(opener)
        let transport = IMAPMailTransport(session: session, account: MailAccount(id: session.id, address: "dana@example.com",
                                                                                 provider: .imap))
        var composition = MailComposition(accountID: session.id, to: "Haneul <haneul@example.com>", bcc: "min@example.com",
                                          subject: "견적", body: "첨부 확인 부탁드립니다.")
        let first = try await transport.saveDraft(composition)
        XCTAssertEqual(first, "9:1:\(Self.drafts)")
        composition.draftID = first
        composition.body = "첨부 확인 부탁드립니다. 금요일까지요."
        let second = try await transport.saveDraft(composition)
        XCTAssertEqual(second, "9:2:\(Self.drafts)")

        let draft = String(decoding: try XCTUnwrap(state.appended.last), as: UTF8.self)
        for line in ["From: dana@example.com", "To: Haneul <haneul@example.com>", "Bcc: min@example.com",
                     "Subject: =?UTF-8?B?6rKs7KCB?="] {
            XCTAssertTrue(draft.contains(line + "\r\n"), line)
        }
        XCTAssertNotNil(draft.range(of: #"Message-ID: <[0-9a-f-]+@example\.com>\r\n"#, options: .regularExpression))
        XCTAssertTrue(draft.hasPrefix("From: "), "The account sends it, so the draft says so")

        let kept = try await transport.sendDraft(second).draftKept
        XCTAssertFalse(kept, "Removed from Drafts")

        let smtp = try XCTUnwrap(opener.smtpServers.first)
        XCTAssertEqual(smtp.commands, ["EHLO [127.0.0.1]", "AUTH PLAIN AGRhbmFAZXhhbXBsZS5jb20AY29ycmVjdCBob3JzZQ==",
                                       "MAIL FROM:<dana@example.com>", "RCPT TO:<haneul@example.com>",
                                       "RCPT TO:<min@example.com>", "DATA", "QUIT"])
        XCTAssertFalse(smtp.message.contains("Bcc:"), "The Bcc goes in the envelope only")
        XCTAssertTrue(smtp.message.contains("To: Haneul <haneul@example.com>"))
        XCTAssertEqual(state.appended.count, 3, "Two saves and the Sent copy")
        let draftMessageID = try XCTUnwrap(MIMEMessage.parse(state.appended[1]).header("Message-ID"))
        let sentCopy = try XCTUnwrap(state.appended.last)
        let sentMessageID = try XCTUnwrap(MIMEMessage.parse(sentCopy).header("Message-ID"))
        let smtpMessageID = try XCTUnwrap(MIMEMessage.parse(Data(smtp.message.utf8)).header("Message-ID"))
        XCTAssertNotEqual(sentMessageID, draftMessageID, "Sending issues a fresh Message-ID distinct from the draft")
        XCTAssertEqual(sentMessageID, smtpMessageID, "Sent copy keeps the Message-ID sent over SMTP")
        XCTAssertEqual(sentCopy, IMAPMailSession.replacingMessageID(in: state.appended[1], with: sentMessageID),
                       "Sent keeps the message as saved, its Bcc with it, with the fresh Message-ID")

        let server = try XCTUnwrap(opener.imapServers.first)
        let date = "\"02-Nov-2026 12:00:00 +0000\""
        XCTAssertEqual(server.commands.map { $0.replacingOccurrences(of: #"<[0-9a-f-]+@example\.com>"#, with: "<id>",
                                                                     options: .regularExpression) }, [
            "AUTHENTICATE PLAIN AGRhbmFAZXhhbXBsZS5jb20AY29ycmVjdCBob3JzZQ==",
            #"LIST "" "*""#,
            #"APPEND "\#(Self.drafts)" (\Draft \Seen) \#(date) {literal}"#,
            #"SELECT "\#(Self.drafts)""#,
            #"APPEND "\#(Self.drafts)" (\Draft \Seen) \#(date) {literal}"#,
            #"SELECT "\#(Self.drafts)""#,
            #"UID STORE 1 +FLAGS.SILENT (\Deleted)"#,
            "UID EXPUNGE 1",
            "UID FETCH 2 (BODY.PEEK[])",
            #"SELECT "\#(Self.sent)""#,
            #"APPEND "\#(Self.sent)" (\Seen) \#(date) {literal}"#,
            #"SELECT "\#(Self.drafts)""#,
            #"UID STORE 2 +FLAGS.SILENT (\Deleted)"#,
            "UID EXPUNGE 2",
        ], "Sent was empty, so there was no copy to look for")

        state.filesSentCopies = true
        composition.draftID = nil
        let third = try await transport.saveDraft(composition)
        let before = server.commands.count
        let keptAgain = try await transport.sendDraft(third).draftKept
        XCTAssertFalse(keptAgain)
        XCTAssertEqual(state.folder(Self.sent).count, 2, "The client's copy of the first, the server's of this one")
        XCTAssertEqual(Array(server.commands[before...]), [
            "UID FETCH 4 (BODY.PEEK[])",
            #"SELECT "\#(Self.sent)""#,
            "FETCH 1:2 (UID ENVELOPE)",
            #"SELECT "\#(Self.drafts)""#,
            #"UID STORE 4 +FLAGS.SILENT (\Deleted)"#,
            "UID EXPUNGE 4",
        ])
    }

    func testAGmailDraftLeavesThroughTrashAndASendFinishesOnAFreshConnectionWithoutSendingTwice() async throws {
        let trash = "&1zTJwNG1-"
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: {
            FakeIMAPServer { command, literal in
                if command.hasPrefix("UID MOVE ") {
                    let uid = command.split(separator: " ")[2]
                    return ("* OK [COPYUID 9 \(uid) 4\(uid)]\r\n* 1 EXPUNGE\r\n", "OK Move completed")
                }
                let (data, status) = state.answer(command, literal)
                return (data, status.replacingOccurrences(of: "IMAP4rev1", with: "IMAP4rev1 X-GM-EXT-1"))
            }
        }, sent: { state.sent($0) })
        var settings = Self.settings
        settings.smtpHost = "smtp.gmail.com"
        let session = makeSession(opener, settings: settings)
        let transport = IMAPMailTransport(session: session, account: MailAccount(id: session.id, address: "dana@example.com",
                                                                                 provider: .imap))
        var composition = MailComposition(accountID: session.id, to: "haneul@example.com", subject: "견적", body: "첨부")
        composition.draftID = try await transport.saveDraft(composition)
        let draft = try await transport.saveDraft(composition)
        XCTAssertEqual(draft, "9:2:\(Self.drafts)")
        let first = try XCTUnwrap(opener.imapServers.first)
        XCTAssertEqual(Array(first.commands.suffix(4)), [
            #"UID MOVE 1 "\#(trash)""#, #"SELECT "\#(trash)""#, #"UID STORE 41 +FLAGS.SILENT (\Deleted)"#, "UID EXPUNGE 41",
        ], "Gmail drops a draft by moving it to Trash and deleting it there")

        opener.dropsIMAPOnSend = true
        let kept = try await transport.sendDraft(draft).draftKept
        XCTAssertFalse(kept)
        XCTAssertEqual(opener.smtpServers.count, 1)
        XCTAssertEqual(opener.smtpServers.first?.commands.filter { $0 == "DATA" }.count, 1, "Sent once")
        let draftMessageID = try XCTUnwrap(MIMEMessage.parse(try XCTUnwrap(state.appended.last)).header("Message-ID"))
        let smtpMessageID = try XCTUnwrap(MIMEMessage.parse(Data((opener.smtpServers.first?.message ?? "").utf8)).header("Message-ID"))
        XCTAssertNotEqual(smtpMessageID, draftMessageID, "Gmail SMTP receives a fresh Message-ID so deleting the draft cannot remove Sent")
        XCTAssertTrue(state.folder(Self.sent).isEmpty, "Gmail's SMTP files the Sent copy itself")
        XCTAssertEqual(opener.imapServers.count, 2)
        XCTAssertEqual(opener.imapServers.last?.commands.dropFirst(), [
            #"SELECT "\#(Self.drafts)""#, #"LIST "" "*""#, #"UID MOVE 2 "\#(trash)""#, #"SELECT "\#(trash)""#,
            #"UID STORE 42 +FLAGS.SILENT (\Deleted)"#, "UID EXPUNGE 42",
        ], "The connection closed while the message went out, so a new one removes the draft")

        opener.dropsIMAPOnSend = false
        let discarded = try await transport.saveDraft(MailComposition(accountID: session.id, to: "min@example.com", body: "Price"))
        try await transport.discardDraft(discarded)
        XCTAssertEqual(opener.imapServers.last?.commands.suffix(2).first, #"UID STORE 43 +FLAGS.SILENT (\Deleted)"#)

        opener.dropsIMAPOnSend = true
        let unsent = try await transport.saveDraft(MailComposition(accountID: session.id, to: "min@example.com", body: "Price"))
        state.refusesSignIn = true
        let runner = MailAccountToolRunner(transport: transport, account: transport.account)
        let answer = try await runner.call(MailAccountToolCatalog.sendDraft, .object(["draftId": .string(unsent)]))
        XCTAssertFalse(answer.isError, "The message went out, so the send did not fail")
        let reply = try JSONDecoder().decode(ToolJSON.self, from: Data(answer.text.utf8))
        XCTAssertEqual(reply["sent"], .bool(true))
        XCTAssertEqual(reply["draftKept"], .bool(true), answer.text)
        XCTAssertTrue(reply["warning"]?.stringValue?.contains("Do not send it again") == true, answer.text)
        XCTAssertEqual(opener.smtpServers.count, 2, "Each send went out once")
    }

    func testGmailSendDraftUsesAFreshMessageIDSoDeletingTheDraftKeepsTheSentCopy() async throws {
        let gmailDrafts = "[Gmail]/Drafts"
        let gmailSent = "[Gmail]/Sent Mail"
        let gmailTrash = "[Gmail]/Trash"

        final class DeduplicatingGmailStore: @unchecked Sendable {
            private let lock = NSLock()
            struct Stored {
                var id: Int
                var data: Data
                var messageID: String?
                var labels: Set<String>
                var uids: [String: UInt32]
            }
            private var nextID = 1
            private var nextUID: [String: UInt32] = [:]
            private var selected = ""
            private var items: [Stored] = []

            func append(to folder: String, data: Data) -> UInt32 {
                lock.withLock {
                    let messageID = MIMEMessage.parse(data).header("Message-ID")?.trimmingCharacters(in: .whitespaces)
                    let uid = allocateUID(in: folder)
                    if let messageID, let index = items.firstIndex(where: { $0.messageID == messageID }) {
                        items[index].labels.insert(folder)
                        items[index].uids[folder] = uid
                        return uid
                    }
                    let id = nextID
                    nextID += 1
                    items.append(Stored(id: id, data: data, messageID: messageID, labels: [folder], uids: [folder: uid]))
                    return uid
                }
            }

            func deliverViaGmailSMTP(_ data: Data, sentFolder: String) {
                _ = append(to: sentFolder, data: data)
            }

            func messages(in folder: String) -> [Data] {
                lock.withLock { items.filter { $0.labels.contains(folder) }.map(\.data) }
            }

            func answer(_ command: String, _ literal: Data?, drafts: String, sent: String, trash: String) -> (String, String) {
                lock.withLock {
                    switch command {
                    case let auth where auth.hasPrefix("AUTHENTICATE PLAIN"):
                        return ("", "OK [CAPABILITY IMAP4rev1 UIDPLUS MOVE SPECIAL-USE X-GM-EXT-1] Signed in")
                    case let list where list.hasPrefix(#"LIST "" "*""#):
                        let boxes = [
                            #"* LIST (\HasNoChildren) "/" "INBOX""#,
                            #"* LIST (\HasNoChildren \Drafts) "/" "\#(drafts)""#,
                            #"* LIST (\HasNoChildren \Sent) "/" "\#(sent)""#,
                            #"* LIST (\HasNoChildren \Trash) "/" "\#(trash)""#,
                        ]
                        return (boxes.joined(separator: "\r\n") + "\r\n", "OK List completed")
                    case let select where select.hasPrefix("SELECT"):
                        selected = String(select.split(separator: "\"")[1])
                        let count = items.filter { $0.labels.contains(selected) }.count
                        return ("* \(count) EXISTS\r\n* OK [UIDVALIDITY 9] UIDs valid\r\n", "OK [READ-WRITE] Select completed")
                    case let append where append.hasPrefix("APPEND"):
                        let folder = String(append.split(separator: "\"")[1])
                        let uid = allocateUID(in: folder)
                        let data = literal ?? Data()
                        let messageID = MIMEMessage.parse(data).header("Message-ID")?.trimmingCharacters(in: .whitespaces)
                        if let messageID, let index = items.firstIndex(where: { $0.messageID == messageID }) {
                            items[index].labels.insert(folder)
                            items[index].uids[folder] = uid
                        } else {
                            let id = nextID
                            nextID += 1
                            items.append(Stored(id: id, data: data, messageID: messageID, labels: [folder], uids: [folder: uid]))
                        }
                        return ("", "OK [APPENDUID 9 \(uid)] Append completed")
                    case let fetch where fetch.hasPrefix("UID FETCH") && fetch.hasSuffix("(BODY.PEEK[])"):
                        let uid = UInt32(fetch.split(separator: " ")[2]) ?? 0
                        guard let item = items.first(where: { $0.labels.contains(selected) && $0.uids[selected] == uid }) else {
                            return ("", "OK Fetch completed")
                        }
                        let text = String(decoding: item.data, as: UTF8.self)
                        return ("* 1 FETCH (UID \(uid) BODY[] {\(text.utf8.count)}\r\n\(text))\r\n", "OK Fetch completed")
                    case let move where move.hasPrefix("UID MOVE "):
                        let parts = move.split(separator: " ", maxSplits: 3)
                        let uid = UInt32(parts[2]) ?? 0
                        let target = String(parts[3].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
                        guard let index = items.firstIndex(where: { $0.labels.contains(selected) && $0.uids[selected] == uid }) else {
                            return ("", "OK Move completed")
                        }
                        let movedUID = allocateUID(in: target)
                        if target == trash {
                            items[index].labels = [trash]
                            items[index].uids = [trash: movedUID]
                        } else {
                            items[index].labels.remove(selected)
                            items[index].uids.removeValue(forKey: selected)
                            items[index].labels.insert(target)
                            items[index].uids[target] = movedUID
                        }
                        return ("* OK [COPYUID 9 \(uid) \(movedUID)]\r\n* 1 EXPUNGE\r\n", "OK Move completed")
                    case let expunge where expunge.hasPrefix("UID EXPUNGE "):
                        let uid = UInt32(expunge.split(separator: " ")[2]) ?? 0
                        if selected == trash {
                            items.removeAll { $0.labels.contains(trash) && $0.uids[trash] == uid }
                        } else if let index = items.firstIndex(where: { $0.labels.contains(selected) && $0.uids[selected] == uid }) {
                            items[index].labels.remove(selected)
                            items[index].uids.removeValue(forKey: selected)
                        }
                        return ("", "OK Expunge completed")
                    default:
                        return ("", "OK Done")
                    }
                }
            }

            private func allocateUID(in folder: String) -> UInt32 {
                let uid = (nextUID[folder] ?? 0) + 1
                nextUID[folder] = uid
                return uid
            }
        }

        let store = DeduplicatingGmailStore()
        let opener = FakeMailOpener(imap: {
            FakeIMAPServer { command, literal in
                store.answer(command, literal, drafts: gmailDrafts, sent: gmailSent, trash: gmailTrash)
            }
        }, sent: { data in
            store.deliverViaGmailSMTP(data, sentFolder: gmailSent)
        })
        var settings = Self.settings
        settings.imapHost = "imap.gmail.com"
        settings.smtpHost = "smtp.gmail.com"
        let session = makeSession(opener, settings: settings)
        let transport = IMAPMailTransport(session: session, account: MailAccount(id: session.id, address: "dana@example.com",
                                                                                 provider: .imap))

        let composition = MailComposition(accountID: session.id, to: "haneul@example.com", bcc: "min@example.com",
                                          subject: "Follow up", body: "Ready to ship.", inReplyTo: "<parent@example.com>",
                                          references: "<root@example.com> <parent@example.com>")
        let draftID = try await transport.saveDraft(composition)
        let draftRaw = try XCTUnwrap(store.messages(in: gmailDrafts).first)
        let draftMessageID = try XCTUnwrap(MIMEMessage.parse(draftRaw).header("Message-ID"))

        let result = try await transport.sendDraft(draftID)
        XCTAssertFalse(result.draftKept)
        XCTAssertTrue(store.messages(in: gmailDrafts).isEmpty, "Draft was removed from Drafts")
        XCTAssertTrue(store.messages(in: gmailTrash).isEmpty, "Draft was expunged from Trash")
        let sentMessages = store.messages(in: gmailSent)
        XCTAssertEqual(sentMessages.count, 1, "Sent copy must survive deleting the draft on Gmail")
        let sentPart = MIMEMessage.parse(try XCTUnwrap(sentMessages.first))
        let sentMessageID = try XCTUnwrap(sentPart.header("Message-ID"))
        XCTAssertNotEqual(sentMessageID, draftMessageID)
        XCTAssertEqual(sentPart.header("In-Reply-To"), "<parent@example.com>")
        XCTAssertEqual(sentPart.header("References"), "<root@example.com> <parent@example.com>")
        XCTAssertNil(sentPart.header("Bcc"))

        let externalDraft = Data("From: dana@example.com\r\nTo: haneul@example.com\r\nSubject: Web draft\r\n\r\nNo message ID yet.\r\n".utf8)
        let externalUID = store.append(to: gmailDrafts, data: externalDraft)
        let externalResult = try await transport.sendDraft("9:\(externalUID):\(gmailDrafts)")
        XCTAssertFalse(externalResult.draftKept)
        XCTAssertTrue(store.messages(in: gmailDrafts).isEmpty)
        XCTAssertEqual(store.messages(in: gmailSent).count, 2)
        let externalSentID = MIMEMessage.parse(try XCTUnwrap(store.messages(in: gmailSent).last)).header("Message-ID")
        XCTAssertNotNil(externalSentID?.range(of: #"^<[0-9a-f-]+@example\.com>$"#, options: .regularExpression))
    }

    func testReplacingMessageIDHandlesFoldedDuplicateMissingAndBodyHeaders() {
        let foldedAndDuplicate = Data([
            "From: dana@example.com",
            "message-id:",
            " <old-1@example.com>",
            "Subject: Test",
            "Message-ID : <old-2@example.com>",
            "\t(comment)",
            "Content-Type: text/plain",
            "",
            "Message-ID: <body-must-stay@example.com>",
            "Hello",
        ].joined(separator: "\r\n").utf8)
        let replaced = String(decoding: IMAPMailSession.replacingMessageID(in: foldedAndDuplicate, with: "<fresh@example.com>"),
                              as: UTF8.self)
        XCTAssertEqual(replaced, [
            "From: dana@example.com",
            "Message-ID: <fresh@example.com>",
            "Subject: Test",
            "Content-Type: text/plain",
            "",
            "Message-ID: <body-must-stay@example.com>",
            "Hello",
        ].joined(separator: "\r\n"))

        let missingLF = Data("From: dana@example.com\nTo: haneul@example.com\n\nBody\n".utf8)
        let inserted = String(decoding: IMAPMailSession.replacingMessageID(in: missingLF, with: "<fresh@example.com>"), as: UTF8.self)
        XCTAssertEqual(inserted, "From: dana@example.com\nTo: haneul@example.com\nMessage-ID: <fresh@example.com>\n\nBody\n")
    }

    func testAFolderWhoseUIDValidityIsZeroListsReadsWritesAndWatches() async throws {
        let state = FakeMailState()
        state.inbox = (validity: 0, next: 12, messages: 2, unseen: 1)
        state.folderValidity = 0
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) }, sent: { state.sent($0) })
        let session = makeSession(opener)
        let transport = IMAPMailTransport(session: session, account: MailAccount(id: session.id, address: "dana@example.com",
                                                                                 provider: .imap))
        let page = try await transport.inbox(pageToken: nil)
        XCTAssertEqual(page.threads.map(\.id.threadID), ["0:11:INBOX", "0:10:INBOX"])
        let found = try await transport.search("Price", pageToken: nil)
        XCTAssertEqual(found.threads.map(\.id.threadID), ["0:11:INBOX"])
        let thread = try await transport.thread("0:10:INBOX")
        XCTAssertEqual(thread.messages.first?.subject, "회의 자료")
        try await transport.change("0:11:INBOX", .read(true))
        XCTAssertThrowsError(try IMAPMessageRef.parse("0:0:INBOX"))

        var composition = MailComposition(accountID: session.id, to: "haneul@example.com", body: "첨부")
        composition.draftID = try await transport.saveDraft(composition)
        XCTAssertEqual(composition.draftID, "0:1:\(Self.drafts)")
        let draft = try await transport.saveDraft(composition)
        XCTAssertEqual(draft, "0:2:\(Self.drafts)")
        let kept = try await transport.sendDraft(draft).draftKept
        XCTAssertFalse(kept)
        let discarded = try await transport.saveDraft(MailComposition(accountID: session.id, to: "min@example.com", body: "Price"))
        try await transport.discardDraft(discarded)
        let server = try XCTUnwrap(opener.imapServers.first)
        for uid in [1, 2, 4] { XCTAssertTrue(server.commands.contains("UID EXPUNGE \(uid)"), "\(uid): \(server.commands)") }

        let cursor = try await transport.changeCursor()
        XCTAssertEqual(cursor, "0:12:2:1")
        state.inbox = (validity: 0, next: 14, messages: 4, unseen: 2)
        let arrived = try await transport.changes(since: cursor)
        XCTAssertEqual(arrived.arrivedThreadIDs, ["0:13:INBOX"])
    }

    func testNewMailIsTheInboxStatusAndTheUnreadMessagesAfterTheLastUID() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
        let transport = IMAPMailTransport(session: makeSession(opener), account: MailAccount(id: UUID(), address: "dana@example.com",
                                                                                             provider: .imap))
        let cursor = try await transport.changeCursor()
        XCTAssertEqual(cursor, "7:12:2:1")
        let quiet = try await transport.changes(since: cursor)
        XCTAssertEqual(quiet, MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: []))

        state.inbox = (validity: 7, next: 14, messages: 4, unseen: 2)
        let arrived = try await transport.changes(since: cursor)
        XCTAssertEqual(arrived, MailChanges(cursor: "7:14:4:2", changed: true, arrivedThreadIDs: ["7:13:INBOX"]))

        state.inbox = (validity: 8, next: 3, messages: 2, unseen: 0)
        let renumbered = try await transport.changes(since: "7:14:4:2")
        XCTAssertEqual(renumbered, MailChanges(cursor: "8:3:2:0", changed: true, arrivedThreadIDs: []),
                       "New UIDs read the inbox again and tell nothing")
        let server = try XCTUnwrap(opener.imapServers.first)
        XCTAssertTrue(server.commands.contains("FETCH 3:4 (UID FLAGS)"), "UIDs 12 and 13 at most, the last two")
        XCTAssertFalse(server.commands.contains { $0.contains("SEARCH") })
    }

    func testSearchFallsBackToSubjectAndSenderAndSaysWhenTheServerCannotSearch() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
        let transport = IMAPMailTransport(session: makeSession(opener), account: MailAccount(id: UUID(), address: "dana@example.com",
                                                                                             provider: .imap))
        let found = try await transport.search("Price", pageToken: nil)
        XCTAssertEqual(found.threads.map(\.id.threadID), ["7:11:INBOX"])
        XCTAssertEqual(found.threads.map(\.subject), ["Price inside"])
        let none = try await transport.search("Invoice", pageToken: nil)
        XCTAssertTrue(none.threads.isEmpty)

        let server = try XCTUnwrap(opener.imapServers.first)
        XCTAssertEqual(server.commands.dropFirst(2), [
            #"SELECT "INBOX""#,
            #"SEARCH TEXT "Price""#,
            #"SEARCH OR SUBJECT "Price" FROM "Price""#,
            "FETCH 2 (UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE BODY.PEEK[TEXT]<0.2048>)",
            #"SELECT "\#(Self.sent)""#,
            #"SELECT "INBOX""#,
            #"SEARCH TEXT "Invoice""#,
            #"SEARCH OR SUBJECT "Invoice" FROM "Invoice""#,
            "SEARCH 2",
            #"SELECT "\#(Self.sent)""#,
        ], "Sent is empty, so it is not searched")

        let runner = MailAccountToolRunner(transport: transport, account: transport.account)
        _ = try await transport.saveDraft(MailComposition(accountID: transport.account.id, to: "min@example.com", body: "Price"))
        let searchedBefore = server.commands.count
        let scoped = try await runner.call(MailAccountToolCatalog.searchMessages,
                                           .object(["query": .string("Price"), "folderId": .string(Self.drafts)]))
        XCTAssertFalse(scoped.isError, scoped.text)
        XCTAssertTrue(scoped.text.contains(Self.drafts), scoped.text)
        XCTAssertEqual(server.commands.dropFirst(searchedBefore).filter { $0.hasPrefix("SELECT") }, [#"SELECT "\#(Self.drafts)""#],
                       "Only the folder named")
        let unknown = try await runner.call(MailAccountToolCatalog.searchMessages,
                                            .object(["query": .string("Price"), "folderId": .string("Nowhere")]))
        XCTAssertTrue(unknown.isError && unknown.text.contains("list_folders"), unknown.text)

        state.searchesNothing = true
        do {
            _ = try await transport.search("Price", pageToken: nil)
            XCTFail("A server that finds nothing, not even its last message, has no search to offer")
        } catch {
            XCTAssertEqual((error as? MailFailure)?.kind, .unavailable)
        }
    }

    @MainActor
    func testGoogleAccountsMissingFromTheMailboxConnectWithAnAppPasswordOverGmailServers() async throws {
        func gmail(_ address: String, status: ConnectorRecord.Status = .connected, mailbox: Bool = false) -> ConnectorRecord {
            var record = ConnectorRecord(name: "Gmail", slug: "gmail_\(address.prefix(4))", serverURL: LocalConnectorService.gmail.address,
                                         authorization: .oauth, status: status, localService: .gmail, account: address,
                                         accountSignInID: UUID())
            if mailbox { record.googleMailboxSignIn = true }
            return record
        }
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
        let credentials = InMemoryConnectorCredentialStore()
        var environment = ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: [
                gmail("Ops@Company.test"), gmail("person@example.test", mailbox: true), gmail("solo@example.test"),
                gmail("lapsed@example.test", status: .signInRequired),
            ]),
            credentials: credentials, http: FakeAppStoreConnect(), userAgent: nil,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9", now: { Self.now })
        environment.mailSockets = opener
        let center = ConnectorCenter(environment: environment)
        XCTAssertEqual(center.googleAccountsMissingFromMailbox.compactMap(\.address), ["Ops@Company.test", "solo@example.test"])
        XCTAssertEqual(center.googleAccounts.filter(center.isShownInMailbox).compactMap(\.address), ["person@example.test"])

        let record = try await GoogleMailboxAppPasswordSheet.add("ops@company.test", password: " abcd efgh ijkl mnop ", to: center)
        await center.waitForConnection(record.id)
        XCTAssertEqual(record.mailServer?.imapHost, "imap.gmail.com")
        XCTAssertEqual(record.mailServer?.imapPort, 993)
        XCTAssertEqual(record.mailServer?.smtpHost, "smtp.gmail.com")
        XCTAssertEqual(record.mailServer?.smtpPort, 465)
        XCTAssertEqual(record.mailServer?.imapUsername, "ops@company.test")
        XCTAssertTrue(opener.opened.allSatisfy { $0 == "imap.gmail.com:993 tls" } && !opener.opened.isEmpty, "\(opener.opened)")
        XCTAssertEqual(try credentials.load(record.id),
                       ConnectorCredential.password("abcdefghijklmnop").bound(to: try XCTUnwrap(record.mailServer).credentialDestination))
        XCTAssertEqual(center.googleAccountsMissingFromMailbox.compactMap(\.address), ["solo@example.test"])
    }

    @MainActor
    func testAddingAnAccountChecksBothServersAndKeepsThePasswordInTheSecureStoreOnly() async throws {
        let state = FakeMailState()
        let opener = FakeMailOpener(imap: { FakeIMAPServer(answer: state.answer) })
        let credentials = InMemoryConnectorCredentialStore()
        let repository = InMemoryConnectorRepository()
        var environment = ConnectorCenter.Environment(
            repository: repository, credentials: credentials, http: FakeAppStoreConnect(), userAgent: nil,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9", now: { Self.now })
        environment.mailSockets = opener
        let center = ConnectorCenter(environment: environment)

        state.refusesSignIn = true
        do {
            _ = try await center.addMailAccount(address: "dana@example.com", password: "correct horse", settings: Self.settings,
                                                name: "Example Mail")
            XCTFail("A refused password adds no account")
        } catch {
            XCTAssertEqual((error as? MailFailure)?.kind, .signInRequired)
        }
        XCTAssertTrue(center.connectors.isEmpty, "A refused password stores nothing")
        XCTAssertTrue(opener.smtpServers.isEmpty, "SMTP is checked only once IMAP accepted the password")

        state.refusesSignIn = false
        let record = try await center.addMailAccount(address: "dana@example.com", password: "correct horse",
                                                     settings: Self.settings, name: "Example Mail")
        await center.waitForConnection(record.id)
        let connected = try XCTUnwrap(center.record(record.id))
        XCTAssertEqual(connected.status, .connected, center.failures[record.id] ?? "")
        XCTAssertEqual(connected.slug, "mail")
        XCTAssertEqual(connected.mailServer, Self.settings)
        XCTAssertEqual(try credentials.load(record.id),
                       ConnectorCredential.password("correct horse").bound(to: Self.settings.credentialDestination))
        let file = String(decoding: try JSONEncoder().encode(repository.records), as: UTF8.self)
        XCTAssertFalse(file.contains("correct horse"), "No password in connectors.json")

        var moved = connected
        moved.mailServer?.imapHost = "imap.elsewhere.test"
        var elsewhere = environment
        elsewhere.repository = InMemoryConnectorRepository(records: [moved])
        let other = ConnectorCenter(environment: elsewhere)
        let opened = opener.opened.count
        other.connect(moved.id)
        await other.waitForConnection(moved.id)
        XCTAssertNotEqual(other.record(moved.id)?.status, .connected)
        XCTAssertEqual(opener.opened.count, opened, "Nothing is opened toward the other server")
        XCTAssertEqual(opener.smtpServers.first?.commands, ["EHLO [127.0.0.1]",
                                                            "AUTH PLAIN AGRhbmFAZXhhbXBsZS5jb20AY29ycmVjdCBob3JzZQ==", "QUIT"],
                       "The check sends nothing")

        let names = await center.connectorTools(for: ConnectorToolContext()).compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names, MailAccountToolCatalog.tools.compactMap { $0["name"]?.stringValue }.map { "mail_\($0)" })
        let accounts = center.mailAccounts()
        XCTAssertEqual(accounts.map(\.0.provider), [.imap])
        XCTAssertEqual(accounts.map(\.0.serviceName), ["Example Mail"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-imap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let quote = folder.appending(path: "견적서.pdf".decomposedStringWithCanonicalMapping)
        try Data(repeating: 7, count: 2_048).write(to: quote)
        let notes = folder.appending(path: "notes.md")
        try Data("# 견적 메모".utf8).write(to: notes)
        let context = ConnectorToolContext(workspaceRoots: [folder])
        let made = try XCTUnwrapAsync(await center.callConnectorTool(named: "mail_create_draft", arguments: .object([
            "account": .string("dana@example.com"), "to": .array([.string("haneul@example.com")]), "subject": .string("견적"), "body": .string("첨부 확인 부탁드립니다."),
            "attachments": .array([.string(quote.path(percentEncoded: false)), .string(notes.path(percentEncoded: false))])
        ]), for: context))
        XCTAssertFalse(made.isError, made.text)
        let answer = try JSONDecoder().decode(ToolJSON.self, from: Data(made.text.utf8))
        XCTAssertEqual(answer["attachments"]?.arrayValue?.map { $0["filename"] }, [.string("견적서.pdf"), .string("notes.md")])
        let saved = String(decoding: try XCTUnwrap(state.appended.last), as: UTF8.self)
        let encodedName = "=?UTF-8?B?\(Data("견적서.pdf".utf8).base64EncodedString())?="
        XCTAssertTrue(saved.contains("Content-Type: multipart/mixed; boundary="), saved)
        XCTAssertTrue(saved.contains("Content-Type: application/pdf; name=\"\(encodedName)\""), saved)
        XCTAssertTrue(saved.contains("Content-Type: text/markdown; charset=\"UTF-8\"; name=\"notes.md\""), saved)

        let appended = state.appended.count
        let refused = try XCTUnwrapAsync(await center.callConnectorTool(named: "mail_create_draft", arguments: .object([
            "account": .string("dana@example.com"), "to": .array([.string("haneul@example.com")]), "attachments": .array([.string("/etc/hosts")])
        ]), for: context))
        XCTAssertTrue(refused.isError && refused.text.contains("files come from"), refused.text)
        XCTAssertEqual(state.appended.count, appended, "A file from elsewhere saves nothing")

        let draftID = try XCTUnwrap(answer["draftId"]?.stringValue)
        XCTAssertTrue(MailDraftApproval.readsDraft(toolName: "mcp__yardlet__mail_send_draft"))
        let preview = await center.mailDraftPreview(tool: "mail_send_draft", arguments: ["account": .string("dana@example.com"), "draftId": .string(draftID)])
        let card = try XCTUnwrap(LocalConnectorApproval.request(toolName: "mcp__yardlet__mail_send_draft",
                                                            input: .object(["account": .string("dana@example.com"), "draftId": .string(draftID)]), mailDraft: preview))
        XCTAssertEqual(card.title, L10n.format("Allow Claude to send a draft from %@?", "dana@example.com"))
        XCTAssertTrue(card.detail.contains(L10n.format("To: %@", "haneul@example.com")), card.detail)
        XCTAssertTrue(card.detail.contains(L10n.format("Subject: %@", "견적")), card.detail)
        let size = ByteCountFormatter.string(fromByteCount: 2_048, countStyle: .file)
        XCTAssertTrue(card.detail.contains("• 견적서.pdf (\(size))"), card.detail)
        XCTAssertTrue(card.detail.contains("첨부 확인 부탁드립니다."), card.detail)

        center.remove(record.id)
        try await waitUntil { (try? credentials.load(record.id)) == nil }
        XCTAssertTrue(center.mailAccounts().isEmpty)
    }

    private func makeSession(_ opener: FakeMailOpener, settings: MailServerSettings = settings) -> IMAPMailSession {
        let id = UUID()
        return IMAPMailSession(id: id, address: "dana@example.com", settings: settings,
                               credentials: InMemoryConnectorCredentialStore([id: .password("correct horse")]),
                               sockets: opener, now: { Self.now })
    }
}
