import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScreenReaderTests: XCTestCase {
    private func moment(_ status: ConversationTurnStatus?, outcome: ConversationTurnOutcome? = nil,
                        request: ConversationRequest? = nil, notice: String? = nil) -> ConversationSpeech.Moment {
        let turns = status.map {
            [ConversationTurn(id: "one", status: $0, timing: ConversationTurnTiming(), outcome: outcome)]
        } ?? []
        return .init(ConversationPresentation(harness: .codex, turns: turns), request: request, notice: notice)
    }

    private func request(_ id: String, _ state: ConversationRequestState = .pending) -> ConversationRequest {
        ConversationRequest(id: id, title: "Run a command", state: state,
                            source: .transcript(TranscriptEntry(content: .plan(id))))
    }

    private func failure(_ message: String) -> ConversationTurnOutcome {
        .error(ConversationTurnError(title: nil, message: message, isRecoverable: true))
    }

    private var finished: String { L10n.format("%@ finished.", HarnessKind.codex.displayName) }

    func testAFinishedAnswerIsToldOnceAndOpeningAnOldTaskSaysNothing() {
        var speech = ConversationSpeech()
        XCTAssertEqual(speech.words(for: moment(.completed)), [])
        XCTAssertEqual(speech.words(for: moment(.running)), [])
        XCTAssertEqual(speech.words(for: moment(.running)), [])
        XCTAssertEqual(speech.words(for: moment(.completed)), [finished])
        XCTAssertEqual(speech.words(for: moment(.completed)), [])
        XCTAssertEqual(speech.words(for: moment(.running)), [])
        XCTAssertEqual(speech.words(for: moment(.interrupted)), [])
    }

    func testAPressUnderWayIsAddedToTheStateAndTakenBack() {
        func status(_ old: String, _ isUnderWay: Bool) -> String { PressUnderWay.status(old, "In progress", isUnderWay: isUnderWay) }
        XCTAssertEqual(status("", true), "In progress")
        XCTAssertEqual(status("In progress", true), "In progress")
        XCTAssertEqual(status("In progress", false), "")
        XCTAssertEqual(status("Selected", true), "Selected, In progress")
        XCTAssertEqual(status("Selected, In progress", true), "Selected, In progress")
        XCTAssertEqual(status("Selected, In progress", false), "Selected")
        XCTAssertEqual(status("Selected", false), "Selected")
    }

    func testAnOldErrorThatLoadsLateSaysNothing() {
        var speech = ConversationSpeech()
        XCTAssertEqual(speech.words(for: moment(nil)), [])
        XCTAssertEqual(speech.words(for: moment(.failed, outcome: failure("No room"))), [])
    }

    func testAnErrorIsToldInsteadOfTheEndAndOnlyOnceWhenTheTaskShowsItToo() {
        var speech = ConversationSpeech()
        _ = speech.words(for: moment(.running))
        let words = speech.words(for: moment(.completed, outcome: failure("No room")))
        XCTAssertEqual(words.count, 1)
        XCTAssertTrue(words.first?.hasSuffix("No room") == true)
        XCTAssertEqual(speech.words(for: moment(.completed, outcome: failure("No room"), notice: "No room")), [])
        XCTAssertEqual(speech.words(for: moment(.running)), [])
        XCTAssertEqual(speech.words(for: moment(.failed, outcome: failure("No room"))).count, 1)
    }

    func testAnErrorThatWentAndCameBackIsToldAgain() {
        var speech = ConversationSpeech()
        _ = speech.words(for: moment(.completed))
        XCTAssertEqual(speech.words(for: moment(.completed, notice: "No room")).count, 1)
        XCTAssertEqual(speech.words(for: moment(.completed, notice: "No room")), [])
        XCTAssertEqual(speech.words(for: moment(.completed)), [])
        XCTAssertEqual(speech.words(for: moment(.completed, notice: "No room")).count, 1)
    }

    func testAWaitingRequestIsToldOnceWithItsTitle() {
        var speech = ConversationSpeech()
        _ = speech.words(for: moment(.running))
        let expected = ["\(L10n.string("Approval required")), Run a command"]
        XCTAssertEqual(speech.words(for: moment(.running, request: request("a"))), expected)
        XCTAssertEqual(speech.words(for: moment(.running, request: request("a"))), [])
        XCTAssertEqual(speech.words(for: moment(.running, request: request("b"))), expected)
        XCTAssertEqual(speech.words(for: moment(.running, request: request("c", .allowed))), [])
        XCTAssertEqual(speech.words(for: moment(.running)), [])
    }

    func testARowReachedByKeysShowsItsCardWithoutThePointer() {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "A long title")
        let content = SidebarHoverCardContent(session: session, projectName: nil, status: nil, isScheduledRun: false,
                                              cpuPercent: nil, pullRequest: nil)
        let state = SidebarHoverCardState(pointerLocation: { .zero })
        state.sidebarScrolled()
        state.rowHovered(content, frame: .zero, atEnd: true)
        XCTAssertNil(state.card)
        state.rowFocused(content, frame: .zero)
        XCTAssertEqual(state.card?.content.taskID, session.id)
        state.dismiss()
        state.rowFocused(content, frame: .zero)
        XCTAssertNil(state.card)
        state.rowLeft(session.id)
        state.rowFocused(content, frame: .zero)
        XCTAssertNotNil(state.card)
    }

    func testACardFollowsItsOwnRow() {
        func content(_ title: String) -> SidebarHoverCardContent {
            let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                        runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: title)
            return SidebarHoverCardContent(session: session, projectName: nil, status: nil, isScheduledRun: false,
                                           cpuPercent: nil, pullRequest: nil)
        }
        let row = CGRect(x: 4, y: 100, width: 240, height: 30), moved = row.offsetBy(dx: 0, dy: 31)
        XCTAssertTrue(SidebarHoverCard.hasMoved(from: row, to: moved))
        XCTAssertFalse(SidebarHoverCard.hasMoved(from: row, to: row.offsetBy(dx: 0, dy: 0.2)))
        XCTAssertFalse(SidebarHoverCard.hasMoved(from: row, to: .zero))
        let state = SidebarHoverCardState(pointerLocation: { .zero }), shown = content("Shown")
        state.rowFocused(shown, frame: row)
        state.rowMoved(content("Other").taskID, to: moved)
        XCTAssertEqual(state.card?.rowFrame, row)
        state.rowMoved(shown.taskID, to: moved)
        XCTAssertEqual(state.card?.rowFrame, moved)
    }

    func testTheTerminalReadsOnlyWhatCameAfterEnter() {
        var speech = TerminalSpeech()
        XCTAssertNil(speech.rows(upTo: 5, isBlank: false))
        speech.entered(at: 5)
        XCTAssertNil(speech.rows(upTo: 5, isBlank: false))
        XCTAssertEqual(speech.rows(upTo: 6, isBlank: true), 6...6)
        XCTAssertEqual(speech.rows(upTo: 9, isBlank: false), 6...9)
        XCTAssertNil(speech.rows(upTo: 9, isBlank: false))
        XCTAssertEqual(speech.rows(upTo: 11, isBlank: false), 10...11)
        XCTAssertEqual(speech.rows(upTo: 200, isBlank: false)?.count, TerminalSpeech.longest)
        XCTAssertEqual(speech.rows(upTo: 150, isBlank: false), 150...150)
        speech.stop()
        XCTAssertFalse(speech.isFollowing)
        XCTAssertEqual(TerminalSpeech.words("one  \r\n\r\n  two\r\n"), "one\ntwo")
    }
}
