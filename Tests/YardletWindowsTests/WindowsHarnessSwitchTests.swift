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
        let asking = handoff(.uncertain)
        XCTAssertEqual(Piece(asking), .card(title: asking.deliveryTitle, stay: L10n.format("Stay with %@", "Codex"),
                                            goBack: L10n.format("Go back to %@", "Claude Code")))
        XCTAssertNil(Piece(handoff(.deliveredWithoutReply)), "a message that arrived has no way back")
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var taken: Date { start + 100 }

    private func chain(_ first: HarnessKind, then second: HarnessKind) -> TaskSessionChain {
        func entry(_ harness: HarnessKind, _ order: Int, from begin: Date, to end: Date?) -> TaskSessionEntry {
            let storage = TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"),
                                              workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory))
            return TaskSessionEntry(id: UUID(), harness: harness, device: TaskSessionChain.thisDevice, providerSessionID: "s",
                                    storage: storage, order: order, providerOptions: [:],
                                    ranges: [TaskHandoffRange(start: .start, end: nil, startedAt: begin, endedAt: end)],
                                    createdAt: begin, lastUsedAt: end ?? begin)
        }
        let entries = [entry(first, 0, from: start, to: taken), entry(second, 1, from: taken, to: nil)]
        return TaskSessionChain(entries: entries, activeEntryID: entries[1].id, pending: nil)
    }

    private func asked(_ text: String, at date: Date) -> TranscriptEntry {
        TranscriptEntry(createdAt: date, content: .user(text: text, images: []))
    }

    private func turns(_ dates: [Date?], of harness: HarnessKind) -> [ConversationTurn] {
        let entries = dates.indices.map { asked("\(harness.rawValue) \($0)", at: start + Double($0)) }
        var turns = ConversationProjectionCache().transcript(TranscriptTurns(entries), harness: harness, status: .ready,
                                                             latestTurnIsComplete: true).turns
        for (index, date) in dates.enumerated() { turns[index].timing.startedAt = date }
        return turns
    }

    func testATurnWithoutATimeKeepsItsPlaceInItsOwnConversation() {
        let claude = turns([start + 1, nil, start + 30], of: .claudeCode), codex = turns([nil, start + 20, nil], of: .codex)
        let merged = ChainedConversation.mergedTurns(claude, into: codex).map(\.id)
        XCTAssertEqual(merged, [claude[0], claude[1], codex[0], codex[1], claude[2], codex[2]].map(\.id))
        XCTAssertEqual(ChainedConversation.mergedTurns([], into: codex).map(\.id), codex.map(\.id))
        XCTAssertEqual(ChainedConversation.mergedTurns(claude, into: []).map(\.id), claude.map(\.id))
    }

    func testOlderWordsOfAnotherAIWaitForTheOlderTurnsOfTheirTime() {
        let claude = turns([start + 1, start + 30], of: .claudeCode), codex = turns([start + 20, start + 40], of: .codex)
        XCTAssertEqual(ChainedConversation.mergedTurns(claude, into: codex, hasEarlier: true).map(\.id),
                       [codex[0], claude[1], codex[1]].map(\.id))
        XCTAssertEqual(ChainedConversation.mergedTurns(claude, into: codex, hasEarlier: false).count, 4)
    }

    func testTheLimitCardLeavesWithTheTurnItBelongsTo() throws {
        func others(_ entry: TranscriptEntry, in chain: TaskSessionChain) throws -> ChainedConversationTurns {
            try XCTUnwrap(ChainedConversationTurns.others(of: TranscriptTurns([entry]), chain: chain))
        }
        let later = try others(asked("Later", at: taken + 5), in: chain(.codex, then: .claudeCode))
        let earlier = try others(asked("Earlier", at: start + 5), in: chain(.claudeCode, then: .codex))
        for (others, codex, keepsCard) in [(later, start + 1, false), (earlier, taken + 1, true)] {
            var shown = ConversationProjectionCache().transcript(TranscriptTurns([asked("Codex", at: codex)]), harness: .codex,
                                                                 status: .ready, latestTurnIsComplete: true)
            let card = UUID()
            shown.limitCardEntryID = card
            shown.join(others, by: ConversationProjectionCache())
            XCTAssertEqual(shown.turns.count, 2)
            XCTAssertEqual(shown.limitCardEntryID, keepsCard ? card : nil)
        }
    }

    private func archived(_ harness: HarnessKind, chain: TaskSessionChain?) -> ArchivedTaskReading {
        var session = SessionRecord(harness: harness, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Task", providerSessionID: "s")
        session.sessionChain = chain
        return ArchivedTaskReading(record: ArchivedSessionRecord(session: session, archivedAt: nil, isProviderArchived: false))
    }

    func testAnArchivedTaskShowsTheWordsOfEveryAI() {
        let codex = asked("Codex", at: start + 1), claude = asked("Claude", at: taken + 1), newer = asked("Newer", at: taken + 9)
        let reading = archived(.claudeCode, chain: chain(.codex, then: .claudeCode))
        reading.keep([codex, claude])
        XCTAssertEqual(reading.transcript.entries, [codex, claude])
        reading.show([claude, newer])
        XCTAssertEqual(reading.transcript.entries, [codex, claude, newer])
        reading.finishReading()
        XCTAssertEqual(reading.outcome, .shown)

        let undated = archived(.pi, chain: chain(.codex, then: .pi))
        undated.keep([codex, claude])
        undated.show([asked("Replayed", at: TranscriptEntry.unrecordedTime)])
        XCTAssertEqual(undated.transcript.entries, [codex, claude], "a history without times has no place among the others")
    }

    func testAnArchivedTaskWhoseLastAIKeptNothingStillShowsWhatWasSaid() {
        let codex = asked("Codex", at: start + 1)
        let reading = archived(.openCode, chain: chain(.codex, then: .openCode))
        XCTAssertEqual(reading.outcome, .reading)
        reading.keep([codex])
        reading.finishReading()
        XCTAssertEqual(reading.outcome, .shown)
        XCTAssertEqual(reading.transcript.entries, [codex])

        var unused = chain(.codex, then: .openCode)
        unused.entries[1].ranges = []
        let left = asked("Left out of the saved words", at: start + 0.5), moved = archived(.openCode, chain: unused)
        moved.keep([codex], archived: [left])
        XCTAssertEqual(moved.transcript.entries, [left, codex], "an AI that never answered hides nobody's words")

        let plain = archived(.claudeCode, chain: nil)
        plain.keep([codex])
        XCTAssertTrue(plain.transcript.entries.isEmpty, "only a task that changed its AI needs the saved words")
        plain.finishReading()
        XCTAssertEqual(plain.outcome, .unavailable)
    }

    func testTheWordsOfBothAIsStandInTheOrderTheyWereSaid() throws {
        let chain = chain(.claudeCode, then: .codex)
        let entries = [start + 1, taken + 2].map { asked("Asked", at: $0) }
        let others = try XCTUnwrap(ChainedConversationTurns.others(of: TranscriptTurns(entries), chain: chain))
        XCTAssertEqual(others.harness, .claudeCode)
        let cache = ConversationProjectionCache()
        var shown = cache.transcript(TranscriptTurns([entries[1]]), harness: .codex, status: .ready,
                                     latestTurnIsComplete: true)
        let own = shown.turns.map(\.id)
        shown.join(others, by: ConversationProjectionCache())
        XCTAssertEqual(shown.turns.count, 2)
        XCTAssertEqual(shown.turns.last?.id, own.last)
        XCTAssertEqual(shown.turns.first?.actions, ConversationTurnActions(), "nothing of the other AI's turn can be done here")
        shown.join(nil, by: cache)
        XCTAssertEqual(shown.turns.count, 2)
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
        let marks = [HarnessSwitchMark(id: "a", harness: .codex, isReturn: false, startedAt: start + 60, handoff: "x"),
                     HarnessSwitchMark(id: "b", harness: .claudeCode, isReturn: true, startedAt: start + 120, handoff: nil)]
        let turns: [(id: String, startedAt: Date?, isCodex: Bool)] = [
            ("one", start, false), ("two", start + 61, true), ("three", nil, true), ("four", start + 130, false)
        ]
        let placed = HarnessSwitchMark.placements(marks, turns: turns)
        XCTAssertEqual(placed.mapValues(\.id), ["two": "a", "four": "b"])
    }
}
