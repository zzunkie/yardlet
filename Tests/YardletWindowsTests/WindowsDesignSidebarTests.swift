import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignSidebarTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-design-sidebar-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func task(_ status: SessionStatus = .ready, unread: Bool = false, failed: Bool = false,
                      harness: HarnessKind = .codex) -> SessionRecord {
        var session = SessionRecord(
            harness: harness, workspaceURL: URL(filePath: "C:/work/yardlet", directoryHint: .isDirectory),
            runtimeExecutableURL: URL(filePath: "C:/bin/codex.exe"), title: "Login fix", status: status, hasUnreadUpdate: unread)
        if failed { session.completionState = .failed }
        return session
    }

    private func pullRequest(_ state: TaskPullRequest.State, checks: TaskPullRequest.Checks? = nil,
                             review: TaskPullRequest.Review? = nil) throws -> TaskPullRequestRowMark? {
        let url = try XCTUnwrap(URL(string: "https://github.com/example/app/pull/3"))
        return TaskPullRequestRowMark(TaskPullRequest(number: 3, url: url, repository: nil, state: state, checks: checks,
                                                      review: review))
    }

    func testARowShowsOnlyItsMostPressingMark() throws {
        let failing = try pullRequest(.open, checks: .failing)
        let all = task(.waitingForApproval, unread: true, failed: true)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: all, isShellBusy: true, pullRequest: failing), .needsAnswer)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(.running, unread: true, failed: true)), .blocked)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(.running, unread: true)), .newReply)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(.running)), .running)
        XCTAssertNil(SidebarRowMarkProjection.mark(of: task(.completed)))
    }

    func testAQuestionLeftAfterTheTurnStillAsksForAnAnswer() {
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(), detail: TaskAttentionDetail(idleRequest: .input)), .needsAnswer)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(.running), detail: TaskAttentionDetail(isReconnecting: true)),
                       .blocked)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(), isShellBusy: true), .running)
    }

    func testOnlyAPullRequestThatNeedsWorkMarksTheRow() throws {
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: task(), pullRequest: try pullRequest(.open, checks: .failing)), .blocked)
        XCTAssertEqual(SidebarRowMarkProjection.mark(
            of: task(), pullRequest: try pullRequest(.open, checks: .passing, review: .changesRequested)), .blocked)
        XCTAssertNil(SidebarRowMarkProjection.mark(of: task(), pullRequest: try pullRequest(.open, checks: .passing)))
        XCTAssertNil(SidebarRowMarkProjection.mark(of: task(), pullRequest: try pullRequest(.merged)))
    }

    func testAFoldedRowShowsTheMostPressingMarkOfItsTasks() {
        let asked = task()
        let family = [task(.running), task(unread: true), asked]
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: family), .newReply)
        XCTAssertEqual(SidebarRowMarkProjection.mark(of: family, details: [asked.id: TaskAttentionDetail(idleRequest: .input)]),
                       .needsAnswer)
        XCTAssertNil(SidebarRowMarkProjection.mark(of: [task(), task(.completed)]))
    }

    func testAMarkDrawnWithoutWordsStillHasWordsToSpeak() {
        let marks: [SidebarRowMark] = [.needsAnswer, .blocked, .newReply, .running]
        XCTAssertEqual(marks.filter { !$0.showsWords }, [.newReply, .running])
        XCTAssertFalse(marks.contains { $0.title.isEmpty })
        XCTAssertEqual(Set(marks.map(\.title)).count, marks.count)
    }

    func testDeletingLeavesTheHarnessesCopyUnlessItIsTickedEachTime() {
        var question = TaskDeleteConfirmation(session: task())
        let kept = question.message
        XCTAssertTrue(question.offersProviderCopy)
        XCTAssertEqual(question.providerCopy, .kept)
        question.deletesProviderCopy = true
        XCTAssertEqual(question.providerCopy, .deleted)
        XCTAssertNotEqual(question.message, kept)
        for words in [kept, question.message, question.checkboxTitle] {
            XCTAssertTrue(words.contains(HarnessKind.codex.displayName), words)
        }
        XCTAssertTrue(question.title.contains("Login fix"))
        XCTAssertEqual(TaskDeleteConfirmation(session: task()).providerCopy, .kept)
    }

    func testAHarnessThatCannotDeleteItsCopyIsNeverAskedTo() {
        for harness in [HarnessKind.claudeCode, .openCode, .cursorAgent] {
            var question = TaskDeleteConfirmation(session: task(harness: harness))
            let message = question.message
            XCTAssertFalse(question.offersProviderCopy, "\(harness)")
            question.deletesProviderCopy = true
            XCTAssertEqual(question.providerCopy, .kept, "\(harness)")
            XCTAssertEqual(question.message, message, "\(harness)")
        }
    }

    func testTheTasksTabCannotBeHiddenAndTakesOverFromAHiddenOne() {
        XCTAssertTrue(SidebarTabVisibility.showsStrip(SidebarTabVisibility.shown(in: defaults)))
        XCTAssertEqual(SidebarTabVisibility.shownTab(.mail, in: defaults), .mail)
        for tab in SidebarTab.allCases { SidebarTabVisibility.hide(tab, in: defaults) }
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks])
        XCTAssertFalse(SidebarTabVisibility.showsStrip([.tasks]))
        XCTAssertEqual(SidebarTabVisibility.shownTab(.mail, in: defaults), .tasks)
        SidebarTabVisibility.show(.mail, in: defaults)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail])
    }

    func testMailIsReadOnlyAfterItsTabWasOpenedAndNoLongerOnceItIsHidden() {
        func isRead(_ tab: SidebarTab, _ key: String) -> Bool {
            SidebarTabReading.isOn(tab, legacyKey: key, in: defaults, newDesign: true)
        }
        XCTAssertTrue(SidebarTabVisibility.isShown(.mail, in: defaults))
        XCTAssertFalse(isRead(.mail, MailboxPreference.key))
        SidebarTabReading.noteOpened(.mail, in: defaults)
        XCTAssertTrue(isRead(.mail, MailboxPreference.key))
        XCTAssertFalse(isRead(.calendar, CalendarPreference.key))
        SidebarTabVisibility.hide(.mail, in: defaults)
        XCTAssertFalse(isRead(.mail, MailboxPreference.key))
    }

    func testWhoeverTurnedTheCalendarOnBeforeKeepsItWithoutOpeningItsTab() {
        defaults.set(true, forKey: CalendarPreference.key)
        for newDesign in [false, true] {
            XCTAssertTrue(SidebarTabReading.isOn(.calendar, legacyKey: CalendarPreference.key, in: defaults,
                                                 newDesign: newDesign))
        }
    }

    func testATabComesBackToWhatItShowedAndBrokenNotesStartAfresh() {
        let account = UUID()
        var memory = SidebarTabMemory()
        memory.tab = .mail
        memory.mailThread = MailThreadKey(accountID: account, threadID: "thread-7")
        memory.remember(.folder(accountID: account, folderID: "Sent"))
        XCTAssertEqual(SidebarTabMemory(memory.data), memory)
        XCTAssertEqual(SidebarTabMemory(memory.data).mailbox, .folder(accountID: account, folderID: "Sent"))
        XCTAssertEqual(SidebarTabMemory(Data("broken".utf8)).tab, .tasks)
    }
}
