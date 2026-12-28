import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NewSidebarTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
    }

    private func defaults(_ label: String) throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite(label)))
    }

    func testTabsShowUntilHiddenAndOnlyTasksHidesTheStrip() throws {
        let defaults = try defaults("SidebarTabs")
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar, .notes])
        XCTAssertTrue(SidebarTabVisibility.showsStrip(SidebarTabVisibility.shown(in: defaults)))

        defaults.set(false, forKey: MailboxPreference.key)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .calendar, .notes], "An explicit off stays hidden")

        SidebarTabVisibility.hide(.tasks, in: defaults)
        SidebarTabVisibility.hide(.calendar, in: defaults)
        SidebarTabVisibility.hide(.notes, in: defaults)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks])
        XCTAssertFalse(SidebarTabVisibility.showsStrip([.tasks]))
        XCTAssertEqual(SidebarTabVisibility.shownTab(.calendar, in: defaults), .tasks)

        SidebarTabVisibility.show(.mail, in: defaults)
        XCTAssertNil(defaults.object(forKey: MailboxPreference.key))
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail])
        XCTAssertEqual(SidebarTabVisibility.hideableTabs, [.mail, .calendar, .notes])
    }

    func testEachTabRemembersWhatWasShownAcrossLaunches() throws {
        let account = UUID()
        var memory = SidebarTabMemory()
        memory.tab = .mail
        memory.mailThread = MailThreadKey(accountID: account, threadID: "thread-7")
        memory.remember(.folder(accountID: account, folderID: "Sent"))
        memory.calendarSpan = CalendarSpan.day.rawValue

        let restored = SidebarTabMemory(memory.data)
        XCTAssertEqual(restored, memory)
        XCTAssertEqual(restored.mailbox, .folder(accountID: account, folderID: "Sent"))
        memory.remember(.allInboxes)
        XCTAssertEqual(memory.mailbox, .allInboxes)
        XCTAssertEqual(SidebarTabMemory(Data("broken".utf8)), SidebarTabMemory())
    }

    func testAShownTabReadsNothingUntilItIsFirstOpened() throws {
        let defaults = try defaults("SidebarTabReading")
        XCTAssertFalse(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: true))
        XCTAssertTrue(SidebarTabVisibility.isShown(.mail, in: defaults))

        SidebarTabReading.noteOpened(.mail, in: defaults)
        XCTAssertTrue(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: true))
        XCTAssertFalse(SidebarTabReading.isOn(.calendar, legacyKey: CalendarPreference.key, in: defaults, newDesign: true))

        SidebarTabVisibility.hide(.mail, in: defaults)
        XCTAssertFalse(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: true))

        defaults.set(true, forKey: CalendarPreference.key)
        XCTAssertTrue(SidebarTabReading.isOn(.calendar, legacyKey: CalendarPreference.key, in: defaults, newDesign: true),
                      "Turning the old switch on already agreed to reading")
        SidebarTabVisibility.hide(.notes, in: defaults)
        SidebarTabReading.noteOpened(.notes, in: defaults)
        XCTAssertFalse(SidebarTabReading.reads(.notes, in: defaults))
    }

    func testTheOldDesignKeepsOneSwitchForShowingAndReading() throws {
        let defaults = try defaults("SidebarTabReadingOff")
        SidebarTabReading.noteOpened(.mail, in: defaults)
        XCTAssertFalse(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: false))
        defaults.set(true, forKey: MailboxPreference.key)
        XCTAssertTrue(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: false))
        defaults.set(false, forKey: MailboxPreference.key)
        XCTAssertFalse(SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults, newDesign: false))

        let context = YardletSettingsContext(defaults: defaults)
        XCTAssertTrue(YardletSetting.mailbox.isShown(in: context))
        XCTAssertTrue(YardletSetting.calendar.isShown(in: context))
        XCTAssertFalse(YardletSetting.newMail.isShown(in: context))
        defaults.set(true, forKey: MailboxPreference.key)
        XCTAssertTrue(YardletSetting.newMail.isShown(in: context))
    }

    func testSettingsLeaveOutTheTabSwitchesAndKeepNewMailWhileMailIsRead() throws {
        NewDesign.isOn = true
        let defaults = try defaults("SidebarTabSettings")
        let context = YardletSettingsContext(defaults: defaults)
        XCTAssertFalse(YardletSetting.mailbox.isShown(in: context))
        XCTAssertFalse(YardletSetting.calendar.isShown(in: context))
        XCTAssertFalse(YardletSetting.newMail.isShown(in: context))
        SidebarTabReading.noteOpened(.mail, in: defaults)
        XCTAssertTrue(YardletSetting.newMail.isShown(in: context))
        XCTAssertEqual(YardletSetting.newMail.target(in: context)?.id, YardletSetting.newMail.id)
    }

    func testAConnectedAccountIsNotReadOrSentToThePhoneBeforeItsTabOpens() async throws {
        NewDesign.isOn = true
        let defaults = try defaults("SidebarTabFirstOpen")
        let mail = ConnectorRecord(name: "Outlook Mail", slug: "outlook", serverURL: LocalConnectorService.outlookMail.address,
                                   authorization: .oauth, status: .connected, localService: .outlookMail,
                                   account: "me@example.org", accountSignInID: UUID())
        let calendar = ConnectorRecord(name: "Outlook Calendar", slug: "outlook-calendar",
                                       serverURL: LocalConnectorService.outlookCalendar.address, authorization: .oauth,
                                       status: .connected, localService: .outlookCalendar, account: "me@example.org",
                                       accountSignInID: UUID())
        let center = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [mail, calendar]), credentials: InMemoryConnectorCredentialStore(),
            http: FakeAppStoreConnect(), userAgent: nil, sha256: MacOAuthUserAgent.sha256, clientVersion: "1"))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        model.connectorCenter = center
        addTeardownBlock { @MainActor in
            model.mailbox.forget()
            await model.shutdown()
        }
        XCTAssertTrue(center.hasAccount(for: .mail))
        XCTAssertTrue(center.hasAccount(for: .calendar))
        XCTAssertFalse(center.hasAccount(for: .notes))

        model.startMailbox(defaults: defaults)
        model.startCalendar(defaults: defaults)
        XCTAssertFalse(model.mailbox.isEnabled)
        XCTAssertTrue(model.mailbox.accounts.isEmpty)
        XCTAssertFalse(model.calendar.isEnabled)
        XCTAssertTrue(model.calendar.accounts.isEmpty)

        SidebarTabReading.noteOpened(.mail, in: defaults)
        try await waitUntil { model.mailbox.isEnabled && !model.mailbox.accounts.isEmpty }
        XCTAssertFalse(model.calendar.isEnabled, "Opening Mail leaves the calendar unread")

        SidebarTabReading.noteOpened(.calendar, in: defaults)
        try await waitUntil { model.calendar.isEnabled && !model.calendar.accounts.isEmpty }
    }

    func testRowsShowOnlyTheFourMarksInTheirOrder() throws {
        let url = try XCTUnwrap(URL(string: "https://github.com/example/app/pull/3"))
        func task(_ status: SessionStatus = .ready, unread: Bool = false, failed: Bool = false) -> SessionRecord {
            var session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/marks"),
                                        runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Task", status: status,
                                        hasUnreadUpdate: unread)
            if failed { session.completionState = .failed }
            return session
        }
        let failing = TaskPullRequestRowMark(TaskPullRequest(number: 3, url: url, repository: nil, state: .open,
                                                             checks: .failing, review: nil))
        let changes = TaskPullRequestRowMark(TaskPullRequest(number: 3, url: url, repository: nil, state: .open,
                                                             checks: .passing, review: .changesRequested))
        let merged = TaskPullRequestRowMark(TaskPullRequest(number: 3, url: url, repository: nil, state: .merged))
        func mark(_ session: SessionRecord, _ detail: TaskAttentionDetail?, _ busy: Bool,
                  _ pullRequest: TaskPullRequestRowMark?) -> SidebarRowMark? {
            SidebarRowMarkProjection.mark(of: session, detail: detail, isShellBusy: busy, pullRequest: pullRequest)
        }

        XCTAssertEqual(mark(task(.waitingForApproval, unread: true, failed: true), nil, false, failing), .needsAnswer)
        XCTAssertEqual(mark(task(), TaskAttentionDetail(idleRequest: .input), false, nil), .needsAnswer)
        XCTAssertEqual(mark(task(.running), TaskAttentionDetail(pendingRequest: .input), false, nil), .needsAnswer)
        XCTAssertEqual(mark(task(unread: true, failed: true), nil, false, nil), .blocked)
        XCTAssertEqual(mark(task(.running), TaskAttentionDetail(isReconnecting: true), false, nil), .blocked)
        XCTAssertEqual(mark(task(), TaskAttentionDetail(usageLimit: HarnessRateLimit(status: .rejected, window: .session)), false, nil), .blocked)
        XCTAssertEqual(mark(task(unread: true), nil, false, failing), .blocked)
        XCTAssertEqual(mark(task(), nil, false, changes), .blocked)
        XCTAssertEqual(mark(task(.running, unread: true), nil, false, nil), .newReply)
        XCTAssertEqual(mark(task(.running), nil, false, nil), .running)
        XCTAssertEqual(mark(task(), nil, true, nil), .running)
        XCTAssertNil(mark(task(), nil, false, merged))
        XCTAssertNil(mark(task(.completed), nil, false, nil))

        let family = [task(.running), task(unread: true), task(failed: true)]
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: family), .blocked)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: [task(.running), task(unread: true)]), .newReply)
        XCTAssertNil(SidebarRowMarkProjection.mark(of: [task()]))
    }

    func testOnlyCodexOffersToDeleteItsOwnCopyAndTheWordsFollowTheChoice() {
        func task(_ harness: HarnessKind) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp/delete"),
                          runtimeExecutableURL: URL(filePath: "/tmp/cli"), title: "Login fix")
        }
        var codex = TaskDeleteConfirmation(session: task(.codex))
        XCTAssertTrue(codex.offersProviderCopy)
        XCTAssertFalse(codex.deletesProviderCopy, "Starts off and does not remember the last choice")
        XCTAssertEqual(codex.providerCopy, .kept)
        XCTAssertTrue(codex.message.contains("only"))
        XCTAssertTrue(codex.checkboxTitle.contains("Codex"))
        codex.deletesProviderCopy = true
        XCTAssertEqual(codex.providerCopy, .deleted)
        XCTAssertTrue(codex.message.contains("can’t be undone"))
        XCTAssertFalse(TaskDeleteConfirmation(session: task(.codex)).deletesProviderCopy)

        for harness in [HarnessKind.claudeCode, .openCode, .cursorAgent] {
            var other = TaskDeleteConfirmation(session: task(harness))
            XCTAssertFalse(other.offersProviderCopy, "\(harness)")
            other.deletesProviderCopy = true
            XCTAssertEqual(other.providerCopy, .kept, "\(harness)")
            XCTAssertTrue(other.message.contains(harness.displayName), "\(harness)")
        }
    }
}
