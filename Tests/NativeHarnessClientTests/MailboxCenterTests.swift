import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailboxCenterTests: XCTestCase {
    func testForgetClearsOnlyTheRemovedAccount() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxRemoval")))
        let center = MailboxCenter(defaults: defaults)
        let accounts = MailFixture().transports()
        let first = accounts[0].account
        let other = accounts[1].account
        let saved = [first.id.uuidString: "1", other.id.uuidString: "2"]
        defaults.set(saved, forKey: MailboxPreference.cursorsKey)
        center.forgetAccount(first.id)
        XCTAssertEqual(defaults.dictionary(forKey: MailboxPreference.cursorsKey) as? [String: String], [other.id.uuidString: "2"])
        defaults.set(saved, forKey: MailboxPreference.cursorsKey)
        center.setEnabled(true)
        center.setAccounts(accounts.map { ($0.account, $0) })
        let window = MailWindowState()
        window.searchText = "CI"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.isEmpty == false }
        window.select(MailThreadKey(accountID: first.id, threadID: MailFixture.quoteThread), in: center)
        try await waitUntil { window.thread != nil }
        window.write(.new, account: first, center: center)
        let draft = try XCTUnwrap(window.composition)
        window.mailbox = .folder(accountID: first.id, folderID: "INBOX")
        window.toggledAccounts = [first.id, other.id]
        window.foldedLabels = window.toggledAccounts
        window.composition?.to = "reader@example.org"
        window.send(in: center)
        XCTAssertNotNil(window.sendsAt)
        center.setAccounts([(other, accounts[1])])
        window.forgetAccounts(keeping: [other.id])
        XCTAssertNil(window.sendsAt)
        XCTAssertNil(window.composition)
        XCTAssertNil(window.searchResults)
        XCTAssertNil(window.thread)
        XCTAssertNil(window.selection)
        XCTAssertTrue(window.isChanged(draft))
        XCTAssertEqual(center.writing.kept.map(\.composition.to), ["reader@example.org"], "What was written waits for the account")
        XCTAssertEqual(window.mailbox, .allInboxes)
        XCTAssertEqual(window.foldedLabels, [other.id])
        XCTAssertEqual(window.toggledAccounts, [other.id])
        XCTAssertEqual(defaults.dictionary(forKey: MailboxPreference.cursorsKey) as? [String: String], [other.id.uuidString: "2"])
    }

    func testGmailHandoffResolvesAnIMAPMessageInTheMatchingGoogleAccount() {
        let address = ["user", "gmail.com"].joined(separator: "@")
        let account = MailAccount(id: UUID(), address: address, provider: .imap, connectorSlug: "mail")
        let google = MailAccount(id: UUID(), address: address.uppercased(), provider: .gmail, connectorSlug: "gmail")
        var thread = MailFixture().single(account.id, "folder-uid", from: MailAddress(address: "sender@example.org"),
                                          date: .now, subject: "Meeting", text: "Agenda")
        thread.gmailThreadID = "b00c"
        let handoff = MailText.handoff(thread, account: account, accounts: [google, account])
        XCTAssertTrue(handoff.contains("gmail_get_thread"))
        XCTAssertTrue(handoff.contains("b00c"))
        XCTAssertFalse(handoff.contains("folder-uid"))
        XCTAssertTrue(MailText.handoff(thread, account: account, accounts: [account]).contains("mail_get_message"))
    }

    func testNewMailReadsTheInboxAgainAndIsToldOnce() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxWatch")))
        let fixture = MailFixture()
        let transport = try XCTUnwrap(fixture.transports().first)
        let center = MailboxCenter(defaults: defaults)
        center.watchInterval = .milliseconds(20)
        var told: [[MailThreadSummary]] = []
        center.announce = { told.append($0) }
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        await center.refresh()
        center.startWatching()
        try await waitUntil { defaults.dictionary(forKey: MailboxPreference.cursorsKey)?.isEmpty == false }
        let unread = center.unreadInInboxes

        let arrived = fixture.single(MailFixture.work.id, "thread-new", from: MailAddress(name: "Mina", address: "mina@acme.example"),
                                     date: .now.addingTimeInterval(2 * 86_400), subject: "Lunch on Friday?",
                                     text: "Are you free on Friday?", isUnread: true)
        await transport.deliver(arrived)
        try await waitUntil { !told.isEmpty }
        XCTAssertEqual(told.map { $0.map(\.id.threadID) }, [["thread-new"]], "Only the thread mail arrived in is told")
        XCTAssertEqual(center.threads.first?.id.threadID, "thread-new", "The inbox was read again")
        XCTAssertTrue(center.hasUnseenMail, "No window shows the mailbox, so the Mail word is marked")
        try await waitUntil { center.unreadInInboxes == unread + 1 }
        try await center.apply(.read(true), to: arrived.summary.id)
        XCTAssertEqual(center.unreadInInboxes, unread, "Reading mail takes it off the number")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(told.count, 1, "Nothing more arrived, so nothing more is told")

        center.setVisible(true, window: UUID())
        XCTAssertFalse(center.hasUnseenMail)
        center.setEnabled(false)
        XCTAssertNil(defaults.object(forKey: MailboxPreference.cursorsKey), "Turning the mailbox off forgets the cursors")
        XCTAssertTrue(center.threads.isEmpty)
    }

    func testTheInboxGoesOnPageByPage() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxPages")))
        let transport = try XCTUnwrap(MailFixture().transports().first)
        await transport.setPageSize(3)
        let center = MailboxCenter(defaults: defaults)
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        await center.refresh()
        XCTAssertEqual(center.threads.count, 3)
        XCTAssertTrue(center.hasMore(.allInboxes))
        await center.loadMore(.allInboxes)
        XCTAssertEqual(center.threads.count, 4)
        XCTAssertEqual(Set(center.threads.map(\.id)).count, 4)
        XCTAssertFalse(center.hasMore(.allInboxes))

        var told: [[MailThreadSummary]] = []
        center.announce = { told.append($0) }
        center.watchInterval = .milliseconds(20)
        center.startWatching()
        try await waitUntil { defaults.dictionary(forKey: MailboxPreference.cursorsKey)?.isEmpty == false }
        await transport.failNextInboxRead()
        await transport.deliver(MailFixture().single(MailFixture.work.id, "thread-late", from: MailAddress(address: "mina@acme.example"),
                                                     date: .now.addingTimeInterval(2 * 86_400), subject: "One more thing",
                                                     text: "Before Friday.", isUnread: true))
        try await waitUntil { !told.isEmpty }
        XCTAssertEqual(told.first?.map(\.id.threadID), ["thread-late"])
        XCTAssertEqual(center.threads.count, 5, "The thread read on the second page stays")
        center.stopWatching()
    }

    func testAnAccountUnreadAtStartIsReadOnceItAnswers() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxRecover")))
        let transport = try XCTUnwrap(MailFixture().transports().first)
        let id = transport.account.id
        await transport.failNextFoldersRead()
        await transport.failNextInboxRead()
        let center = MailboxCenter(defaults: defaults)
        center.watchInterval = .milliseconds(20)
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        await center.refresh()
        XCTAssertNotNil(center.failures[id])
        XCTAssertNil(center.folders[id])

        center.startWatching()
        try await waitUntil { center.failures[id] == nil && center.folders[id] != nil }
        XCTAssertFalse(center.threads.isEmpty, "The inbox was read")
        center.stopWatching()
    }

    func testAReplyIsSentAfterTheUndoTimeAndUndoKeepsItBack() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailboxWrite")))
        let transport = try XCTUnwrap(MailFixture().transports().first)
        let center = MailboxCenter(defaults: defaults)
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        let thread = try await transport.thread(MailFixture.quoteThread)
        let message = try XCTUnwrap(thread.messages.last { !$0.isDraft })
        let window = MailWindowState()
        window.undoWindow = .milliseconds(50)

        window.write(.reply, account: MailFixture.work, message: message, in: thread, center: center)
        XCTAssertEqual(window.composition?.to, "김하늘 <haneul@vendor.example>")
        let quoted = window.composition?.body ?? ""
        window.composition?.body = "목요일까지 회신드리겠습니다." + quoted
        window.send(in: center)
        window.undoSend()
        try await Task.sleep(for: .milliseconds(150))
        let keptBack = await transport.sent
        XCTAssertTrue(keptBack.isEmpty, "Undo keeps the message from leaving")
        XCTAssertNotNil(window.composition)

        window.send(in: center)
        try await waitUntil { await !transport.sent.isEmpty }
        try await waitUntil { window.composition == nil }
        let drafts = await transport.drafts
        XCTAssertTrue(drafts.isEmpty, "The draft it went through left with it")

        window.write(.new, account: MailFixture.work, center: center)
        window.composition?.to = "jordan@acme.example"
        window.close(in: center)
        try await waitUntil { await transport.drafts.count == 1 }
        XCTAssertNil(window.composition)

        let agentDraft = try XCTUnwrap(thread.messages.first { $0.isDraft })
        window.sendDraft(agentDraft, in: thread, center: center)
        try await waitUntil { await transport.sent.contains("draft-of-\(agentDraft.id)") }
        let afterAgentDraft = await transport.drafts
        XCTAssertEqual(afterAgentDraft.count, 1, "Nothing was saved for the agent's draft")
    }

    func testWritingIsKeptByNewMessageAndByQuitting() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = try XCTUnwrap(MailFixture().transports().first)
        let center = MailboxCenter(defaults: nil)
        center.writing.restore(from: folder)
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        let window = MailWindowState()
        window.undoWindow = .seconds(60)
        window.write(.new, account: MailFixture.work, center: center)
        window.composition?.subject = "First"
        window.write(.new, account: MailFixture.work, center: center)
        XCTAssertEqual(window.composition?.subject, "")
        try await waitUntil { await transport.drafts.values.map(\.subject) == ["First"] }
        try await waitUntil { center.writing.kept.isEmpty }

        window.composition?.to = "jordan@acme.example"
        window.composition?.subject = "Second"
        window.send(in: center)
        XCTAssertNotNil(window.sendsAt)
        center.putWritingAside()
        XCTAssertNil(window.sendsAt)

        let next = MailboxCenter(defaults: nil)
        next.writing.restore(from: folder)
        next.setEnabled(true)
        next.setAccounts([(transport.account, transport)])
        XCTAssertTrue(next.hasUnseenMail, "Something waits in the mailbox")
        let reopened = MailWindowState()
        reopened.resume(in: next)
        XCTAssertEqual(reopened.composition?.subject, "Second")
        let note = try XCTUnwrap(reopened.writingFailure)
        reopened.leave(next)
        XCTAssertNil(reopened.composition)
        reopened.resume(in: next)
        XCTAssertEqual(reopened.composition?.subject, "Second")
        XCTAssertEqual(reopened.writingFailure, note, "The note stays until the message is sent")
        let sent = await transport.sent
        XCTAssertTrue(sent.isEmpty, "Nothing left on its own")
    }
}
