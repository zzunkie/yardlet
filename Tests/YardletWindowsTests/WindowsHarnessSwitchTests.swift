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

    private func handoff(_ stage: HarnessHandoffState.Stage, carry: HarnessHandoffCarry? = nil) -> HarnessHandoffState {
        HarnessHandoffState(stage: stage, origin: .claudeCode, target: .codex, carry: carry)
    }

    private var carry: HarnessHandoffCarry {
        HarnessHandoffCarry(mode: .full)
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
        chain([(first, "s", start), (second, "s", taken)])
    }

    private func chain(_ parts: [(harness: HarnessKind, session: String, from: Date)]) -> TaskSessionChain {
        let storage = TaskStorageLocation(scope: .native, connection: nil,
                                          runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"),
                                          workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory))
        let entries = parts.enumerated().map { order, part in
            let end = order + 1 < parts.count ? parts[order + 1].from : nil
            return TaskSessionEntry(id: UUID(), harness: part.harness, device: TaskSessionChain.thisDevice,
                                    providerSessionID: part.session, storage: storage, order: order, providerOptions: [:],
                                    ranges: [TaskHandoffRange(start: .start, end: nil, startedAt: part.from, endedAt: end)],
                                    createdAt: part.from, lastUsedAt: end ?? part.from)
        }
        return TaskSessionChain(entries: entries, activeEntryID: entries[entries.count - 1].id, pending: nil)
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

    func testATurnCodexDatesToTheSecondStaysBehindTheAIItTookOverFrom() {
        let claude = turns([start + 1, start + 60.2], of: .claudeCode), codex = turns([start + 60, start + 90], of: .codex)
        let whole = [claude[0], claude[1], codex[0], codex[1]].map(\.id)
        XCTAssertEqual(ChainedConversation.mergedTurns(claude, into: codex, codexStarts: [start + 60.4]).map(\.id), whole)
        let mark = HarnessSwitchMark(id: "a", harness: .codex, isReturn: false, startedAt: start + 60.4, handoff: nil)
        for before in [60, 60.2] {
            let placed = HarnessSwitchMark.placements([mark], turns: [("claude", start + before, false), ("codex", start + 60, true)])
            XCTAssertEqual(placed.keys.sorted(), ["codex"])
        }
        let range = TaskHandoffRange(start: .start, end: nil, startedAt: start + 60.4, endedAt: nil)
        let said = ChainedConversation.snapshot(codex: [asked("Codex", at: start + 60)],
                                                keeping: [asked("Claude", at: start + 60.2)], codexRanges: [range])
        XCTAssertEqual(said.map(\.createdAt), [start + 60.2, start + 60.4])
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

    func testAReaderOfTheTaskGetsTheTurnsOfEveryAIInOrder() throws {
        let chain = chain([(.claudeCode, "c", start), (.codex, "t", taken), (.claudeCode, "c", taken + 100), (.codex, "t", taken + 200)])
        func turn(_ id: String, at date: Date) -> JSONValue {
            .object(["id": .string(id), "status": .string("completed"), "startedAt": .integer(Int64(date.timeIntervalSince1970)),
                     "items": .array([.object(["id": .string("asked-\(id)"), "type": .string("userMessage"), "content": .array([
                        .object(["type": .string("text"), "text": .string("Asked \(id)")])])])])])
        }
        let state = CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string("t"), "turns": .array([turn("one", at: taken + 10), turn("two", at: taken + 210)])])))
        let thread = try XCTUnwrap(state.thread)
        let said = [asked("Before", at: start + 1), asked("Between", at: taken + 110)]
        let others = try XCTUnwrap(ChainedConversationTurns.others(of: TranscriptTurns(said), chain: chain, codex: state))
        let inputs = CodexConversationProjection.turnInputs(state, thread: thread, workspaceURL: URL(filePath: "C:/Work"),
                                                            historySelection: nil)
        let whole = [said[0].id.uuidString, "one", said[1].id.uuidString, "two"]
        var offered: [String] = []
        let all = ChainedConversation.turns(of: others, beside: inputs, hasEarlier: false) { ids in
            offered = ids
            return ids.indices
        }
        XCTAssertEqual(offered, whole)
        XCTAssertEqual(all.map(\.id), whole)
        XCTAssertTrue(all.allSatisfy { !$0.prompt.isEmpty })
        XCTAssertEqual([all[0], all[2]].map(\.actions), Array(repeating: ConversationTurnActions(), count: 2))
        let last = ChainedConversation.turns(of: others, beside: inputs, hasEarlier: false) { $0.indices.suffix(1) }
        XCTAssertEqual(last.map(\.id), whole)
        XCTAssertEqual(last.map(\.prompt.isEmpty), [true, true, true, false], "only what is read is made")
        XCTAssertEqual(last[3], all[3])
        XCTAssertEqual(ChainedConversation.turns(of: others, beside: inputs, hasEarlier: true) { $0.indices }.map(\.id),
                       Array(whole.dropFirst()), "what is older than the loaded turns waits for them")
    }

    func testAUsageLimitFromBeforeTheChangeIsNotTheNextAIs() {
        let moved = chain(.claudeCode, then: .codex)
        XCTAssertFalse(moved.isSinceLastSwitch(taken - 1))
        XCTAssertTrue(moved.isSinceLastSwitch(taken + 1))
        XCTAssertTrue(chain([(.claudeCode, "c", taken)]).isSinceLastSwitch(start), "a task of one AI has no change")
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

    func testWordsOfAnEarlierSessionOfTheSameAIAreKept() throws {
        let first = asked("First", at: start + 1), codex = asked("Codex", at: taken + 1)
        let again = asked("Again", at: taken + 101)
        let twice = chain([(.claudeCode, "gone", start), (.codex, "s", taken), (.claudeCode, "s", taken + 100)])
        let reading = archived(.claudeCode, chain: twice)
        reading.keep([first, codex, again])
        reading.show([again])
        XCTAssertEqual(reading.transcript.entries, [first, codex, again])

        let threads = chain([(.codex, "old", start), (.claudeCode, "c", taken), (.codex, "new", taken + 100)])
        let words = TranscriptTurns([first, codex, again])
        func others(beside thread: String?) throws -> [TranscriptEntry] {
            let codex = thread.map { CodexTaskState(thread: CodexTaskDecoder().thread(from: .object(["id": .string($0)]))) }
            return try XCTUnwrap(ChainedConversationTurns.others(of: words, chain: threads, codex: codex)).turns.entries
        }
        XCTAssertEqual(try others(beside: "new"), [first, codex])
        XCTAssertEqual(try others(beside: nil), [first, codex])
        XCTAssertEqual(try others(beside: "old"), [codex, again], "the thread that is shown brings its own words")
    }

    func testOlderWordsComeFromTheArchiveOfEverySessionThatIsNotShown() {
        var twice = chain([(.claudeCode, "gone", start), (.codex, "s", taken), (.claudeCode, "s", taken + 100)])
        for (index, ends) in [Int64(2), 4].enumerated() {
            twice.entries[index].ranges[0].end = TaskArchiveBoundary(sequence: ends, itemKey: nil)
            twice.entries[index + 1].ranges[0].start = TaskArchiveBoundary(sequence: ends, itemKey: nil)
        }
        let said = (0..<6).map { asked("Said \($0)", at: $0 < 4 ? start + Double($0) * 60 : taken + 100 + Double($0)) }
        let task = UUID()
        let items = said.enumerated().map { index, entry in
            ConversationArchiveItem(sequence: Int64(index + 1), taskID: task, itemKey: entry.id.uuidString, version: 1,
                                    orderKey: Double(index), position: index, kind: .userMessage, timestamp: entry.createdAt,
                                    isFinal: true, payload: ConversationArchivePayload(text: "Said \(index)"))
        }
        let others = ChainedConversation.archivedRanges(in: twice, otherThan: .claudeCode, session: "s")
        let archived = ChainedConversation.archivedEntries(items, in: others)
        XCTAssertEqual(archived.map(\.id), said[..<4].map(\.id), "also the words of the first session that is gone")
        let reading = self.archived(.claudeCode, chain: twice)
        reading.keep(Array(said[3...]), archived: archived)
        XCTAssertEqual(reading.transcript.entries.map(\.id), said.map(\.id))
        reading.show(Array(said[4...]))
        XCTAssertEqual(reading.transcript.entries.map(\.id), said.map(\.id))

        let all = ChainedConversation.archivedEntries(items, in: ChainedConversation.archivedRanges(in: twice, otherThan: nil))
        let unread = self.archived(.claudeCode, chain: twice)
        unread.keep([said[5]], archived: archived, own: all)
        XCTAssertEqual(unread.transcript.entries.map(\.id), said.map(\.id), "its own older words, when its history is gone")
        unread.show(Array(said[4...]))
        XCTAssertEqual(unread.transcript.entries.map(\.id), said.map(\.id), "nothing twice once its history is read")
    }

    func testAnEditFromBeforeTheLoadedPartOfCodexsThreadWaitsForIt() throws {
        func edited(_ id: String, at date: Date) -> TranscriptEntry {
            TranscriptEntry(createdAt: date, content: .activity(
                HarnessActivity(id: id, kind: "file_change", title: "Edit"), state: .completed))
        }
        let said = [asked("Early", at: start + 1), edited("early", at: start + 90), asked("Late", at: start + 200),
                    edited("late", at: start + 201)]
        func thread(_ cursor: String?, from date: Date?) throws -> CodexThreadState {
            let first = date.map { ["startedAt": JSONValue.integer(Int64($0.timeIntervalSince1970))] } ?? [:]
            var thread = try XCTUnwrap(CodexTaskDecoder().thread(from: .object([
                "id": .string("t"),
                "turns": .array([.object(["id": .string("one"), "status": .string("completed")].merging(first) { $1 })])
            ])))
            thread.turnsNextCursor = cursor
            return thread
        }
        let part = try thread("more", from: start + 60)
        let whole = try thread(nil, from: start + 60), undated = try thread("more", from: nil)
        XCTAssertTrue(ChainedConversation.isOlder("early", in: said, than: part), "its turn began before the loaded part")
        XCTAssertFalse(ChainedConversation.isOlder("late", in: said, than: part))
        XCTAssertFalse(ChainedConversation.isOlder("codex", in: said, than: part))
        XCTAssertFalse(ChainedConversation.isOlder("early", in: said, than: whole), "all is loaded")
        XCTAssertFalse(ChainedConversation.isOlder("early", in: said, than: undated))
    }

    func testAPictureFromTheArchiveKeepsItsPlaceOnThisPC() throws {
        func image(_ location: String) -> URL? {
            let item = ConversationArchiveItem(
                sequence: 1, taskID: UUID(), itemKey: "k", version: 1, orderKey: 1, position: 1, kind: .userMessage,
                timestamp: start, isFinal: true,
                payload: ConversationArchivePayload(text: "Look", attachments: [ConversationArchiveAttachment(location: location)]))
            guard case let .user(_, images)? = ChainedConversation.entry(from: item)?.content else { return nil }
            return images?.first?.url
        }
        XCTAssertEqual(image("/C:/work/shot.png")?.nativePath, "C:\\work\\shot.png")
        XCTAssertEqual(image("C:\\work\\shot.png")?.nativePath, "C:\\work\\shot.png")
        XCTAssertNil(image("https://example.com/shot.png"))
    }

    func testWordsFromBeforeAnImportBelongToTheAITheyCameFrom() {
        let before = asked("Before", at: start - 9_000), codex = asked("Codex", at: taken + 1)
        var back = chain(.claudeCode, then: .codex)
        back.entries[0].ranges.append(TaskHandoffRange(start: .start, end: nil, startedAt: taken + 100, endedAt: nil))
        back.activeEntryID = back.entries[0].id
        let reading = archived(.claudeCode, chain: back)
        reading.keep([before, codex])
        reading.show([before])
        XCTAssertEqual(reading.transcript.entries, [before, codex])
    }

    func testAnswersWithoutATimeStayBehindTheirQuestion() {
        func answer(_ text: String, at date: Date) -> TranscriptEntry {
            TranscriptEntry(createdAt: date, content: .assistant(text: text, isStreaming: false))
        }
        let unrecorded = TranscriptEntry.unrecordedTime
        let codex = [asked("Codex", at: start + 1), answer("Working", at: unrecorded), answer("Done", at: start + 9)]
        let claude = asked("Claude", at: taken + 1)
        let reading = archived(.claudeCode, chain: chain(.codex, then: .claudeCode))
        reading.keep(codex + [claude])
        reading.show([claude])
        XCTAssertEqual(reading.transcript.entries, codex + [claude])
        XCTAssertEqual(ChainedConversation.merged([claude], codex), codex + [claude])
        XCTAssertEqual(ChainedConversation.placedTimes([codex[1], codex[0]]), [start + 1, start + 1])
    }

    func testAnAnswerThatEndsInTheSecondOfTheChangeIsKept() {
        let last = asked("Last of Codex", at: taken + 0.2), claude = asked("Claude", at: taken + 2)
        let reading = archived(.claudeCode, chain: chain([(.codex, "s", start), (.claudeCode, "s", taken + 0.6)]))
        reading.keep([last, claude])
        reading.show([claude])
        XCTAssertEqual(reading.transcript.entries, [last, claude])
        let ranges = [TaskHandoffRange(start: .start, end: nil, startedAt: taken + 0.6, endedAt: nil)]
        XCTAssertTrue(ChainedConversation.isCodexTime(taken, in: ranges), "Codex tells its turns by whole seconds")
        XCTAssertFalse(ChainedConversation.isCodexTime(taken + 0.2, in: ranges))
    }

    func testTurnsOlderThanTheLoadedPartAreNotAddedAtTheEnd() {
        let file = (0..<6).map { asked("Asked \($0)", at: start + Double($0)) }
        let own = asked("Asked 5", at: start + 5)
        XCTAssertEqual(NativeAppTurnReading.addedTurns(native: file, shown: [file[3], file[4], own], archivedRequests: 3), [])
        XCTAssertEqual(NativeAppTurnReading.addedTurns(native: file, shown: [file[3], file[4]], archivedRequests: 2), [file[5]])
        XCTAssertEqual(NativeAppTurnReading.addedTurns(native: file, shown: [own], archivedRequests: 5), [file[5]])
    }

    func testATaskThatComesBackIsReadAgain() {
        let table = TranscriptBuilderTable(), id = UUID(), shown = UUID()
        table[shown] = TranscriptBuilder(entries: [asked("Shown", at: start)])
        table.expectAgain(id)
        table.expectAgain(shown)
        XCTAssertTrue(table.isUnread(id))
        XCTAssertFalse(table.isUnread(shown))
        table.fill(id, with: TranscriptBuilder(entries: [asked("Saved", at: start)]))
        XCTAssertEqual(table[id]?.entries.count, 1)
        table.expectAgain(id)
        XCTAssertFalse(table.isUnread(id))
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

    func testTheRecordIsShownBySectionsWithWhoSaidWhat() {
        typealias Line = HandoffPieces.Line
        func title(_ kind: ContextBundleSectionKind) -> String { "## \(kind.defaultTitle)" }
        let text = [title(.initialRequest), "Fix the door", "", title(.recentConversation), "**User:**", "Now the window", "",
                    "**Assistant:**", "Both **work**."].joined(separator: "\n")
        XCTAssertEqual(HandoffPieces.lines(of: HandoffRecord(text)), [
            Line(part: .title, text: L10n.string("First request")),
            Line(part: .text(.words), text: "Fix the door", gap: 10),
            Line(part: .title, text: L10n.string("Recent conversation"), gap: 20),
            Line(part: .speaker, text: L10n.string("You"), gap: 10),
            Line(part: .text(.words), text: "Now the window", gap: 3),
            Line(part: .speaker, text: L10n.string("AI"), gap: 10),
            Line(part: .text(.reply), text: "Both **work**.", gap: 3),
        ])
        XCTAssertEqual(HandoffPieces.lines(of: HandoffRecord("")), [])
        let long = (0..<200).map { "line \($0) of a long message" }.joined(separator: "\n")
        let pieces = HandoffPieces.lines(of: HandoffRecord([title(.initialRequest), long].joined(separator: "\n"))).dropFirst()
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertEqual(pieces.map(\.text).joined(separator: "\n"), long)
        XCTAssertEqual(pieces.map(\.gap), [10] + Array(repeating: 0, count: pieces.count - 1))
    }

    func testWhatOnlyTheHostCanMendIsARowThatIsOffWithItsReason() {
        typealias Choice = RemoteHarnessSwitchChoice
        let sent = [Choice(harness: "claude-code", harnessName: "Claude Code", current: true),
                    Choice(harness: "codex", harnessName: "Codex", blocker: RemoteHarnessSwitchBlocker.signIn),
                    Choice(harness: "pi", harnessName: "Pi", blocker: RemoteHarnessSwitchBlocker.notInstalled),
                    Choice(harness: "opencode", harnessName: "OpenCode", blocker: RemoteHarnessSwitchBlocker.notInstalled)]
        let choices = HarnessSwitchChoice.remote(sent, host: "Mac Studio", here: [.pi])
        XCTAssertEqual(choices.map(\.harness), [.claudeCode, .codex, .pi])
        var switching = DesignPickerSwitch(choices: choices, handoff: handoff(.none))
        let slot = ComposerModelSlot(menu: ComposerModelMenu(canChoose: false), apply: .providerOption)
        func rows() -> [ModelPickerLayout.HarnessRow] {
            source(switching).layout(of: slot, harness: .claudeCode, isLoading: false, recents: []).harnesses
        }
        XCTAssertEqual(rows().map(\.isEnabled), [true, false, false])
        XCTAssertEqual(rows().map(\.note), [nil, L10n.string("Sign in needed"), L10n.format("Not on %@", "Mac Studio")])
        switching.fix = { _ in }
        XCTAssertEqual(rows().map(\.isEnabled), [true, true, true], "this computer opens its accounts for it")
    }

    func testAChangeOfAIIsToldOnceWhereverItWasMade() {
        let none = handoff(.none), planned = handoff(.planned), prepared = handoff(.prepared, carry: carry)
        XCTAssertEqual(DesignSwitchHeader.news(planned, after: none).words, planned.pickerNote)
        XCTAssertEqual(DesignSwitchHeader.news(prepared, after: planned).words, prepared.pickerNote)
        XCTAssertNil(DesignSwitchHeader.news(prepared, after: prepared).words)
        XCTAssertNil(DesignSwitchHeader.news(none, after: prepared).words)
        XCTAssertEqual(DesignSwitchHeader.news(handoff(.uncertain), after: handoff(.sending)).words,
                       handoff(.uncertain).deliveryTitle)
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

    func testOnlyTheLastChoiceMadeWhileAnotherIsAskedForIsAskedNext() {
        typealias Wish = RemoteHarnessSwitch.Wish
        var wishes = RemoteHarnessSwitch.Wishes()
        let wish = { (word: String) in Wish(word: word) { _, _, _ in true } }
        XCTAssertTrue(wishes.takes(wish("chosen codex"), of: "1"))
        XCTAssertFalse(wishes.takes(wish("chosen pi"), of: "1"))
        XCTAssertFalse(wishes.takes(wish("cancelled"), of: "1"))
        XCTAssertTrue(wishes.takes(wish("chosen pi"), of: "2"))
        XCTAssertEqual(wishes.next(after: "1")?.word, "cancelled")
        XCTAssertNil(wishes.next(after: "2"))
        XCTAssertTrue(wishes.takes(wish("cancelled"), of: "1"))
        XCTAssertFalse(wishes.takes(wish("chosen codex"), of: "1"))
        XCTAssertFalse(wishes.takes(wish("cancelled"), of: "1"))
        XCTAssertNil(wishes.next(after: "1"))
    }

    func testChoosingTheAIThatIsInUseAsksForNothingUnlessItEndsAPlan() {
        let choices = [RemoteHarnessSwitchChoice(harness: "claude-code", harnessName: "Claude Code", current: true),
                       RemoteHarnessSwitchChoice(harness: "codex", harnessName: "Codex")]
        func state(_ stage: String) -> RemoteHarnessSwitchState {
            RemoteHarnessSwitchState(stage: stage, originHarness: "claude-code", originName: "Claude Code",
                                     targetHarness: "codex", targetName: "Codex", choices: choices)
        }
        XCTAssertTrue(state(RemoteHarnessSwitchStage.none).isAlready(on: .claudeCode))
        XCTAssertFalse(state(RemoteHarnessSwitchStage.none).isAlready(on: .codex))
        XCTAssertFalse(state(RemoteHarnessSwitchStage.planned).isAlready(on: .claudeCode))
    }
}
