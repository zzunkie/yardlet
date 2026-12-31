import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

private struct StillMailbox: MailAccountTransport {
    var listed: [MailFolder] = []
    var threads: [MailThreadSummary] = []
    var junk: [MailThreadSummary] = []
    var refusesChanges = false
    var failure: MailFailure?

    func folders() async throws -> [MailFolder] { listed }
    func inbox(pageToken: String?) async throws -> MailPage {
        if let failure { throw failure }
        return MailPage(threads: threads, nextPageToken: nil)
    }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        MailPage(threads: folder.role == .spam ? junk : [], nextPageToken: nil)
    }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        if refusesChanges { throw MailFailure(kind: .unavailable, message: "The server did not answer.") }
    }
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw MailFailure(kind: .unavailable, message: draftID) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

private actor ShakyMailbox: MailAccountTransport {
    private let known: [MailFolder]
    private var threads: [MailThreadSummary]
    private var isOffline = false
    private(set) var asked = 0
    private(set) var listed = 0

    init(listed: [MailFolder], threads: [MailThreadSummary]) {
        known = listed
        self.threads = threads
    }

    func goOffline(_ offline: Bool) { isOffline = offline }
    func take(_ thread: MailThreadSummary) { threads.insert(thread, at: 0) }

    private func page(_ token: String?) throws -> MailPage {
        if isOffline { throw MailFailure(kind: .unavailable, message: "No connection.") }
        return MailPage(threads: token == nil ? Array(threads.prefix(1)) : Array(threads.dropFirst()),
                        nextPageToken: token == nil ? "2" : nil)
    }

    func folders() async throws -> [MailFolder] { known }
    func inbox(pageToken: String?) async throws -> MailPage { try page(pageToken) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        listed += 1
        return try page(pageToken)
    }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { try page(pageToken) }
    func thread(_ threadID: String) async throws -> MailThread {
        if isOffline { throw MailFailure(kind: .unavailable, message: "No connection.") }
        throw OAuthAPISession.Failure.signInRequired
    }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { MailSentDraft(draftKept: false) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String {
        asked += 1
        if isOffline { throw MailFailure(kind: .unavailable, message: "No connection.") }
        return "1"
    }
    func changes(since cursor: String) async throws -> MailChanges {
        asked += 1
        if isOffline { throw MailFailure(kind: .unavailable, message: "No connection.") }
        return MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

private actor WritingMailbox: MailAccountTransport {
    private(set) var drafts: [String: MailComposition] = [:]
    private(set) var sent: [String] = []
    private(set) var draftReads = 0
    private var refusesDrafts = false
    private var isHeld = false

    func refuseDrafts(_ refuses: Bool) { refusesDrafts = refuses }
    func hold(_ holds: Bool) { isHeld = holds }

    func folders() async throws -> [MailFolder] { [] }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}

    func saveDraft(_ composition: MailComposition) async throws -> String {
        while isHeld { try await Task.sleep(for: .milliseconds(5)) }
        if refusesDrafts { throw MailFailure(kind: .unavailable, message: "The server did not answer.") }
        let id = composition.draftID ?? "draft-\(drafts.count + 1)"
        drafts[id] = composition
        return id
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        sent.append(drafts.removeValue(forKey: draftID)?.subject ?? draftID)
        return MailSentDraft(draftKept: false)
    }

    func discardDraft(_ draftID: String) async throws {
        if refusesDrafts { throw MailFailure(kind: .unavailable, message: "The server did not answer.") }
        drafts[draftID] = nil
    }

    func draftID(forMessage messageID: String) async throws -> String {
        draftReads += 1
        while isHeld { try await Task.sleep(for: .milliseconds(5)) }
        return "server-\(messageID)"
    }

    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

private actor DraftsFolder: MailAccountTransport {
    let account: UUID
    private(set) var drafts: [MailComposition] = []
    private(set) var sent: [String] = []
    private var last = 0
    private var isHeld = false
    private var holdsThreads = false
    private var holdsSaves = false
    private var failsSaves = false
    private let keepsThread: Bool
    private let keepsID: Bool
    private let keepsDiscarded: Bool
    private let unread: String?

    init(account: UUID, subjects: [String], unread: String? = nil, keepsThread: Bool = false, keepsID: Bool = false,
         keepsDiscarded: Bool = false) {
        self.account = account
        self.keepsThread = keepsThread
        self.keepsID = keepsID
        self.unread = unread
        self.keepsDiscarded = keepsDiscarded
        for subject in subjects {
            last += 1
            drafts.append(MailComposition(accountID: account, threadID: "thread-\(last)", draftID: "uid-\(last)",
                                          to: "jun@example.org", subject: subject, body: "Hello"))
        }
    }

    private func place(_ draft: MailComposition) -> String { (keepsThread ? draft.threadID : draft.draftID) ?? "" }

    private func summary(_ draft: MailComposition) -> MailThreadSummary {
        MailThreadSummary(id: MailThreadKey(accountID: account, threadID: place(draft)), subject: draft.subject, senders: [],
                          snippet: "", date: Date(timeIntervalSince1970: 1_790_000_000), messageCount: 1,
                          isUnread: draft.subject == unread, isStarred: false, hasAttachments: false, hasDraft: true)
    }

    func holdLists(_ holds: Bool) { isHeld = holds }
    func holdThreads(_ holds: Bool) { holdsThreads = holds }
    func holdSaves(_ holds: Bool, thenFail fails: Bool = false) { (holdsSaves, failsSaves) = (holds, fails) }

    private func index(_ id: String) throws -> Int {
        guard let index = drafts.firstIndex(where: { $0.draftID == id }) else { throw MailFailure.gone }
        return index
    }

    func folders() async throws -> [MailFolder] {
        [MailFolder(id: "Drafts", name: "Drafts", role: .drafts, unreadCount: drafts.count)]
    }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        while isHeld { try await Task.sleep(for: .milliseconds(5)) }
        return MailPage(threads: drafts.map(summary), nextPageToken: nil)
    }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread {
        while holdsThreads { try await Task.sleep(for: .milliseconds(5)) }
        guard let draft = drafts.first(where: { place($0) == threadID }) else {
            throw MailFailure(kind: .unavailable, message: "This message is gone.")
        }
        let summary = summary(draft)
        let me = MailAddress(address: "dana@example.com")
        return MailThread(summary: summary, messages: [
            MailMessage(id: draft.draftID ?? "", from: me, to: [MailAddress(address: "jun@example.org")], cc: [],
                        date: summary.date, subject: draft.subject, snippet: "", text: draft.body, html: nil, attachments: [],
                        isDraft: true, isUnread: false)
        ], webURL: nil)
    }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String {
        while holdsSaves { try await Task.sleep(for: .milliseconds(5)) }
        if failsSaves { throw MailFailure(kind: .unavailable, message: "The line is gone.") }
        if keepsID, let id = composition.draftID, let index = try? index(id) {
            drafts[index] = composition
            return id
        }
        var written = composition
        last += 1
        written.draftID = "uid-\(last)"
        if let earlier = composition.draftID, let index = try? index(earlier) { drafts.remove(at: index) }
        drafts.append(written)
        return "uid-\(last)"
    }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        sent.append(drafts.remove(at: try index(draftID)).body)
        return MailSentDraft(draftKept: false)
    }
    func discardDraft(_ draftID: String) async throws {
        if !keepsDiscarded { drafts.removeAll { $0.draftID == draftID } }
    }
    func draftID(forMessage messageID: String) async throws -> String {
        if keepsThread { _ = try index(messageID) }
        return messageID
    }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

private actor BusyMailbox: MailAccountTransport {
    private var threads: [MailThreadSummary] = []
    private var arrived: [String] = []
    private var step = 1

    func take(_ threads: [MailThreadSummary], arrived: [String] = []) {
        self.threads = threads
        self.arrived = arrived
        step += 1
    }

    func folders() async throws -> [MailFolder] { [] }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: threads, nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { MailSentDraft(draftKept: false) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { String(step) }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: String(step), changed: cursor != String(step), arrivedThreadIDs: arrived)
    }
}

@MainActor
final class WindowsMailboxTests: XCTestCase {
    private let first = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
    private let second = MailAccount(id: UUID(), address: "work@example.org", provider: .gmail)
    private let folders = [
        MailFolder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 2),
        MailFolder(id: "Junk", name: "Junk", role: .spam, unreadCount: nil),
        MailFolder(id: "Projects", name: "Projects", role: .label, unreadCount: nil),
        MailFolder(id: "Projects/Shop", name: "Shop", role: .label, unreadCount: nil, depth: 1),
    ]

    private func thread(_ id: String, senders: [MailAddress] = [], minutesAgo: Double = 1, of account: MailAccount? = nil) -> MailThreadSummary {
        MailThreadSummary(id: MailThreadKey(accountID: (account ?? first).id, threadID: id), subject: id, senders: senders, snippet: "",
                          date: Date(timeIntervalSince1970: 1_790_000_000 - minutesAgo * 60), messageCount: 1, isUnread: true,
                          isStarred: false, hasAttachments: false, hasDraft: false)
    }

    private func center(_ entries: [(MailAccount, any MailAccountTransport)]) async -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts(entries)
        await center.refresh()
        return center
    }

    func testTheMarkBesideMailGoesWhenTheNewMailIsReadElsewhere() async throws {
        let transport = BusyMailbox(), old = thread("old", minutesAgo: 90)
        await transport.take([old])
        let center = await center([(first, transport)])
        center.watchInterval = .milliseconds(10)
        center.startWatching()
        defer { center.stopWatching() }
        func settle(_ marked: Bool) async throws {
            for _ in 0..<500 where center.hasUnseenMail != marked { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(center.hasUnseenMail, marked)
        }
        try await Task.sleep(for: .milliseconds(100))
        await transport.take([thread("new"), old], arrived: ["new"])
        try await settle(true)
        await transport.take([old])
        try await settle(false)
        await transport.take([thread("next"), old], arrived: ["next"])
        try await settle(true)
        center.setAccounts([])
        XCTAssertFalse(center.hasUnseenMail)
    }

    func testOneAccountShowsItsFoldersAndSeveralStartFolded() async {
        let one = await center([(first, StillMailbox(listed: folders))])
        let window = MailWindowState()
        XCTAssertEqual(MailFolderLine.lines(in: one, window: window), [
            .account(first, folded: false), .folder(folders[0], first, depth: 1), .folder(folders[1], first, depth: 1),
            .labels(first, folded: false), .folder(folders[2], first, depth: 2), .folder(folders[3], first, depth: 3), .gap(first),
        ])
        window.foldedLabels = [first.id]
        XCTAssertEqual(MailFolderLine.lines(in: one, window: window).count, 5)

        let two = await center([(first, StillMailbox(listed: folders)), (second, StillMailbox())])
        let other = MailWindowState()
        XCTAssertEqual(MailFolderLine.lines(in: two, window: other), [
            .account(first, folded: true), .gap(first), .account(second, folded: true), .gap(second),
        ])
        other.toggledAccounts = [first.id]
        XCTAssertEqual(MailFolderLine.lines(in: two, window: other).first, .account(first, folded: false))
    }

    func testReadingAndArchivingChangeTheUnreadNumbers() async throws {
        let listed = [MailFolder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 2),
                      MailFolder(id: "Drafts", name: "Drafts", role: .drafts, unreadCount: 1),
                      MailFolder(id: "Junk", name: "Junk", role: .spam, unreadCount: 1)]
        let mail = [thread("one"), thread("two")], junk = [thread("offer")]
        func numbers(_ center: MailboxCenter) -> [Int?] { center.folders[first.id]?.map(\.unreadCount) ?? [] }
        let center = await center([(first, StillMailbox(listed: listed, threads: mail, junk: junk))])
        XCTAssertEqual(center.unreadInInboxes, 2)
        try await center.apply(.read(true), to: mail[0].id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        try await center.apply(.read(true), to: mail[0].id)
        XCTAssertEqual(center.unreadInInboxes, 1, "Mail that was read already doesn't count twice")
        try await center.apply(.starred(true), to: mail[1].id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        try await center.apply(.archived, to: mail[1].id)
        XCTAssertEqual(numbers(center), [0, 1, 1])
        try await center.apply(.read(false), to: mail[0].id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        await center.load(.folder(accountID: first.id, folderID: "Junk"))
        try await center.apply(.read(true), to: junk[0].id)
        XCTAssertEqual(numbers(center), [1, 1, 0])

        let refusing = await self.center([(first, StillMailbox(listed: listed, threads: mail, junk: junk, refusesChanges: true))])
        for change in [MailThreadChange.read(true), .archived] {
            do {
                try await refusing.apply(change, to: mail[0].id)
                XCTFail("The change was refused")
            } catch {}
            XCTAssertEqual(numbers(refusing), [2, 1, 1])
        }
    }

    func testTheNumberOfDraftsIsNotCalledUnread() {
        XCTAssertEqual(MailText.count(3, in: .drafts), L10n.format("%lld drafts", 3))
        XCTAssertEqual(MailText.count(3, in: .inbox), L10n.format("%lld unread", 3))
        XCTAssertEqual(MailText.count(3, in: nil), L10n.format("%lld unread", 3))
        XCTAssertNil(MailText.count(0, in: .drafts))
    }

    func testADraftThatAnswersNothingIsANewMessage() async throws {
        let center = await center([(first, WritingMailbox())])
        var thread = draftThread()
        let alone = try await center.composition(editing: thread.messages[0], in: thread)
        XCTAssertEqual(alone.kind, .new)
        XCTAssertEqual(alone.draftID, "server-d1")
        var answering = thread.messages[0]
        answering.references = "<first@example.org>"
        let reply = try await center.composition(editing: answering, in: thread)
        XCTAssertEqual(reply.kind, .reply)
        thread.messages.insert(MailMessage(id: "m1", from: MailAddress(address: "jun@example.org"), to: [], cc: [],
                                           date: Date(timeIntervalSince1970: 1_780_000_000), subject: "Offer", snippet: "",
                                           text: "", html: nil, attachments: [], isDraft: false, isUnread: false), at: 0)
        let answer = try await center.composition(editing: thread.messages[1], in: thread)
        XCTAssertEqual(answer.kind, .reply)
    }

    func testAnAccountThatCannotBeReadSaysWhy() async {
        let failure = MailFailure(kind: .unavailable, message: "The server did not answer.")
        let center = await center([(first, StillMailbox(failure: failure))])
        XCTAssertTrue(MailFolderLine.lines(in: center, window: MailWindowState())
            .contains(.failure(first, "The server did not answer.")))
    }

    func testAFolderThatCannotBeReadSaysWhyUntilItCan() async {
        let mailbox = ShakyMailbox(listed: folders, threads: [thread("one"), thread("two", minutesAgo: 2)])
        let center = await center([(first, mailbox)])
        let window = MailWindowState(), junk = MailboxSelection.folder(accountID: first.id, folderID: "Junk")
        window.mailbox = junk
        await mailbox.goOffline(true)
        await center.load(junk)
        XCTAssertEqual(MailListText.failure(in: center, window: window), "No connection.")
        XCTAssertNil(MailListText.empty(in: center, window: window))
        await mailbox.goOffline(false)
        await center.load(junk)
        XCTAssertNil(MailListText.failure(in: center, window: window))
        for selection in [junk, .allInboxes] {
            window.mailbox = selection
            await mailbox.goOffline(true)
            await center.loadMore(selection)
            XCTAssertEqual(MailListText.ending(in: center, window: window), "No connection.")
            XCTAssertFalse(center.hasMore(selection))
            await mailbox.goOffline(false)
            await center.load(selection)
            XCTAssertTrue(center.hasMore(selection))
            await center.loadMore(selection)
            XCTAssertNil(MailListText.ending(in: center, window: window))
            XCTAssertEqual(center.threads(for: selection).map(\.subject), ["one", "two"])
        }
    }

    func testOneAccountThatFailsDoesNotStopTheOthersOlderMail() async {
        let away = ShakyMailbox(listed: folders, threads: [thread("one"), thread("lost", minutesAgo: 2)])
        let answering = ShakyMailbox(listed: folders, threads: [thread("three", minutesAgo: 3, of: second),
                                                                thread("four", minutesAgo: 4, of: second)])
        let center = await center([(first, away), (second, answering)]), window = MailWindowState()
        await away.goOffline(true)
        await answering.goOffline(true)
        await center.loadMore(.allInboxes)
        XCTAssertFalse(center.hasMore(.allInboxes))
        XCTAssertEqual(MailListText.ending(in: center, window: window), "No connection.")
        await answering.goOffline(false)
        await center.load(.folder(accountID: second.id, folderID: "INBOX"))
        XCTAssertTrue(center.hasMore(.allInboxes))
        await center.loadMore(.allInboxes)
        XCTAssertEqual(center.threads.map(\.subject), ["one", "three", "four"])
        XCTAssertEqual(MailListText.ending(in: center, window: window), "\(first.shortName): No connection.")
        XCTAssertFalse(center.hasMore(.allInboxes))
        await away.goOffline(false)
        await center.load(.allInboxes)
        await center.loadMore(.allInboxes)
        XCTAssertNil(MailListText.ending(in: center, window: window))
        XCTAssertEqual(center.threads.map(\.subject), ["one", "lost", "three", "four"])
    }

    func testMailCatchesUpOnceTheLineIsBack() async throws {
        let mailbox = ShakyMailbox(listed: folders, threads: [thread("one"), thread("two", minutesAgo: 2)])
        let center = await center([(first, mailbox)]), window = MailWindowState()
        let junk = MailboxSelection.folder(accountID: first.id, folderID: "Junk")
        let projects = MailboxSelection.folder(accountID: first.id, folderID: "Projects")
        window.mailbox = junk
        await center.load(junk)
        await center.loadMore(junk)
        XCTAssertEqual(center.threads(for: junk).map(\.subject), ["one", "two"])
        center.watchInterval = .seconds(60)
        await mailbox.goOffline(true)
        center.startWatching()
        defer { center.stopWatching() }
        try await settle { await mailbox.asked > 0 }
        await center.load(projects)
        await center.load(junk)
        await center.refresh()
        await center.loadMore(.allInboxes)
        window.select(thread("one").id, in: center)
        try await settle { window.failure?.kind == .unavailable }
        XCTAssertNotNil(center.listFailures[junk])
        XCTAssertNotNil(center.failures[first.id])
        XCTAssertFalse(center.hasMore(.allInboxes))

        await mailbox.goOffline(false)
        await mailbox.take(thread("new", minutesAgo: 0))
        let asked = await mailbox.asked, listed = await mailbox.listed
        await center.catchUp()
        try await settle { center.failures.isEmpty && window.failure?.kind == .signInRequired }
        XCTAssertTrue(center.listFailures.isEmpty)
        XCTAssertTrue(center.hasMore(.allInboxes))
        XCTAssertEqual(center.threads(for: junk).map(\.subject), ["new", "one", "two"], "The pages read before stay")
        let askedAfter = await mailbox.asked, listedAfter = await mailbox.listed
        XCTAssertLessThanOrEqual(askedAfter - asked, 1)
        XCTAssertEqual(listedAfter - listed, 2, "The folder shown and the other one that failed, each once")
    }

    func testMailLooksAtOnceWhenTheNetworkReturnsAndOnlyIfALookFailed() async throws {
        let mailbox = ShakyMailbox(listed: folders, threads: [thread("one")])
        let center = await center([(first, mailbox)])
        center.watchInterval = .seconds(60)
        await mailbox.goOffline(true)
        center.startWatching()
        defer { center.stopWatching() }
        try await settle { await mailbox.asked > 0 }
        await center.refresh()
        XCTAssertNotNil(center.failures[first.id])
        await mailbox.goOffline(false)
        await mailbox.take(thread("new", minutesAgo: 0))
        await center.networkReturned()
        try await settle { center.failures.isEmpty && center.threads.first?.subject == "new" }

        let asked = await mailbox.asked, listed = await mailbox.listed
        await center.networkReturned()
        let askedAfter = await mailbox.asked, listedAfter = await mailbox.listed
        XCTAssertEqual(askedAfter, asked)
        XCTAssertEqual(listedAfter, listed)
    }

    func testAReadLostWithTheLineIsRemembered() async {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        XCTAssertFalse(model.missedMail)
        XCTAssertFalse(model.missedCalendar)
        _ = try? await model.mailCall("inbox", nil)
        XCTAssertTrue(model.missedMail)
        XCTAssertFalse(model.missedCalendar)
        _ = try? await model.calendarCall("calendars", nil)
        XCTAssertTrue(model.missedCalendar)
    }

    func testASearchThatFailsNamesTheAccountAndKeepsWhatWasFound() async throws {
        let mailbox = ShakyMailbox(listed: folders, threads: [thread("one")])
        let center = await center([(first, StillMailbox(listed: folders)), (second, mailbox)])
        await mailbox.goOffline(true)
        let window = MailWindowState()
        window.searchText = "one"
        window.runSearch(in: center)
        for _ in 0..<200 where window.isSearching { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(MailListText.failure(in: center, window: window), "\(second.shortName): No connection.")
        window.clearSearch()
        XCTAssertNil(MailListText.failure(in: center, window: window))
    }

    func testAnAccountThatWantsASignInSaysSo() {
        let failure = MailboxCenter.failure(OAuthAPISession.Failure.signInRequired)
        XCTAssertEqual(failure.kind, .signInRequired)
        XCTAssertEqual(failure.message, L10n.string("Sign in to this account again in Settings › Connectors."))
    }

    func testTheListSaysWhatItHolds() async {
        let empty = await center([(first, StillMailbox(listed: folders))])
        let window = MailWindowState()
        XCTAssertEqual(MailListText.title(in: empty, window: window), L10n.string("All inboxes"))
        XCTAssertEqual(MailListText.empty(in: empty, window: window), L10n.string("No mail in the inbox"))
        window.mailbox = .folder(accountID: first.id, folderID: "Junk")
        XCTAssertEqual(MailListText.title(in: empty, window: window), "Junk")
        XCTAssertEqual(MailListText.empty(in: empty, window: window), L10n.string("No mail here"))
        window.searchText = "shop"
        XCTAssertEqual(MailListText.empty(in: empty, window: window), L10n.string("No messages found"))
        XCTAssertNil(MailListText.empty(in: MailboxCenter(defaults: nil), window: MailWindowState()))
        XCTAssertEqual(MailListText.labels(of: .gmail), L10n.string("Labels"))
        XCTAssertEqual(MailListText.labels(of: .imap), L10n.string("Folders"))
    }

    func testAMessagePageLoadsNothingFromTheWebUntilAsked() {
        let html = #"<link rel="preconnect" href="https://example.org"><img src="https://example.org/a.png">"#
        XCTAssertTrue(MailHTMLDocument.hasRemoteContent(html))
        XCTAssertTrue(MailHTMLDocument.hasRemoteContent(#"<div style="background:url('http://example.org/b.png')">"#))
        XCTAssertFalse(MailHTMLDocument.hasRemoteContent(#"<img src="cid:logo"><a href="https://example.org">Open</a>"#))
        let held = MailHTMLDocument.page(html, allowsRemoteContent: false)
        XCTAssertFalse(held.contains("<link"))
        XCTAssertTrue(held.contains(MailHTMLDocument.policy(allowsRemoteContent: false)))
        for allowed in [false, true] {
            let policy = MailHTMLDocument.policy(allowsRemoteContent: allowed)
            XCTAssertTrue(policy.hasPrefix("default-src 'none'"))
            XCTAssertFalse(policy.contains("script-src"))
            XCTAssertEqual(policy.contains("img-src *"), allowed)
        }
        XCTAssertTrue(MailHTMLDocument.page(text: "a < b & c").contains("a &lt; b &amp; c"))
    }

    func testAHostilePageCannotReachTheWebOnItsOwn() {
        let hostile = [
            #"<link rel="nofollow preconnect" href="https://example.org">"#,
            #"<link rel="&#112;reconnect" href="https://example.org">"#,
            #"<link title=">" rel=preconnect href="https://example.org">"#,
            #"<LINK/rel=dns-prefetch href="//example.org">"#,
            "<link\nrel=preconnect href=https://example.org>",
            "<link\u{C}rel=preconnect href=https://example.org>",
            #"<li<link>nk rel=preconnect href="https://example.org">"#,
            #"<base href="https://example.org/"><a href="offer">Open</a>"#,
            #"<META http-equiv=refresh content="0;url=https://example.org">"#,
            #"<iframe srcdoc="&lt;link rel=preconnect href=https://example.org&gt;"></iframe>"#,
        ]
        for html in hostile {
            for allowed in [false, true] {
                let page = MailHTMLDocument.page(html, allowsRemoteContent: allowed)
                let body = page.components(separatedBy: "<body>").dropFirst().joined()
                let refused = "<(base|meta|iframe" + (allowed ? "" : "|link") + ")[\\s/>]"
                XCTAssertFalse(body.isEmpty)
                XCTAssertNil(body.range(of: refused, options: [.regularExpression, .caseInsensitive]), html)
            }
        }
        let styled = #"<link rel="stylesheet" href="https://example.org/a.css">"#
        XCTAssertTrue(MailHTMLDocument.page(styled, allowsRemoteContent: true).contains(styled))
        XCTAssertTrue(MailHTMLDocument.page("<p>a < b</p><header>c</header>", allowsRemoteContent: false)
            .contains("<p>a < b</p><header>c</header>"))
    }

    private func settle(line: UInt = #line, _ isDone: () async -> Bool) async throws {
        for _ in 0..<3_000 {
            if await isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached in time", line: line)
    }

    private func draftThread() -> MailThread {
        let me = MailAddress(address: first.address)
        let draft = MailMessage(id: "d1", from: me, to: [MailAddress(address: "jun@example.org")], cc: [],
                                date: Date(timeIntervalSince1970: 1_790_000_000), subject: "Draft", snippet: "", text: "Hello",
                                html: nil, attachments: [], isDraft: true, isUnread: false)
        return MailThread(summary: thread("t1", senders: [me]), messages: [draft], webURL: nil)
    }

    func testLeavingMailWritesTheMessageToDiskWithoutAskingTheServer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-mail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = WritingMailbox()
        let center = await center([(first, transport)])
        center.writing.restore(from: folder)
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.rest(in: center)
        XCTAssertTrue(center.writing.kept.isEmpty)
        window.composition?.subject = "Offer"
        window.rest(in: center)
        XCTAssertEqual(window.composition?.subject, "Offer")
        StateFileWriter.shared.flush()
        let next = MailWritingStore()
        next.restore(from: folder)
        XCTAssertEqual(next.kept.map(\.composition.subject), ["Offer"])
        let drafts = await transport.drafts
        XCTAssertTrue(drafts.isEmpty)
        let other = MailWindowState()
        other.resume(in: center)
        XCTAssertNil(other.composition)

        window.resume(in: center)
        XCTAssertTrue(window.losesByDiscarding)
        await window.save(in: center)
        XCTAssertTrue(center.writing.kept.isEmpty)
        window.composition?.subject = "Better offer"
        window.rest(in: center)
        window.composition?.subject = "Offer"
        window.rest(in: center)
        XCTAssertTrue(center.writing.kept.isEmpty)
    }

    func testANewMessageKeepsTheOneBeingWritten() async throws {
        let transport = WritingMailbox()
        let center = await center([(first, transport)])
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        window.write(.new, account: first, center: center)
        XCTAssertEqual(window.composition?.subject, "")
        try await settle { await transport.drafts.values.map(\.subject) == ["Offer"] && center.writing.kept.isEmpty }
        XCTAssertEqual(window.composition?.subject, "")
    }

    func testAMessageThatCannotBeKeptComesBackWithTheReason() async throws {
        let transport = WritingMailbox()
        await transport.refuseDrafts(true)
        let center = await center([(first, transport)])
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        window.close(in: center)
        XCTAssertNil(window.composition)
        try await settle { window.composition?.subject == "Offer" }
        XCTAssertEqual(window.writingFailure, "The server did not answer.")
        await transport.refuseDrafts(false)
        window.close(in: center)
        try await settle { await transport.drafts.count == 1 && center.writing.kept.isEmpty }
        XCTAssertNil(window.composition)
    }

    func testADraftThatCouldNotBeDiscardedIsTold() async throws {
        let transport = WritingMailbox()
        let center = await center([(first, transport)])
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        await window.save(in: center)
        let saved = await transport.drafts.count
        XCTAssertEqual(saved, 1)
        await transport.refuseDrafts(true)
        window.discard(in: center)
        XCTAssertNil(window.composition)
        try await settle { window.composition != nil }
        XCTAssertEqual(window.composition?.subject, "Offer")
        XCTAssertEqual(window.writingFailure, L10n.format("The draft could not be discarded: %@", "The server did not answer."))

        await transport.refuseDrafts(false)
        window.discard(in: center)
        XCTAssertNil(window.composition)
        for _ in 0..<500 {
            guard await transport.drafts.isEmpty == false else { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let left = await transport.drafts.count
        XCTAssertEqual(left, 0)
    }

    func testAMessageOnItsWayIsNeitherReplacedNorThrownAway() async throws {
        let transport = WritingMailbox()
        let center = await center([(first, transport)])
        let window = MailWindowState()
        window.undoWindow = .seconds(60)
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Lunch"
        window.send(in: center)
        XCTAssertFalse(window.isLeaving)
        XCTAssertEqual(window.writingFailure, L10n.string("Add at least one recipient."))

        window.composition?.to = "jun@example.org"
        window.send(in: center)
        XCTAssertTrue(window.isLeaving)
        XCTAssertNil(window.writingFailure)
        let leaving = try XCTUnwrap(window.composition)
        window.write(.new, account: first, center: center)
        window.close(in: center)
        window.discard(in: center)
        XCTAssertEqual(window.composition, leaving)
        XCTAssertTrue(window.isLeaving)

        window.undoSend()
        XCTAssertFalse(window.isLeaving)
        XCTAssertEqual(window.composition, leaving)
        window.discard(in: center)
        XCTAssertNil(window.composition)
        let sent = await transport.sent
        XCTAssertEqual(sent, [])
    }

    func testQuittingHoldsBackAMessageInItsUndoTime() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = WritingMailbox()
        let center = await center([(first, transport)])
        center.writing.restore(from: folder)
        let window = MailWindowState()
        window.undoWindow = .seconds(60)
        window.write(.new, account: first, center: center)
        window.composition?.to = "jun@example.org"
        window.composition?.subject = "Offer"
        window.send(in: center)
        XCTAssertNotNil(window.sendsAt)
        center.putWritingAside()
        XCTAssertNil(window.sendsAt)

        let next = MailboxCenter(defaults: nil)
        next.writing.restore(from: folder)
        next.setEnabled(true)
        next.setAccounts([(second, StillMailbox())])
        XCTAssertFalse(next.hasUnseenMail)
        next.setAccounts([(first, transport)])
        XCTAssertTrue(next.hasUnseenMail)
        let reopened = MailWindowState()
        reopened.resume(in: next)
        XCTAssertEqual(reopened.composition?.subject, "Offer")
        XCTAssertEqual(reopened.writingFailure, L10n.string("This message has not been sent yet. Check it and send it again."))
        reopened.leave(next)
        XCTAssertNil(reopened.composition)
        reopened.resume(in: next)
        XCTAssertEqual(reopened.composition?.subject, "Offer")
        XCTAssertEqual(reopened.writingFailure, L10n.string("This message has not been sent yet. Check it and send it again."))
        let early = await transport.sent
        XCTAssertTrue(early.isEmpty)
        reopened.undoWindow = .zero
        reopened.send(in: next)
        try await settle { await transport.sent == ["Offer"] && next.writing.kept.isEmpty }
        StateFileWriter.shared.flush()
        let file = folder.appending(path: MailWritingStore.fileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    func testAMessageThatWasNotSentIsKeptWithItsReasonWhereverThePersonIs() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let center = await center([(first, StillMailbox())])
        center.writing.restore(from: folder)
        let window = MailWindowState()
        let viewer = UUID()
        center.setVisible(true, window: viewer)
        window.undoWindow = .milliseconds(50)
        window.write(.new, account: first, center: center)
        window.composition?.to = "jun@example.org"
        window.composition?.subject = "Offer"
        window.send(in: center)
        window.rest(in: center)
        center.setVisible(false, window: viewer)
        try await settle { !window.isLeaving && center.hasUnseenMail }
        let beside = MailWindowState()
        beside.resume(in: center)
        XCTAssertEqual(beside.composition?.subject, "Offer", "whichever window shows Mail next has it")
        XCTAssertEqual(beside.writingFailure, "draft")
        window.resume(in: center)
        XCTAssertNil(window.composition)
        beside.rest(in: center)
        StateFileWriter.shared.flush()

        let next = MailboxCenter(defaults: nil)
        next.writing.restore(from: folder)
        next.setEnabled(true)
        next.setAccounts([(first, StillMailbox())])
        XCTAssertTrue(next.hasUnseenMail)
        let reopened = MailWindowState()
        reopened.resume(in: next)
        XCTAssertEqual(reopened.composition?.subject, "Offer")
        XCTAssertEqual(reopened.writingFailure, "draft")
    }

    func testAMailboxThatWasTakenBackLeavesNothingHere() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let center = await center([(first, StillMailbox())])
        center.writing.restore(from: folder)
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.body = "> quoted"
        window.rest(in: center)
        center.noteNewMail()
        StateFileWriter.shared.flush()
        let file = folder.appending(path: MailWritingStore.fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        center.forgetEverything()
        window.rest(in: center)
        center.putWritingAside()
        StateFileWriter.shared.flush()
        XCTAssertNil(window.composition)
        XCTAssertFalse(center.hasUnseenMail)
        XCTAssertTrue(center.accounts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    func testWritingWaitsWhileItsAccountIsAway() async throws {
        let transport = WritingMailbox()
        let center = await center([(first, transport), (second, StillMailbox())])
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        center.setAccounts([(second, StillMailbox())])
        window.forgetAccounts(keeping: [second.id])
        XCTAssertNil(window.composition)
        window.resume(in: center)
        XCTAssertNil(window.composition)
        center.setAccounts([(first, transport)])
        window.resume(in: center)
        XCTAssertEqual(window.composition?.subject, "Offer")
        window.discard(in: center)
        XCTAssertNil(window.composition)
        XCTAssertTrue(center.writing.kept.isEmpty)
    }

    func testADraftIsSentOnceHoweverOftenItIsPressed() async throws {
        let transport = WritingMailbox()
        await transport.hold(true)
        let center = await center([(first, transport)])
        let window = MailWindowState()
        window.undoWindow = .zero
        let thread = draftThread()
        window.sendDraft(thread.messages[0], in: thread, center: center)
        window.sendDraft(thread.messages[0], in: thread, center: center)
        window.discardDraft(thread.messages[0], in: thread, center: center)
        XCTAssertTrue(window.isLeaving)
        window.write(.new, account: first, center: center)
        XCTAssertNil(window.composition)
        await transport.hold(false)
        try await settle { await transport.sent == ["server-d1"] && !window.isLeaving && window.composition == nil }
        let reads = await transport.draftReads
        XCTAssertEqual(reads, 1)
    }

    private func openDraft(_ id: String, in transport: DraftsFolder, of account: MailAccount? = nil) async throws
        -> (MailboxCenter, MailWindowState) {
        let account = account ?? first
        let center = await center([(account, transport)]), window = MailWindowState()
        window.undoWindow = .zero
        window.show(.folder(accountID: account.id, folderID: "Drafts"), in: center)
        try await settle { !window.rows(in: center).isEmpty }
        window.select(MailThreadKey(accountID: account.id, threadID: id), in: center)
        try await settle { window.thread != nil && !window.isOpening }
        return (center, window)
    }

    func testAWrittenDraftIsShownAsItWasLastSaved() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try XCTUnwrap(window.thread)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil }
        window.composition?.body = "Hello Jun"
        await window.save(in: center)
        window.composition?.body = "Hello Jun, tomorrow"
        window.close(in: center)
        try await settle { window.thread?.messages.first?.text == "Hello Jun, tomorrow" }
        XCTAssertEqual(window.selection?.threadID, "uid-4")
        XCTAssertFalse(window.isOpening)
        try await settle { window.rows(in: center).map(\.id.threadID) == ["uid-2", "uid-4"] }

        let again = try XCTUnwrap(window.thread)
        window.edit(again.messages[0], in: again, center: center)
        try await settle { window.composition != nil }
        XCTAssertEqual(window.composition?.body, "Hello Jun, tomorrow")
        window.discard(in: center)
        try await settle { window.selection?.threadID == "uid-2" && window.thread?.summary.subject == "Lunch" }
        let left = await transport.drafts.map(\.subject)
        XCTAssertEqual(left, ["Lunch"])
    }

    func testASentOrDiscardedDraftLeavesThePageAndTheList() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch", "Trip"])
        let (center, window) = try await openDraft("uid-2", in: transport)
        let shown = try XCTUnwrap(window.thread)
        window.sendDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.selection?.threadID == "uid-3" && window.thread?.summary.subject == "Trip" }
        XCTAssertNil(window.composition)
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["uid-1", "uid-3"])
        try await settle { center.folders[self.first.id]?.first?.unreadCount == 2 }
        let sent = await transport.sent
        XCTAssertEqual(sent, ["Hello"])

        let next = try XCTUnwrap(window.thread)
        window.discardDraft(next.messages[0], in: next, center: center)
        try await settle { window.selection?.threadID == "uid-1" }
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["uid-1"])
        try await settle { window.thread?.summary.subject == "Offer" }
    }

    func testASentOrDiscardedDraftLeavesEveryWindow() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch", "Trip"])
        let (center, window) = try await openDraft("uid-2", in: transport)
        let beside = MailWindowState(), inbox = MailWindowState()
        beside.mailbox = window.mailbox
        for other in [beside, inbox] {
            other.select(MailThreadKey(accountID: first.id, threadID: "uid-2"), in: center)
            try await settle { other.thread != nil && !other.isOpening }
        }
        let elsewhere = MailWindowState()
        elsewhere.select(MailThreadKey(accountID: first.id, threadID: "uid-1"), in: center)
        let shown = try XCTUnwrap(window.thread)
        window.discardDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.selection?.threadID == "uid-3" && beside.selection?.threadID == "uid-3" }
        try await settle { beside.thread?.summary.subject == "Trip" }
        XCTAssertEqual(elsewhere.selection?.threadID, "uid-1")
        XCTAssertNil(inbox.selection, "the next draft isn't in the list this window shows")
        let move = try XCTUnwrap(window.moved)
        XCTAssertEqual(move.to?.threadID, "uid-3")
        XCTAssertEqual([beside, inbox, elsewhere].map(\.moved), [move, move, move], "every window replaces the place alike")
    }

    func testASavedDraftKeepsItsRowAndEveryWindowFollowsIt() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport), beside = MailWindowState()
        let old = MailThreadKey(accountID: first.id, threadID: "uid-1")
        let new = MailThreadKey(accountID: first.id, threadID: "uid-3")
        beside.select(old, in: center)
        try await settle { beside.thread != nil && !beside.isOpening }
        let shown = try XCTUnwrap(window.thread)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil }
        await transport.holdLists(true)
        window.composition?.body = "Hello Jun"
        window.close(in: center)
        try await settle { window.selection == new && beside.selection == new }
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["uid-3", "uid-2"], "the row stays where it was")
        XCTAssertEqual(beside.thread?.messages.first?.text, "Hello Jun")
        for moved in [window.moved, beside.moved] {
            XCTAssertEqual(moved?.from, old)
            XCTAssertEqual(moved?.to, new)
        }
        await transport.holdLists(false)
        try await settle { window.rows(in: center).map(\.id.threadID) == ["uid-2", "uid-3"] }
    }

    func testADraftDiscardedWhileItIsSavedIsGone() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try XCTUnwrap(window.thread)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil && window.draftInHand == nil }
        window.composition?.body = "Hello Jun"
        window.close(in: center)
        window.discardDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.selection?.threadID == "uid-2" && window.draftInHand == nil }
        let left = await transport.drafts.map(\.subject)
        XCTAssertEqual(left, ["Lunch"])
        XCTAssertNil(window.failure)
    }

    private func write(_ words: String, in window: MailWindowState, _ center: MailboxCenter) async throws -> MailThread {
        let shown = try XCTUnwrap(window.thread)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil && window.draftInHand == nil }
        window.composition?.body = words
        return shown
    }

    func testADraftWhoseThreadStaysIsEditedAndDiscardedAsItWasLastSaved() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"], keepsThread: true)
        let (center, window) = try await openDraft("thread-1", in: transport)
        let shown = try await write("Hello Jun", in: window, center)
        window.close(in: center)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil && window.draftInHand == nil }
        XCTAssertEqual(window.composition?.body, "Hello Jun")
        window.composition?.body = "Hello again, Jun"
        window.close(in: center)
        window.discardDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.draftInHand == nil && window.selection?.threadID == "thread-2" }
        let left = await transport.drafts.map(\.subject)
        XCTAssertEqual(left, ["Lunch"])
        XCTAssertNil(window.failure)
    }

    func testADraftDiscardedDuringTwoSavesIsGone() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try await write("Hello Jun", in: window, center)
        await transport.holdSaves(true)
        let saving = Task { await window.save(in: center) }
        try await settle { window.isSaving }
        window.composition?.body = "Hello again, Jun"
        window.close(in: center)
        window.discardDraft(shown.messages[0], in: shown, center: center)
        await transport.holdSaves(false)
        await saving.value
        try await settle { window.draftInHand == nil && window.selection?.threadID == "uid-2" }
        let left = await transport.drafts.map(\.subject)
        XCTAssertEqual(left, ["Lunch"])
        XCTAssertNil(window.failure)
    }

    func testADraftClosedOrSentDuringItsSaveLeavesNoSecondOne() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        for sends in [false, true] {
            _ = try await write("Hello Jun", in: window, center)
            await transport.holdSaves(true)
            let saving = Task { await window.save(in: center) }
            try await settle { window.isSaving }
            if sends {
                window.send(in: center)
            } else {
                window.composition?.body = "Hello again, Jun"
                window.close(in: center)
            }
            await transport.holdSaves(false)
            await saving.value
            try await settle { window.composition == nil && !window.isSaving && !window.isSending }
            try await settle { window.selection?.threadID == (sends ? "uid-2" : "uid-4") }
            let left = await transport.drafts.map(\.body)
            XCTAssertEqual(left, sends ? ["Hello"] : ["Hello", "Hello again, Jun"])
        }
        let sent = await transport.sent
        XCTAssertEqual(sent, ["Hello Jun"])
        XCTAssertNil(window.failure)
    }

    func testADraftWithWordsThatWereNotSavedIsNotSent() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try await write("Hello Jun", in: window, center)
        await transport.holdSaves(true)
        window.close(in: center)
        window.sendDraft(shown.messages[0], in: shown, center: center)
        window.leave(center)
        await transport.holdSaves(false, thenFail: true)
        try await settle { window.draftInHand == nil }
        XCTAssertNil(window.composition)
        XCTAssertNotNil(window.failure)
        let sent = await transport.sent
        XCTAssertEqual(sent, [])
        window.resume(in: center)
        XCTAssertEqual(window.composition?.body, "Hello Jun")
    }

    func testADraftBeingWrittenInAnotherWindowIsNotSentFromThisOne() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let beside = MailWindowState()
        beside.select(MailThreadKey(accountID: first.id, threadID: "uid-1"), in: center)
        try await settle { beside.thread != nil && !beside.isOpening }
        _ = try await write("Hello Jun", in: beside, center)
        let shown = try XCTUnwrap(window.thread)
        window.sendDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.failure != nil && window.draftInHand == nil }
        XCTAssertEqual(window.failure, MailFailure.openElsewhere)
        XCTAssertNil(window.composition)
        XCTAssertEqual(beside.composition?.body, "Hello Jun")
        beside.composition?.body = "Hello"
        beside.undoWindow = .seconds(600)
        beside.send(in: center)
        window.sendDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.failure != nil && window.draftInHand == nil }
        XCTAssertNil(window.composition)
        beside.undoSend()
        let sent = await transport.sent
        XCTAssertEqual(sent, [])
    }

    func testADraftThatIsOpenInAnotherWindowIsLeftToThatWindow() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let beside = MailWindowState()
        beside.select(MailThreadKey(accountID: first.id, threadID: "uid-1"), in: center)
        try await settle { beside.thread != nil && !beside.isOpening }
        let shown = try XCTUnwrap(window.thread)
        beside.edit(shown.messages[0], in: shown, center: center)
        try await settle { beside.composition != nil && beside.draftInHand == nil }
        for press in [window.edit, window.sendDraft, window.discardDraft] {
            press(shown.messages[0], shown, center)
            try await settle { window.failure != nil && window.draftInHand == nil }
            XCTAssertEqual(window.failure, MailFailure.openElsewhere)
            XCTAssertNil(window.composition)
        }
        let left = await transport.drafts.map(\.subject)
        XCTAssertEqual(left, ["Offer", "Lunch"])

        beside.rest(in: center)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil && window.draftInHand == nil }
        XCTAssertNil(beside.composition, "nothing was written there, and its page was left")
        XCTAssertNil(window.failure)
    }

    func testADraftThatWasSentOnAPhoneIsSentAnewOnlyByASecondPress() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try XCTUnwrap(window.thread)
        window.edit(shown.messages[0], in: shown, center: center)
        try await settle { window.composition != nil && window.draftInHand == nil }
        try await transport.discardDraft("uid-1")
        window.send(in: center)
        try await settle { window.writingFailure != nil && !window.isSending }
        XCTAssertEqual(window.writingFailure, MailFailure.draftGone.message)
        XCTAssertEqual(window.composition?.body, "Hello")
        var sent = await transport.sent
        XCTAssertEqual(sent, [])
        window.send(in: center)
        try await settle { window.composition == nil && !window.isSending }
        sent = await transport.sent
        XCTAssertEqual(sent, ["Hello"])
    }

    func testAChangedDraftThatWasSentOnAPhoneIsSentAnewOnlyByASecondPress() async throws {
        enum Save: CaseIterable { case none, ended, underWay }
        for save in Save.allCases {
            let transport = DraftsFolder(account: second.id, subjects: ["Offer"], keepsID: true)
            let (center, window) = try await openDraft("uid-1", in: transport, of: second)
            _ = try await write("Hello Jun", in: window, center)
            try await transport.discardDraft("uid-1")
            if save == .ended { await window.save(in: center) }
            if save == .underWay {
                await transport.holdSaves(true)
                Task { await window.save(in: center) }
                try await settle { window.isSaving }
            }
            window.send(in: center)
            window.send(in: center)
            await transport.holdSaves(false)
            try await settle { window.writingFailure != nil && !window.isLeaving }
            XCTAssertEqual(window.writingFailure, MailFailure.draftGone.message)
            XCTAssertEqual(window.composition?.body, "Hello Jun")
            var sent = await transport.sent
            XCTAssertEqual(sent, [])
            window.send(in: center)
            try await settle { window.composition == nil && !window.isLeaving }
            sent = await transport.sent
            XCTAssertEqual(sent, ["Hello Jun"])
            let left = await transport.drafts.count
            XCTAssertEqual(left, 0)
        }
    }

    func testADraftThatIsLostASecondTimeIsToldOfAgain() async throws {
        let transport = DraftsFolder(account: second.id, subjects: ["Offer"], keepsID: true)
        let (center, window) = try await openDraft("uid-1", in: transport, of: second)
        _ = try await write("Hello Jun", in: window, center)
        for words in ["Hello Jun, today", "Hello Jun, tomorrow"] {
            try await transport.discardDraft(try XCTUnwrap(window.composition?.draftID))
            window.composition?.body = words
            window.send(in: center)
            try await settle { window.writingFailure != nil && !window.isLeaving }
            XCTAssertEqual(window.writingFailure, MailFailure.draftGone.message)
        }
        var sent = await transport.sent
        XCTAssertEqual(sent, [])
        window.send(in: center)
        try await settle { window.composition == nil && !window.isLeaving }
        sent = await transport.sent
        XCTAssertEqual(sent, ["Hello Jun, tomorrow"])
    }

    func testADraftIsLeftToAWindowWhoseSaveIsUnderWay() async throws {
        for closes in [false, true] {
            let transport = DraftsFolder(account: second.id, subjects: ["Offer"], keepsID: true)
            let (center, window) = try await openDraft("uid-1", in: transport, of: second)
            let beside = MailWindowState()
            beside.select(MailThreadKey(accountID: second.id, threadID: "uid-1"), in: center)
            try await settle { beside.thread != nil && !beside.isOpening }
            let shown = try await write("Hello Jun", in: beside, center)
            if closes {
                await transport.holdSaves(true)
                beside.close(in: center)
            } else {
                await transport.holdThreads(true)
                Task { await beside.save(in: center) }
                try await settle { beside.composition.map { beside.isChanged($0) } == false }
                beside.rest(in: center)
            }
            window.edit(shown.messages[0], in: shown, center: center)
            try await settle { window.failure != nil && window.draftInHand == nil }
            XCTAssertEqual(window.failure, MailFailure.openElsewhere)
            XCTAssertNil(window.composition)
            await transport.holdSaves(false)
            await transport.holdThreads(false)
            try await settle { !beside.isSaving && window.thread?.messages.first?.text == "Hello Jun" }
            let saved = try XCTUnwrap(window.thread)
            try await settle {
                window.edit(saved.messages[0], in: saved, center: center)
                return window.composition != nil
            }
            XCTAssertEqual(window.composition?.body, "Hello Jun")
        }
    }

    func testADraftWhoseWordsWereNotSavedIsOpenedWithThem() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"])
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try await write("Hello Jun", in: window, center)
        await transport.holdSaves(true)
        window.close(in: center)
        window.edit(shown.messages[0], in: shown, center: center)
        window.leave(center)
        await transport.holdSaves(false, thenFail: true)
        try await settle { window.draftInHand == nil }
        XCTAssertNil(window.composition)
        window.resume(in: center)
        XCTAssertEqual(window.composition?.body, "Hello Jun")
        await transport.holdSaves(false)
        await window.save(in: center)
        let kept = await transport.drafts.map(\.body)
        XCTAssertEqual(kept.sorted(), ["Hello", "Hello Jun"], "one draft of each subject")
    }

    func testAnUnreadNeighbourOfAGoneDraftIsNotOpened() async throws {
        let transport = DraftsFolder(account: first.id, subjects: ["Offer", "Lunch"], unread: "Lunch", keepsDiscarded: true)
        let (center, window) = try await openDraft("uid-1", in: transport)
        let shown = try XCTUnwrap(window.thread)
        window.discardDraft(shown.messages[0], in: shown, center: center)
        try await settle { window.selection == nil && window.draftInHand == nil }
        XCTAssertNil(window.thread, "a service that keeps the draft in its trash still answers for it")
        XCTAssertEqual(window.moved?.from.threadID, "uid-1")
        XCTAssertNil(window.moved?.to)
    }

    func testALateDraftDoesNotReplaceANewMessage() async throws {
        let transport = WritingMailbox()
        await transport.hold(true)
        let center = await center([(first, transport)])
        let window = MailWindowState()
        let thread = draftThread()
        window.edit(thread.messages[0], in: thread, center: center)
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        await transport.hold(false)
        try await settle { window.draftInHand == nil }
        XCTAssertEqual(window.composition?.subject, "Offer")
    }

    func testADraftSavedInOneAccountIsNotTakenToAnother() async throws {
        let transport = WritingMailbox(), other = WritingMailbox()
        let center = await center([(first, transport), (second, other)])
        let window = MailWindowState()
        window.write(.new, account: first, center: center)
        window.composition?.subject = "Offer"
        await transport.hold(true)
        let saving = Task { await window.save(in: center) }
        try await settle { window.isSaving }
        window.composition?.accountID = second.id
        await transport.hold(false)
        await saving.value
        let kept = await transport.drafts.count
        XCTAssertEqual(kept, 1)
        XCTAssertNil(window.composition?.draftID)

        await other.hold(true)
        window.close(in: center)
        XCTAssertEqual(center.writing.kept.map(\.composition.accountID), [second.id])
        await other.hold(false)
        try await settle { await other.drafts.count == 1 && center.writing.kept.isEmpty }
        let moved = await other.drafts.values.map(\.draftID)
        XCTAssertEqual(moved, [nil])
    }

    func testAKeptMessageTakesNoDraftOfAnotherAccount() {
        let store = MailWritingStore()
        var writing = MailComposition(accountID: first.id, subject: "Offer", body: "Earlier")
        var earlier = writing
        earlier.draftID = "draft-1"
        writing.accountID = second.id
        store.keep(writing, isClosing: true)
        store.saved(earlier)
        XCTAssertEqual(store.kept.map(\.composition), [writing])
    }

    func testAnEditedDraftTakesItsOwnKeptWords() {
        let store = MailWritingStore()
        var one = MailComposition(accountID: first.id, subject: "Offer")
        var two = MailComposition(accountID: first.id, subject: "Bill")
        one.draftID = "draft-1"
        two.draftID = "draft-2"
        store.keep(one)
        store.keep(two)
        XCTAssertEqual(store.take(for: [first.id], draft: two)?.composition, two)
        XCTAssertNil(store.take(for: [first.id], draft: two))
        XCTAssertEqual(store.take(for: [first.id])?.composition, one)
    }

    func testAKeptMessageIsShownOnceAndGoesWhenSaved() {
        let store = MailWritingStore()
        var writing = MailComposition(accountID: first.id, subject: "Offer")
        store.keep(writing)
        XCTAssertNil(store.take(for: [second.id]))
        XCTAssertEqual(store.take(for: [first.id])?.composition, writing)
        XCTAssertNil(store.take(for: [first.id]))
        writing.body = "Later"
        writing.draftID = "draft-1"
        store.saved(writing)
        XCTAssertTrue(store.kept.isEmpty)

        store.keep(writing, isClosing: true)
        XCTAssertFalse(store.waits(for: [first.id]))
        var earlier = writing
        earlier.body = "Earlier"
        earlier.draftID = "draft-2"
        store.saved(earlier)
        XCTAssertEqual(store.kept.map(\.composition.body), ["Later"])
        XCTAssertEqual(store.kept.map(\.composition.draftID), ["draft-2"])
        store.forgetAccounts(except: [second.id])
        XCTAssertTrue(store.kept.isEmpty)
    }

    func testANewMailIsWrittenFromAnAccountThatIsSignedIn() {
        let center = MailboxCenter(defaults: nil)
        let ended = MailAccount(id: UUID(), address: "old@example.com", provider: .gmail, needsSignIn: true)
        let open = MailAccount(id: UUID(), address: "dana@example.com", provider: .outlook)
        center.setAccounts([(ended, SignedOutMailTransport()), (open, SignedOutMailTransport())])
        XCTAssertEqual(center.accountForNewMail(in: .allInboxes)?.id, open.id)
        XCTAssertEqual(center.accountForNewMail(in: .folder(accountID: ended.id, folderID: "INBOX"))?.id, ended.id)
        center.setAccounts([(ended, SignedOutMailTransport())])
        XCTAssertEqual(center.accountForNewMail(in: .allInboxes)?.id, ended.id)
    }

    func testAPastedListOfAddressesIsReadWhole() {
        XCTAssertEqual(MailAddressList.joined("ana@example.com\r\nben@example.com;\r\n\r\n"), "ana@example.com, ben@example.com")
        XCTAssertEqual(MailAddressList.joined("ana@example.com ben@example.com, cho@example.com"),
                       "ana@example.com, ben@example.com, cho@example.com")
        let named = "\"Lee, Ana\" <ana@example.com>; Ben Oh <ben@example.com>,\nCho\tcho@example.com\n"
            + "\"dan@example.com\" <dan@example.com>"
        XCTAssertEqual(MailAddressList.parse(MailAddressList.joined(named)).map(\.address),
                       ["ana@example.com", "ben@example.com", "cho@example.com", "dan@example.com"])
        XCTAssertEqual(MailComposition.recipients("ana@example.com\nBen Oh <ben@example.com>"),
                       ["ana@example.com", "Ben Oh <ben@example.com>"])
        for whole in ["Ana Lee", "\"dan@example.com\" <dan@example.com>", "a@example.com,b@example.com", "Team: a@example.com"] {
            XCTAssertEqual(MailAddressList.joined(whole), whole)
        }
    }

    func testASenderIsMarkedTheSameEveryTime() {
        let named = MailAddress(name: "\"jun Seo\"", address: "Jun@Example.org")
        XCTAssertEqual(MailSenderMark.letter(of: named), "J")
        XCTAssertEqual(MailSenderMark.letter(of: MailAddress(address: "")), "?")
        XCTAssertTrue(MailSenderMark.tint(of: named) == MailSenderMark.tint(of: MailAddress(address: "jun@example.org")))
        XCTAssertEqual(thread("t1", senders: [named]).primarySender, named)
        XCTAssertEqual(thread("t2").primarySender.address, "t2")
    }

    func testHomeListsUnreadMailUnderToday() throws {
        var activity = NewTaskHomeActivity()
        activity.now = Date(timeIntervalSince1970: 1_790_000_000)
        let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        activity.sessions = [SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder, title: "Refactor",
                                           titleOrigin: .provider, status: .running, updatedAt: activity.now)]
        let mail = (1...DeskLines.mail + 2).map { thread("m\($0)", senders: [MailAddress(address: "jun@example.org")]) }
        let desk = activity.desk { _ in nil }
        let rows = try XCTUnwrap(DeskReading(desk, of: activity, layout: .two, mail: mail).sections[.today]).rows
        XCTAssertEqual(rows.first, .mail(mail.count, isFirst: true))
        XCTAssertEqual(rows.dropFirst().map(\.id), mail.prefix(DeskLines.mail).map { "mail \(first.id.uuidString)/\($0.id.threadID)" })
        XCTAssertNil(DeskReading(desk, of: activity, layout: .two).sections[.today])
    }

    func testAMailAccountNamedByItsAddressIsNamedOnce() throws {
        let url = try XCTUnwrap(URL(string: "imaps://imap.example.org"))
        func name(_ name: String, _ account: String?) -> String {
            ConnectorRecord(name: name, slug: "mail", serverURL: url, localService: .imapMail, account: account).displayName
        }
        XCTAssertEqual(name("dana@example.com", "Dana@example.com"), "dana@example.com")
        XCTAssertEqual(name("Example Mail", "dana@example.com"), "Example Mail · dana@example.com")
        XCTAssertEqual(name("Example Mail", nil), "Example Mail")
    }

    func testTheMailboxHasItsSwitchesOnWindows() {
        XCTAssertFalse(YardletSettingCatalog.withoutEffectHere.contains(YardletSetting.mailbox.id))
        XCTAssertEqual(YardletSetting.newMail.section, .notifications)
        XCTAssertEqual(YardletSetting.newMail.shownWhileOn, YardletSetting.mailbox.id)
    }
}
