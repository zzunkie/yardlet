import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHomeTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func task(_ title: String, minutesAgo: Double, status: SessionStatus = .completed, unread: Bool = false,
                      parent: SessionRecord? = nil) -> SessionRecord {
        var session = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "C:/claude.exe"),
                                    title: title, titleOrigin: .provider, status: status,
                                    updatedAt: now.addingTimeInterval(-minutesAgo * 60), hasUnreadUpdate: unread)
        session.parentTaskID = parent?.id
        return session
    }

    private func pullRequest(_ checks: TaskPullRequest.Checks) throws -> TaskPullRequest {
        TaskPullRequest(number: 7, url: try XCTUnwrap(URL(string: "https://github.com/example/shop/pull/7")),
                        repository: "example/shop", source: .transcriptLink, state: .open, checks: checks, review: nil)
    }

    private func activity(_ sessions: [SessionRecord], configure: (inout NewTaskHomeActivity) -> Void = { _ in }) -> NewTaskHomeActivity {
        var activity = NewTaskHomeActivity()
        activity.sessions = sessions
        activity.placeName = { _ in "shop" }
        activity.now = now
        configure(&activity)
        return activity
    }

    private func read(_ activity: NewTaskHomeActivity, layout: DeskLayout = .two, replyTaskID: UUID? = nil) -> DeskReading {
        DeskReading(activity.desk { _ in nil }, of: activity, layout: layout, replyTaskID: replyTaskID)
    }

    func testEnterOnTheAnsweredRowOpensItsTaskAndAClickStaysWithTheAnswer() {
        let id = UUID()
        func press(answersInPlace: Bool = true, isAnswering: Bool, byKey: Bool) -> NewTaskHomeAction {
            NewTaskHomeListsView.press(on: id, answersInPlace: answersInPlace, isAnswering: isAnswering, byKey: byKey)
        }
        XCTAssertEqual(press(isAnswering: true, byKey: true), .openTask(id))
        XCTAssertEqual(press(isAnswering: true, byKey: false), .reply(id))
        XCTAssertEqual(press(isAnswering: false, byKey: true), .reply(id))
        XCTAssertEqual(press(answersInPlace: false, isAnswering: false, byKey: false), .openTask(id))
    }

    func testWhatWaitsIsNamedByWhatItAsks() throws {
        let approve = task("Migrate", minutesAgo: 2, status: .waitingForApproval)
        let failed = task("Upload", minutesAgo: 5, status: .failed, unread: true)
        let checks = task("Badges", minutesAgo: 9)
        let failing = try pullRequest(.failing)
        let reading = read(activity([checks, failed, approve]) {
            $0.requestLine = { _ in NewTaskHomeRequestLine(text: "npm test", kind: .command) }
            $0.details = [failed.id: TaskAttentionDetail(errorMessage: "Overloaded")]
            $0.pullRequest = { $0 == checks.id ? failing : nil }
        }, replyTaskID: failed.id)
        let section = try XCTUnwrap(reading.sections[.waiting])
        let rows = section.rows.compactMap { if case let .waiting(row) = $0 { row } else { nil } }
        XCTAssertEqual(section.count, "3")
        XCTAssertEqual(rows.map(\.title), ["Migrate", "Upload", "Badges"])
        XCTAssertEqual(rows.map(\.tone), [.approval, .failure, .failure])
        XCTAssertEqual(rows.map(\.detail), [
            DeskWaitingDetail(text: "npm test", isCommand: true), DeskWaitingDetail(text: "Overloaded"),
            DeskWaitingDetail(text: L10n.format("Pull request #%lld: checks failed", 7)),
        ])
        XCTAssertEqual(rows.map(\.canMarkRead), [false, true, false])
        XCTAssertEqual(rows.map(\.isAnswering), [false, true, false])
        XCTAssertNil(rows[2].status)
    }

    func testARunningFamilyShowsItsSubtasksOnlyWhereThereIsRoom() throws {
        let root = task("Refactor", minutesAgo: 1, status: .running)
        let children = (0..<6).map { task("Part \($0)", minutesAgo: Double($0 + 2), status: .running, parent: root) }
        let activity = activity([root] + children) {
            $0.latestTurn = { [now] _ in TaskLatestTurn(startedAt: now.addingTimeInterval(-600)) }
        }
        func family(_ layout: DeskLayout) throws -> DeskReading.FamilyRow {
            let section = try XCTUnwrap(read(activity, layout: layout).sections[.running])
            XCTAssertEqual(section.rows.count, 1)
            guard case let .family(row) = section.rows[0] else { throw XCTSkip("no family") }
            return row
        }
        let wide = try family(.two)
        XCTAssertEqual(wide.members.map(\.title), ["Part 0", "Part 1", "Part 2", "Part 3"])
        XCTAssertNil(wide.elapsed)
        XCTAssertEqual(wide.facts, "shop · " + L10n.format("%lld running in the family", 7))
        XCTAssertNotNil(wide.members[0].note)
        XCTAssertEqual(try family(.one).members, [])
    }

    func testFinishedTasksFoldAfterFive() throws {
        let sessions = (0..<7).map { task("Done \($0)", minutesAgo: Double($0), unread: true) }
        let reading = read(activity(sessions) { $0.answerLine = { _ in "Fixed." } })
        let rows = try XCTUnwrap(reading.sections[.finished]).rows
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows.last, .fold(.finished, words: L10n.format("Show %lld more", 2)))
        guard case let .finished(first) = rows[0] else { return XCTFail("no finished row") }
        XCTAssertEqual(first.title, "Done 0")
        XCTAssertEqual(first.facts, "shop · Fixed.")
        XCTAssertEqual(try XCTUnwrap(reading.sections[.waiting]).rows, [.nothingWaiting])
        XCTAssertNil(reading.sections[.running])
    }

    func testWithNothingToShowOnlyTheHeaderAndTodayStay() {
        let reading = read(activity([task("Old", minutesAgo: 90)]))
        XCTAssertEqual(reading.placement, .quiet)
        XCTAssertEqual(reading.sections.keys.count, 0)
        XCTAssertEqual(reading.summary, L10n.string("Nothing waiting"))
    }

    func testRowsKeepTheirPlacesWhileTheyAreShown() {
        let first = task("First", minutesAgo: 1, unread: true), second = task("Second", minutesAgo: 2, unread: true)
        var later = second
        later.updatedAt = now
        let places = Desk.places([:], listing: activity([first, second]).desk { _ in nil }.listed)
        let desk = activity([first, later]).desk { _ in nil }
        XCTAssertEqual(desk.finished.map(\.title), ["Second", "First"])
        XCTAssertEqual(desk.keeping(places).finished.map(\.title), ["First", "Second"])
    }
}

