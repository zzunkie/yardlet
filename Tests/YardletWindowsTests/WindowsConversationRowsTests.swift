import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationRowsTests: XCTestCase {
    private func schedule(_ trigger: ScheduleTrigger) -> ScheduledTask {
        ScheduledTask(name: "Report", prompt: "-", trigger: trigger,
                      destination: ScheduleDestination(harness: .codex), createdAt: Date())
    }

    func testAMadeScheduleShowsItsPresentNameAndWhenItRuns() throws {
        let center = ScheduledTaskCenter()
        let made = schedule(.daily([ScheduleTime(hour: 9, minute: 0)]))
        center.create(made)
        let row = ScheduleCreatedRow.Reading(.init(scheduleID: made.id, name: "First name"), center: center)
        XCTAssertEqual(row.name, "Report")
        XCTAssertTrue(row.opens)
        XCTAssertFalse(row.isGone)
        XCTAssertTrue(row.detail.contains(ScheduleText.summary(made.trigger, now: center.displayNow)))
        XCTAssertTrue(row.detail.contains(" · "))
    }

    func testADeletedScheduleKeepsItsNameAndHasNothingToOpen() {
        let row = ScheduleCreatedRow.Reading(.init(scheduleID: UUID(), name: "First name"), center: ScheduledTaskCenter())
        XCTAssertEqual(row.name, "First name")
        XCTAssertEqual(row.detail, L10n.string("Deleted"))
        XCTAssertTrue(row.isGone)
        XCTAssertFalse(row.opens)
    }

    func testWithoutTheScheduleListTheRowSaysOnlyWhatItIs() {
        let row = ScheduleCreatedRow.Reading(.init(scheduleID: UUID(), name: "First name"), center: nil)
        XCTAssertEqual(row.detail, L10n.string("Scheduled task"))
        XCTAssertFalse(row.isGone)
        XCTAssertFalse(row.opens)
    }

    func testAWarningIsShownOnlyUntilTheLimitResets() {
        let reset = Date(timeIntervalSince1970: 1_000)
        let notices = TaskProviderNotices(limitWarning: HarnessRateLimit(status: .warning, resetsAt: reset))
        XCTAssertNotNil(ProviderNoticeLines.Reading(notices, now: reset - 1).warning)
        XCTAssertTrue(ProviderNoticeLines.Reading(notices, now: reset + 1).isEmpty)
        XCTAssertTrue(ProviderNoticeLines.Reading(nil).isEmpty)
        XCTAssertFalse(ProviderNoticeLines.Reading(TaskProviderNotices(reconnecting: true)).isEmpty)
    }

    func testAPairedComputersNoticesReadTheSame() {
        var shown = RemoteTaskNotices()
        XCTAssertTrue(ProviderNoticeLines.Reading(shown.providerNotices).isEmpty)
        shown.resumedAfterRestart = true
        shown.warning = RemoteLimit(status: "warning", window: "session", usedFraction: 0.8)
        shown.warningReset = 2_000_000
        let notices = shown.providerNotices
        XCTAssertTrue(notices.resumedAfterRestart)
        XCTAssertFalse(notices.reconnecting)
        XCTAssertEqual(notices.limitWarning?.status, .warning)
        XCTAssertEqual(notices.limitWarning?.usedFraction, 0.8)
        XCTAssertEqual(notices.limitWarning?.resetsAt, Date(timeIntervalSince1970: 2_000))
    }

    func testALongCommandOutputShowsItsLastLinesFirst() {
        let output = (1...20).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n"
        let window = CodexCommandOutputWindow(output)
        XCTAssertEqual(window.text, (9...20).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertTrue(window.isTruncated)
        XCTAssertFalse(CodexCommandOutputWindow("Build complete\n").isTruncated)
        XCTAssertEqual(CodexCommandOutputWindow(String(repeating: "x", count: 1_000_000)).text.count, 2_400)
    }

    func testAFailedStepKeepsItsCapitalWhereItsWordsComeFirst() {
        let command = ConversationCommand(command: "cat log.txt", workingDirectory: nil, status: "failed", output: nil,
                                          exitCode: 1, durationMilliseconds: nil, description: "Read the logs")
        func words(_ language: String) -> String {
            ConversationLineWording.command(command, phase: .failed, harness: .claudeCode) { key in
                L10n.string(key, languageCode: language)
            }.map(\.text).joined()
        }
        XCTAssertEqual(words("ko"), "Read the logs 실패")
        XCTAssertEqual(words("en"), "Failed to read the logs")
    }

    func testNewOutputOfARunningCommandLeavesItsLineInPlace() {
        func item(_ output: String?, status: String = "running", phase: ConversationItemPhase = .running) -> ConversationItem {
            var item = ConversationItem(
                id: "a", kind: .command(ConversationCommand(command: "swift test", workingDirectory: nil, status: status,
                                                            output: output, exitCode: nil, durationMilliseconds: nil)),
                phase: phase, source: .transcript(TranscriptEntry(content: .plan(output ?? ""))))
            item.copyDetails = output
            return item
        }
        XCTAssertTrue(item("one\n").differsOnlyInOutput(from: item("one\ntwo\n")))
        XCTAssertFalse(item(nil).differsOnlyInOutput(from: item("one\n")))
        XCTAssertFalse(item("one\n").differsOnlyInOutput(from: item("one\ntwo\n", phase: .completed)))
        XCTAssertFalse(item("one\n").differsOnlyInOutput(from: item("one\ntwo\n", status: "completed")))
    }
}
