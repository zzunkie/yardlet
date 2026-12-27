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

    private func failed(_ kind: ConversationItemKind) -> ConversationItem {
        ConversationItem(id: UUID().uuidString, kind: kind, phase: .failed,
                         source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    func testAFailedToolNeverReadsAsIfItHadWorked() {
        func tool(_ name: String, input: String? = nil) -> ConversationTool {
            var tool = ConversationTool(kind: .activity(name), name: name)
            tool.input = input
            return tool
        }
        func words(_ tool: ConversationTool, _ harness: HarnessKind) -> String {
            ConversationLineWording.tool(tool, phase: .failed, harness: harness, workspaceURL: nil).text
        }
        let mcp = tool("mcp__github__create_issue")
        XCTAssertEqual(words(mcp, .claudeCode), "github: create issue")
        XCTAssertTrue(ConversationLineWording.marksFailure(failed(.tool(mcp)), harness: .claudeCode))
        let plan = tool("TodoWrite", input: #"{"todos":[]}"#)
        XCTAssertEqual(words(plan, .claudeCode), L10n.string("claude.todos.failed"))
        XCTAssertFalse(ConversationLineWording.marksFailure(failed(.tool(plan)), harness: .claudeCode))
        XCTAssertFalse(ConversationLineWording.marksFailure(failed(.tool(tool("Read"))), harness: .claudeCode))
        let image = ConversationTool(kind: .imageGeneration, name: "")
        XCTAssertEqual(words(image, .codex), L10n.string("Image"))
        XCTAssertTrue(ConversationLineWording.marksFailure(failed(.tool(image)), harness: .codex))

        let command = ConversationCommand(command: "swift test", status: "failed")
        XCTAssertTrue(ConversationLineWording.marksFailure(failed(.command(command)), harness: .codex))
        XCTAssertFalse(ConversationLineWording.marksFailure(failed(.command(command)), harness: .claudeCode))
        let declined = ConversationCommand(command: "swift test", status: "declined")
        XCTAssertFalse(ConversationLineWording.marksFailure(failed(.command(declined)), harness: .codex))
        XCTAssertEqual(ConversationLineWording.spoken([ConversationLineWords(verb: "Ran", trailing: "ls")], marksFailure: true),
                       "Ran ls, " + L10n.string("Failed"))
        for harness in [HarnessKind.codex, .claudeCode, .openCode] {
            XCTAssertTrue(ConversationWorkSummary.title(for: [failed(.command(command))], harness: harness)
                .hasSuffix(", " + L10n.format("%lld failed", 1)))
        }
    }

    func testOutputIsShownWithoutItsEscapeSequences() {
        for (written, shown) in [
            ("\u{1B}[31m실패\u{1B}[0m: 2", "실패: 2"), ("\u{1B}[38;5;12;1mbold\u{1B}[m", "bold"), ("\u{1B}(Bplain", "plain"),
            ("\u{1B}]8;;https://example.test\u{1B}\\link\u{1B}]8;;\u{7}", "link"), ("\u{1B}[2K\rdone", "\rdone"),
            ("one\u{1B}[3", "one"), ("one\u{1B}", "one"), ("one\u{1B}]0;ti", "one"),
            ("no [31m sequence\r\n", "no [31m sequence\r\n"), ("", "")
        ] {
            XCTAssertEqual(TerminalEscapes.stripped(written), shown, written.debugDescription)
        }
        XCTAssertEqual(TerminalEscapes.stripped("\u{1B}]never ended\nnext line"), "never ended\nnext line")
    }

    func testFindSeesAllOfACodeBlock() {
        let lines = (1...200).map { "line \($0)" }.joined(separator: "\n")
        let segments = ConversationFindEngine.markdownSegments("```\n\(lines)\n```")
        XCTAssertEqual(segments.count, 1)
        XCTAssertTrue(segments.first?.text.contains("line 200") == true)
    }

    func testAPlaceOnALineThatRunsBothWaysIsTheNearestOne() {
        XCTAssertTrue(TextPositions.runsLeftward("abc שלום"))
        XCTAssertTrue(TextPositions.runsLeftward("مرحبا"))
        XCTAssertFalse(TextPositions.runsLeftward("한국어 abc 日本語 👍"))
        let carets: [(index: Int, x: Float)] = [(0, 0), (1, 10), (1, 10), (2, 20), (2, 50), (3, 40), (3, 40), (4, 30), (4, 30), (5, 20)]
        XCTAssertEqual(TextPositions.nearest(to: 12, among: carets), 1)
        XCTAssertEqual(TextPositions.nearest(to: 47, among: carets), 2)
        XCTAssertEqual(TextPositions.nearest(to: 32, among: carets), 4)
        XCTAssertEqual(TextPositions.nearest(to: 900, among: carets), 2)
        XCTAssertNil(TextPositions.nearest(to: 1, among: []))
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
