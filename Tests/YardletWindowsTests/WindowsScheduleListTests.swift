import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleListTests: XCTestCase {
    func testAFoldedGroupSaysHowManySchedulesStoppedThemselves() {
        func entry(_ reason: ScheduleStopReason?) -> ScheduleListSections.Entry {
            var schedule = ScheduledTask(name: "Tidy", prompt: "Tidy", trigger: .once(.now),
                                         destination: .init(harness: .codex), isEnabled: false)
            schedule.state.stopReason = reason
            return .init(schedule: schedule, nextRun: nil)
        }
        let calm = ScheduleFoldHeader.name(.off, [entry(nil)], isOpen: false)
        XCTAssertEqual(calm, [L10n.string("Off scheduled tasks group"), "1", L10n.string("Collapsed")].joined(separator: ", "))
        let one = ScheduleFoldHeader.name(.off, [entry(nil), entry(.repeatedFailures)], isOpen: true)
        XCTAssertTrue(one.contains(L10n.string("1 stopped schedule")))
        let two = ScheduleFoldHeader.name(.off, [entry(.expired), entry(.repeatedFailures)], isOpen: false)
        XCTAssertTrue(two.contains(L10n.format("%lld stopped schedules", Int64(2))))
        let finished = ScheduleFoldHeader.name(.finished, [entry(.expired)], isOpen: false)
        XCTAssertFalse(finished.contains(L10n.string("1 stopped schedule")))
    }

    func testAFoldedGroupListsItsSchedulesOnlyWhileItIsOpen() {
        func schedule(_ name: String, isEnabled: Bool, continuing task: UUID? = nil) -> ScheduledTask {
            var destination = ScheduleDestination(harness: .codex)
            if let task {
                destination.mode = .continueTask
                destination.targetTaskID = task
            }
            return ScheduledTask(name: name, prompt: name, trigger: .once(.now), destination: destination, isEnabled: isEnabled)
        }
        let task = UUID(), soon = Date.now.addingTimeInterval(60)
        let next = schedule("Next", isEnabled: true, continuing: task), off = schedule("Off", isEnabled: false)
        let source = ScheduleSource(read: { .init() }, nextRun: { _ in soon }, titles: { _ in [task: "Weekly notes"] },
                                    context: { fatalError() }, runNow: { _ in }, setEnabled: { _, _ in }, delete: { _, _ in })
        let state = ScheduleSource.State(schedules: [off, next])
        let sections = ScheduleListSections(state.schedules, nextRun: source.nextRun)
        func ids(open: Set<ScheduleListSections.Section>) -> [ScheduleListRows.Entry] {
            ScheduleListRows.entries(state, sections: sections, source: source, selection: next.id, expanded: open)
        }
        let closed = ids(open: [])
        XCTAssertEqual(closed.dropFirst().map(\.id), [next.id.uuidString, "fold:off"])
        guard case let .schedule(row) = closed[1].row else { return XCTFail("The next run is not listed") }
        XCTAssertEqual(row.continued, "Weekly notes")
        XCTAssertTrue(row.isSelected)
        XCTAssertEqual(ids(open: [.off]).last?.id, off.id.uuidString)
        let nothing = ScheduleListRows.entries(.init(), sections: ScheduleListSections([], nextRun: { _ in nil }), source: source,
                                               selection: nil, expanded: [])
        XCTAssertEqual(nothing.map(\.row), [.words(L10n.string("No scheduled tasks."))])
    }
}
