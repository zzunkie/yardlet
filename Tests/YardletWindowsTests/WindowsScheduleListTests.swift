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
}