extension WindowsHomeTests {
    func testHomeSaysWhatRunsLowAndOffersTheFoldersUnfinishedWork() throws {
        let failing = try pullRequest(.failing)
        let shop = task("Badges", minutesAgo: 3, unread: true)
        var home = activity([shop]) { $0.pullRequest = { _ in failing } }
        home.notices = { [.usage(account: "you@example.com", window: "5h", remaining: L10n.format("%.0f%% remaining", 8.0))] }
        let low = NewTaskHomeNotice.lowDisk(availableBytes: 2_000_000_000)
        XCTAssertEqual(home.notices(besides: [low], showsUsage: true).count, 2)
        XCTAssertEqual(home.notices(besides: [low], showsUsage: false), [low])

        let git = NewTaskFolderGitState(isRepository: true, branch: "feature/home", uncommittedFiles: 2)
        let rows = NewTaskHomeListsProjection.folderRows(
            folder: folder, startsChat: false, isInRepository: false, startsInNewWorktree: false, git: git,
            sessions: home.sessions, pullRequest: { _ in failing })
        XCTAssertEqual(rows.filter(\.isOfferedOnHome).map(\.title), [
            L10n.format("Fix the failing checks on %@", "feature/home"), L10n.format("Continue on %@", "feature/home"),
        ])
    }

    func testARunningTaskInTheFolderOffersANewWorktree() {
        let running = task("Badges", minutesAgo: 3, status: .running)
        func rows(_ inNewWorktree: Bool) -> [NewTaskFolderRow] {
            NewTaskHomeListsProjection.folderRows(
                folder: folder, startsChat: false, isInRepository: true, startsInNewWorktree: inNewWorktree, git: .none,
                sessions: [running]).filter(\.isOfferedOnHome)
        }
        XCTAssertEqual(rows(false).map(\.action), [.useNewWorktree])
        XCTAssertTrue(rows(true).isEmpty)
    }

    func testARunDueSoonAndASuggestionStandUnderTheirProject() {
        let schedule = ScheduledTask(name: "Check", prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                                     destination: ScheduleDestination(harness: .codex), createdAt: now)
        let nextRun = now.addingTimeInterval(3600)
        let suggestion = TaskAttentionSuggestion(id: "tests", title: "Add tests")
        let source = task("Badges", minutesAgo: 3)
        XCTAssertEqual(NewTaskHomeListsView.Line.upcoming(.schedule(schedule, nextRun: nextRun), now: now), .schedule(.init(
            id: "schedule:\(schedule.id)", harness: .codex, title: "Check",
            time: NewTaskHomeListsLayout.nextRunText(nextRun, now: now), action: .openSchedule(schedule.id))))
        XCTAssertEqual(NewTaskHomeListsView.Line.upcoming(.suggestion(suggestion, in: source), now: now), .suggestion(
            id: "suggestion:\(source.id):tests", title: "Add tests", task: L10n.format("Suggested in %@", "Badges"),
            action: .openTask(source.id)))
    }

    func testTheClosestLimitsComeFirst() {
        func line(_ name: String, _ percents: [Double], runsOut: [String: Date] = [:]) -> TokenUsageLimitLine {
            TokenUsageLimitLine(id: name, account: name, address: name, harness: .claudeCode, windows: percents.map {
                AccountUsageMetric(id: "\($0)", label: "\($0)", usedFraction: 1 - $0 / 100, detail: "", resetsAt: nil,
                                   evidence: .exactQuota)
            }, runsOutAt: runsOut)
        }
        let closest = TokenUsageClosestLimit.closest(
            [line("a", [60, 12]), line("b", [90, 40], runsOut: ["90.0": now])], limit: 3)
        XCTAssertEqual(closest.map(\.name), ["b · 90.0", "a · 12.0", "b · 40.0"])
    }

    func testALongProjectNameMakesTheTitleSmallerAndThenTaller() {
        func form(before: Double = 300, project: Double, after: Double = 20) -> NewTaskTitleForm {
            func widths(_ share: Double) -> NewTaskTitleForm.Widths {
                .init(before: before * share, project: project * share, after: after * share, clear: project == 0 ? 0 : 24)
            }
            return .fitting(large: widths(1), small: widths(0.8), in: 600)
        }
        XCTAssertEqual(form(project: 200), .large)
        XCTAssertEqual(form(project: 380), .small)
        XCTAssertEqual(form(project: 500), .two)
        XCTAssertEqual(form(project: 720), .three)
        XCTAssertEqual(form(project: 760, after: 0), .two)
        XCTAssertEqual(form(before: 900, project: 0, after: 0), .small)
    }
}
