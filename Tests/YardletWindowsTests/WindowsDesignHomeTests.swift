import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignHomeTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
    private let now = Calendar(identifier: .gregorian).startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        .addingTimeInterval(12 * 3_600)

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func task(_ title: String, minutesAgo: Double = 1, status: SessionStatus = .completed, unread: Bool = false,
                      parent: SessionRecord? = nil) -> SessionRecord {
        var session = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "C:/claude.exe"),
                                    title: title, titleOrigin: .provider, status: status,
                                    updatedAt: now.addingTimeInterval(-minutesAgo * 60), hasUnreadUpdate: unread)
        session.parentTaskID = parent?.id
        return session
    }

    private func read(_ sessions: [SessionRecord], folds: DesignHomeReading.Folds = .init(), replyTaskID: UUID? = nil,
                      calendar: DeskCalendar? = nil, locale: Locale = Locale(identifier: "en_US"),
                      configure: (inout NewTaskHomeActivity) -> Void = { _ in }) -> DesignHomeReading {
        var activity = NewTaskHomeActivity()
        activity.sessions = sessions
        activity.placeName = { _ in "shop" }
        activity.now = now
        configure(&activity)
        return DesignHomeReading(activity.desk { _ in nil }, of: activity, folds: folds, replyTaskID: replyTaskID,
                                 calendar: calendar, locale: locale)
    }

    private func event(_ title: String, from start: Double, to end: Double, isAllDay: Bool = false) -> CalendarEvent {
        let calendar = CalendarKey(accountID: UUID(), calendarID: "work")
        return CalendarEvent(id: CalendarEventKey(calendar: calendar, eventID: title), title: title,
                             start: now.addingTimeInterval(start * 3_600), end: now.addingTimeInterval(end * 3_600),
                             isAllDay: isAllDay)
    }

    func testTheDesignsHomeIsShownOnlyWithTheSwitch() {
        NewDesign.parts = [.home]
        XCTAssertFalse(NewDesign.shows(.home))
        NewDesign.isOn = true
        XCTAssertTrue(NewDesign.shows(.home))
    }

    func testTheDateNamesItsWeekdayOnceInEveryLanguage() {
        for language in ["ko_KR", "en_US", "ja_JP", "zh_Hans_CN"] {
            let head = read([], locale: Locale(identifier: language)).head
            XCTAssertEqual(head.date.filter(\.isWeekday).count, 1, language)
            XCTAssertEqual(head.spoken, HomeDay.spoken(now, locale: Locale(identifier: language)), language)
        }
    }

    func testOnlyTheNextEventIsNamedAndTheRestAreCounted() {
        let accent = ThemeRGB(red: 0, green: 95, blue: 184)
        let events = [event("holiday", from: -12, to: 12, isAllDay: true), event("ended", from: -2, to: -1),
                      event("later", from: 3, to: 4), event("next", from: 1, to: 2)]
        let next = read([], calendar: DeskCalendar(events: events, accent: accent)).head.next
        XCTAssertEqual(next?.title, "next")
        XCTAssertEqual(next?.time, DeskDay.spoken(now.addingTimeInterval(3_600)))
        XCTAssertEqual(next?.more, L10n.format("%lld more today", 1))
        XCTAssertNil(read([], calendar: DeskCalendar(events: Array(events.prefix(2)), accent: accent)).head.next)
        XCTAssertNil(read([]).head.next)
    }

    func testACardAsksWhatItsTaskAsks() {
        let approve = task("Migrate", status: .waitingForApproval), failed = task("Upload", minutesAgo: 5, status: .failed, unread: true)
        func cards(approves: Bool) -> [DesignHomeReading.Card] {
            read([failed, approve], replyTaskID: failed.id) {
                $0.requestLine = { _ in NewTaskHomeRequestLine(text: "npm test", kind: .command, reason: "Run the tests?") }
                $0.approves = { _ in approves }
            }.cards
        }
        let shown = cards(approves: true)
        XCTAssertEqual(shown.map(\.id), [approve.id, failed.id])
        XCTAssertEqual(shown.map(\.ask), ["Run the tests?", L10n.string("Stopped without giving a reason")])
        XCTAssertEqual(shown.map(\.command), ["npm test", nil])
        XCTAssertEqual(shown.map(\.choice), [.approval, .open])
        XCTAssertEqual(shown.map(\.canMarkRead), [false, true])
        XCTAssertEqual(shown.map(\.isAnswering), [false, true])
        XCTAssertEqual(cards(approves: false).first?.choice, .answer)
    }

    func testFinishedSubtasksStandTogetherUntilTheyAreOpened() {
        let parent = task("Release"), children = (1...2).map { task("Part \($0)", minutesAgo: Double($0), unread: true, parent: parent) }
        let sessions = [parent, task("Alone", minutesAgo: 9, unread: true)] + children
        let folded = read(sessions)
        XCTAssertEqual(folded.news.map(\.key).first, "family \(parent.id)")
        XCTAssertEqual(folded.news.count, 2)
        XCTAssertEqual(folded.unread.count, 3)
        let opened = read(sessions, folds: .init(openFamilies: [parent.id])).news
        XCTAssertEqual(opened.count, 4)
        XCTAssertEqual(opened.map(\.key)[1...2].map { $0 }, children.map { "\($0.id)" })
    }

    func testMoreThanFiveRepliesAreFolded() {
        let sessions = (1...7).map { task("Task \($0)", minutesAgo: Double($0), unread: true) }
        let folded = read(sessions).news
        XCTAssertEqual(folded.count, DeskLines.finished + 1)
        XCTAssertEqual(folded.last, .more(words: L10n.format("Show %lld more", 2), isOpen: false))
        let opened = read(sessions, folds: .init(showsAllNews: true)).news
        XCTAssertEqual(opened.count, 8)
        XCTAssertEqual(opened.last, .more(words: L10n.string("Show less"), isOpen: true))
    }

    func testRunningWorkIsOneLineAndLeavesTheHomeQuiet() {
        let running = task("Refactor", status: .running)
        let folded = read([running])
        XCTAssertTrue(folded.isQuiet)
        XCTAssertEqual(folded.running?.words, L10n.format("%lld running", 1))
        XCTAssertEqual(folded.running?.families, [])
        XCTAssertEqual(read([running], folds: .init(showsRunning: true)).running?.families.map(\.id), [running.id])
        XCTAssertNil(read([]).running)
        XCTAssertFalse(read([running, task("Done", unread: true)]).isQuiet)
    }

    func testTheKeysMoveByLineAndReachTheButtonsOfACard() {
        let steps = DesignHomeSteps(lines: [["event"], ["a", "deny a", "allow a"], ["b", "mark all"], ["running"]])
        XCTAssertEqual(steps.first, "a")
        XCTAssertEqual(steps.moved(.down, from: "a"), "b")
        XCTAssertEqual(steps.moved(.down, from: "allow a"), "b")
        XCTAssertEqual(steps.moved(.up, from: "a"), "event")
        XCTAssertNil(steps.moved(.up, from: "event"))
        XCTAssertNil(steps.moved(.down, from: "running"))
        XCTAssertEqual(steps.moved(.right, from: "a"), "deny a")
        XCTAssertEqual(steps.moved(.right, from: "deny a"), "allow a")
        XCTAssertNil(steps.moved(.right, from: "allow a"))
        XCTAssertEqual(steps.moved(.left, from: "deny a"), "a")
        XCTAssertNil(steps.moved(.down, from: "gone"))
    }

    func testAnAnsweredCardLeavesTheKeyboardOnARowNeverOnAButtonThatAnswers() {
        let steps = DesignHomeSteps(lines: [["b", "deny b", "allow b"], ["c"]])
        XCTAssertEqual(steps.kept("allow b", at: 1), "allow b")
        XCTAssertEqual(steps.kept("allow a", at: 0), "b")
        XCTAssertEqual(steps.kept("gone", at: 7), "c")
        XCTAssertNil(DesignHomeSteps().kept("gone", at: 0))
        XCTAssertEqual(DesignHomeSteps(lines: [["event"]]).first, "event")
    }

    func testTheButtonsStandBesideTheWordsWhileTheseKeepTheirRoom() {
        XCTAssertEqual(DesignHomeCardPlace.fitting(width: 674, actions: 180), .beside)
        XCTAssertEqual(DesignHomeCardPlace.fitting(width: 414, actions: 180), .beside)
        XCTAssertEqual(DesignHomeCardPlace.fitting(width: 413, actions: 180), .below)
        XCTAssertEqual(DesignHomeCardPlace.fitting(width: 414, actions: 180, scale: 1.5), .below)
    }

    func testALongDateIsDrawnSmallerDownToThreeQuarters() {
        XCTAssertEqual(DesignHomeDateSize.fitting(words: 300, in: 400), 32)
        XCTAssertEqual(DesignHomeDateSize.fitting(words: 320, in: 300), 30)
        XCTAssertEqual(DesignHomeDateSize.fitting(words: 900, in: 300), 24)
        XCTAssertEqual(DesignHomeDateSize.fitting(words: 0, in: 0), 32)
    }
}
