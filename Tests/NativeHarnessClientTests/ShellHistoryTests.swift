import XCTest
@testable import NativeHarnessClient

final class ShellHistoryTests: XCTestCase {
    private let first = WindowItem.session(UUID())
    private let second = WindowItem.session(UUID())
    private let thread = MailThreadKey(accountID: UUID(), threadID: "t1")

    private func place(_ stop: ShellStop, _ task: WindowItem) -> ShellHistory.Place {
        ShellHistory.Place(stop: stop, task: task)
    }

    func testBackAndForwardWalkAcrossTabsAndCountATabChangeAsAStep() {
        var history = ShellHistory()
        let steps = [place(.tasks, .home), place(.tasks, first), place(.mail(nil), first), place(.mail(thread), first),
                     place(.calendar, first), place(.notes("a.md"), first)]
        steps.forEach { history.observe($0) }

        var here = steps.last!
        var walked: [ShellStop] = []
        while let step = history.goBack(from: here, tasksCanGoBack: here.task != .home) {
            switch step {
            case .tasks: here = place(.tasks, .home)
            case let .stop(stop, _): here = place(stop, here.task)
            }
            history.settle(at: here)
            walked.append(here.stop)
        }
        XCTAssertEqual(walked, [.calendar, .mail(thread), .mail(nil), .tasks, .tasks])
        XCTAssertFalse(history.canGoBack(at: here, tasksCanGoBack: false))

        var ahead: [ShellStop] = []
        while let step = history.goForward(from: here, tasksCanGoForward: here.task == .home) {
            switch step {
            case .tasks: here = place(.tasks, first)
            case let .stop(stop, _): here = place(stop, here.task)
            }
            history.settle(at: here)
            ahead.append(here.stop)
        }
        XCTAssertEqual(ahead, [.tasks, .mail(nil), .mail(thread), .calendar, .notes("a.md")])
    }

    func testReturningToTasksFromAnotherTabKnowsTheTaskMovedAndANewPlaceClearsForward() {
        var history = ShellHistory()
        history.observe(place(.tasks, first))
        history.observe(place(.mail(nil), first))
        history.observe(place(.tasks, second))
        XCTAssertEqual(history.back.last, .stop(.mail(nil), movesTasks: true))

        XCTAssertEqual(history.goBack(from: place(.tasks, second), tasksCanGoBack: true), .stop(.mail(nil), movesTasks: true))
        history.settle(at: place(.mail(nil), second))
        XCTAssertTrue(history.canGoForward(at: place(.mail(nil), second), tasksCanGoForward: false))
        history.observe(place(.calendar, second))
        XCTAssertFalse(history.canGoForward(at: place(.calendar, second), tasksCanGoForward: false))
    }

    func testAThreadThatIsGoneLeavesTheHistory() {
        let next = MailThreadKey(accountID: thread.accountID, threadID: "t2")
        var history = ShellHistory()
        for stop in [.tasks, .mail(nil), .mail(thread), .calendar, .mail(thread)] as [ShellStop] {
            history.observe(place(stop, first))
        }
        history.replace(.mail(thread), with: .mail(next))
        history.observe(place(.mail(next), first))
        XCTAssertEqual(history.back.map(stop), [.tasks, .mail(nil), .mail(next), .calendar])
        history.replace(.mail(next), with: .mail(nil))
        XCTAssertEqual(history.back.map(stop), [.tasks, .mail(nil), .calendar])

        var left = ShellHistory()
        for stop in [.mail(next), .mail(thread)] as [ShellStop] { left.observe(place(stop, first)) }
        left.replace(.mail(thread), with: .mail(next))
        XCTAssertEqual(left.back, [], "the step would lead to the place that is shown")
    }

    private func stop(_ step: ShellHistory.Step) -> ShellStop? {
        if case let .stop(stop, _) = step { stop } else { nil }
    }

    func testATaskStepTheTaskHistoryCannotTakeIsSkipped() {
        var history = ShellHistory()
        history.observe(place(.tasks, first))
        history.observe(place(.tasks, second))
        history.observe(place(.notes(nil), second))
        XCTAssertEqual(history.goBack(from: place(.notes(nil), second), tasksCanGoBack: false), .stop(.tasks, movesTasks: false))
        history.settle(at: place(.tasks, second))
        XCTAssertNil(history.goBack(from: place(.tasks, second), tasksCanGoBack: false))
        XCTAssertFalse(history.canGoBack(at: place(.tasks, second), tasksCanGoBack: false))
    }

    func testANewNoteIsAStepAndWhatStartupOrAWaitingThreadOpensIsNot() {
        var history = ShellHistory()
        history.observe(place(.notes(nil), first))
        history.observe(place(.notes("Untitled.md"), first))
        XCTAssertEqual(history.goBack(from: place(.notes("Untitled.md"), first), tasksCanGoBack: false),
                       .stop(.notes(nil), movesTasks: false))
        history.settle(at: place(.notes(nil), first))

        history.reset(at: place(.mail(nil), second))
        history.settle(at: place(.mail(thread), second))
        history.observe(place(.mail(thread), second))
        XCTAssertFalse(history.canGoBack(at: place(.mail(thread), second), tasksCanGoBack: false))
        XCTAssertFalse(history.canGoForward(at: place(.mail(thread), second), tasksCanGoForward: false))
    }

    func testTheSidebarsNewButtonFollowsTheTab() {
        XCTAssertEqual(ShellSection.allCases.map { SidebarNewAction.shown(in: $0, canWriteMail: true) },
                       ShellSection.allCases.map { [.mail: .mail, .notes: .note][$0] ?? SidebarNewAction.task })
        XCTAssertEqual(SidebarNewAction.shown(in: .mail, canWriteMail: false), .task)
    }
}
