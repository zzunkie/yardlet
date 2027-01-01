import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsHarnessSwitchTests: XCTestCase {
    func testAReaderKeepsTheirPlaceWhenAnotherAITakesOver() {
        let before = TranscriptReadingPosition(), after = TranscriptReadingPosition()
        let place = TranscriptReadingBookmark(anchorID: "turn", fraction: 0.25, followsLatest: false)
        before.bookmark = place
        after.bookmark = TranscriptReadingBookmark(anchorID: "old", fraction: 0.5, followsLatest: false)
        after.goOn(from: before)
        XCTAssertEqual(after.bookmark, place)
        XCTAssertEqual(before.bookmark, TranscriptReadingBookmark())
    }

    private func handoff(_ stage: HarnessHandoffState.Stage, carry: HarnessSwitchCarry? = nil) -> HarnessHandoffState {
        HarnessHandoffState(stage: stage, origin: .claudeCode, target: .codex, carry: carry)
    }

    private var carry: HarnessSwitchCarry {
        HarnessSwitchCarry(mode: .full, origin: .claudeCode, target: .codex, isReturn: false, returningAfter: nil,
                           changedFiles: [], imagePaths: [])
    }

    func testEachStageHasItsOwnPartAboveTheMessageBox() {
        typealias Piece = DesignSwitchHeader.Piece
        XCTAssertNil(Piece(handoff(.none)))
        XCTAssertNil(Piece(handoff(.sending)))
        let planned = handoff(.planned), prepared = handoff(.prepared, carry: carry)
        XCTAssertEqual(Piece(planned), .bar(words: planned.pickerNote ?? "", summary: nil, isPlanned: true))
        XCTAssertEqual(Piece(prepared), .bar(words: prepared.barTitle, summary: prepared.barSummary, isPlanned: false))
        XCTAssertNotNil(prepared.barSummary)
        for stage in [HarnessHandoffState.Stage.uncertain, .deliveredWithoutReply] {
            let asking = handoff(stage)
            XCTAssertEqual(Piece(asking), .card(title: asking.deliveryTitle, stay: L10n.format("Stay with %@", "Codex"),
                                                goBack: L10n.format("Go back to %@", "Claude Code")))
        }
    }

    func testAPlanStartsOnlyOnceTheTaskRests() {
        func state(_ stage: HarnessHandoffState.Stage, isIdle: Bool) -> TaskHarnessSwitch.State {
            .init(handoff: handoff(stage), choices: [], isIdle: isIdle)
        }
        XCTAssertTrue(state(.planned, isIdle: true).startsPlan)
        XCTAssertFalse(state(.planned, isIdle: false).startsPlan)
        XCTAssertFalse(state(.prepared, isIdle: true).startsPlan)
    }

    private func source(_ switching: DesignPickerSwitch?, isNewTask: Bool = false) -> DesignModelPickerSource {
        var source = DesignModelPickerSource(isNewTask: isNewTask)
        source.switching = { switching }
        return source
    }

    func testThePickerOfATaskListsTheAIsOnlyWhereItCanSwitch() throws {
        let slot = ComposerModelSlot(menu: ComposerModelMenu(canChoose: false), apply: .providerOption)
        let choices = [HarnessSwitchChoice.make(harness: .claudeCode, metrics: [], needsLogin: false, isNow: true, isCurrent: false),
                       HarnessSwitchChoice.make(harness: .codex, metrics: [], needsLogin: false, isNow: false, isCurrent: true),
                       HarnessSwitchChoice.make(harness: .pi, metrics: [], needsLogin: true, isNow: false, isCurrent: false)]
        let switching = DesignPickerSwitch(choices: choices, handoff: handoff(.prepared, carry: carry))
        let layout = source(switching).layout(of: slot, harness: .codex, isLoading: false, recents: [])
        XCTAssertEqual(layout.harnesses.map(\.harness), [.claudeCode, .codex, .pi])
        XCTAssertEqual(layout.harnesses.map(\.isSelected), [false, true, false])
        XCTAssertEqual(layout.harnesses.map(\.isNow), [true, false, false])
        XCTAssertEqual(layout.harnesses.map { $0.note != nil }, [false, false, true])
        XCTAssertEqual(layout.area, .unavailable)
        XCTAssertEqual(switching.note?.harness, .codex)
        XCTAssertTrue(switching.choices.blocks(.pi))
        XCTAssertFalse(switching.choices.blocks(.claudeCode))
        XCTAssertFalse(source(nil).layout(of: slot, harness: .codex, isLoading: false, recents: []).showsHarnesses)
        let new = source(switching, isNewTask: true).layout(of: slot, harness: .codex, isLoading: false, recents: [])
        XCTAssertFalse(new.showsHarnesses, "a new task lists its own")
    }

    func testTheNoteUnderThePickerTakesItsRoomFromTheLists() {
        let room = WindowsDesignPickerRoom(window: CGSize(width: 1400, height: 520), chip: 440...468, scale: 1, text: 1,
                                           hasHarnesses: true)
        XCTAssertEqual(room.middle(hasRecents: true, hasFoot: true) - room.middle(hasRecents: true, hasFoot: true, note: 37), 37)
        XCTAssertEqual(room.whole(hasFoot: true) - room.whole(hasFoot: true, note: 37), 37)
    }

    func testALongRecordIsCutIntoPiecesWithoutLosingAWord() {
        let line = "한 줄의 기록 " + String(repeating: "word ", count: 30)
        let text = (0..<400).map { "\($0) \(line)" }.joined(separator: "\n")
        let pieces = HandoffPieces.cut(text)
        XCTAssertGreaterThan(pieces.count, 10)
        XCTAssertEqual(pieces.joined(separator: "\n"), text)
        XCTAssertLessThanOrEqual(pieces.map(\.count).max() ?? 0, 2 * HandoffPieces.length)
        let single = String(repeating: "가나다 ", count: 5_000)
        XCTAssertEqual(HandoffPieces.cut(single).joined(), single)
        XCTAssertEqual(HandoffPieces.cut(String(repeating: "x", count: 7_000)).map(\.count), [3_000, 3_000, 1_000])
        XCTAssertEqual(HandoffPieces.cut("short\n"), ["short\n"])
        XCTAssertEqual(HandoffPieces.cut(""), [])
    }

    func testTheRecordIsAsHighAsOnTheMacWhereTheWindowHasRoom() {
        XCTAssertEqual(DesignHandoffDialog.textHeight(window: 900, ratio: 1), 300)
        XCTAssertEqual(DesignHandoffDialog.textHeight(window: 500, ratio: 1), 180)
        XCTAssertEqual(DesignHandoffDialog.textHeight(window: 300, ratio: 1), 120)
        XCTAssertEqual(DesignHandoffDialog.textHeight(window: 1600, ratio: 2), 600)
    }

    func testKoreanPutsTheRightEndingBehindAnAIsName() {
        XCTAssertEqual(KoreanParticles.fitted("%@(으)로 이어 가기", ["Codex"]), "%@로 이어 가기")
        XCTAssertEqual(KoreanParticles.fitted("%@(으)로 이어 가기", ["Claude Code"]), "%@로 이어 가기")
        XCTAssertEqual(KoreanParticles.fitted("%@(으)로 이어 가기", ["Grok Build"]), "%@로 이어 가기")
    }

    func testEveryAIThatTookOverIsMarkedBeforeItsFirstTurn() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let marks = [HarnessSwitchMark(id: "a", harness: .codex, isReturn: false, startedAt: start + 60, handoff: "x"),
                     HarnessSwitchMark(id: "b", harness: .claudeCode, isReturn: true, startedAt: start + 120, handoff: nil)]
        let turns: [(id: String, startedAt: Date?)] = [("one", start), ("two", start + 61), ("three", nil), ("four", start + 130)]
        let placed = HarnessSwitchMark.placements(marks, turns: turns)
        XCTAssertEqual(placed.mapValues(\.id), ["two": "a", "four": "b"])
    }
}
