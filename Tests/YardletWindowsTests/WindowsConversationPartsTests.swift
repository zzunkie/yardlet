import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationPartsTests: XCTestCase {
    private func turn(_ id: String, messages: Int, status: ConversationTurnStatus = .running) -> ConversationTurn {
        func item(_ name: String, _ kind: ConversationItemKind) -> ConversationItem {
            ConversationItem(id: "\(id)-\(name)", kind: kind, phase: .completed,
                             source: .transcript(TranscriptEntry(content: .plan(name))))
        }
        return ConversationTurn(id: id, status: status, timing: ConversationTurnTiming(),
                                prompt: [item("prompt", .userMessage(text: "Go", images: []))],
                                work: (0..<messages).map { item("\($0)", .commentary(text: "Step \($0)", isStreaming: false)) })
    }

    private func rows(_ turns: ConversationTurn...) -> ConversationTurnRows {
        ConversationTurnRowCache().rows(of: ConversationPresentation(harness: .codex, turns: turns))
    }

    func testATaskThatWaitsForItsProviderSaysSoAndStopsSayingSo() throws {
        let retry = HarnessProviderRetry(attempt: 2, maxRetries: 10, cause: .overloaded)
        let plain = ConversationPresentation(harness: .claudeCode, turns: [
            turn("one", messages: 1, status: .completed), turn("two", messages: 60)])
        var waiting = plain
        waiting.showProviderRetry(retry)
        let words = ProviderNoticeText.retry(retry)
        XCTAssertEqual(waiting.turns.map(\.progress), [plain.turns[0].progress, .reconnecting(words)])
        let tail = try XCTUnwrap(ConversationTurnRowCache().rows(of: waiting).presentation.turns.last)
        XCTAssertEqual(ConversationLiveWork.make(tail, harness: .claudeCode, workspaceURL: nil)?.activity, .reconnecting(words))
        var going = plain
        going.showProviderRetry(nil)
        XCTAssertEqual(going, plain)
    }

    func testAFinishedTurnNeverWaitsForItsProvider() {
        let done = ConversationPresentation(harness: .claudeCode, turns: [turn("one", messages: 1, status: .completed)])
        var presentation = done
        presentation.showProviderRetry(HarnessProviderRetry(attempt: 1, maxRetries: 10, cause: .rateLimited))
        XCTAssertEqual(presentation, done)
    }

    func testAVeryLongTurnOpensWithItsLastRowsOnly() {
        let rows = rows(turn("one", messages: 1), turn("two", messages: 300))
        let shown = ConversationTurnWindow().apply(to: rows.presentation)
        XCTAssertEqual(rows.presentation.turns.count, 101)
        XCTAssertEqual(shown.turns.count, ConversationTurnWindow.initialTurnCount)
        XCTAssertEqual(shown.turns.flatMap(\.work).last?.id, "two-299")
        XCTAssertEqual(rows.turns(drawnIn: shown.turns).map(\.id), ["two"])
        XCTAssertEqual(rows.recentTurns(with: shown.turns).map(\.id), ["one", "two"])
    }

    func testTheTurnsBeforeAVeryLongOneStayWithinReach() {
        let many = (0..<14).map { turn("short-\($0)", messages: 1) } + [turn("long", messages: 300)]
        let rows = ConversationTurnRowCache().rows(of: ConversationPresentation(harness: .codex, turns: many))
        let shown = ConversationTurnWindow().apply(to: rows.presentation)
        XCTAssertEqual(rows.recentTurns(with: shown.turns).map(\.id), many.suffix(10).map(\.id))
        XCTAssertEqual(rows.recentTurns(with: rows.presentation.turns).map(\.id), many.map(\.id))
    }

    func testMoreRowsComeAboveTheOnesAReaderHolds() throws {
        let short = rows(turn("two", messages: 60)), long = rows(turn("two", messages: 120))
        var window = ConversationTurnWindow()
        let first = try XCTUnwrap(window.apply(to: short.presentation).turns.first?.id)
        window.earliestTurnID = first
        let held = window.apply(to: long.presentation).turns
        XCTAssertEqual(held.first?.id, first)
        XCTAssertGreaterThan(held.count, ConversationTurnWindow.initialTurnCount + ConversationTurnWindow.step)
        let wider = window.widened(in: long.presentation).apply(to: long.presentation).turns
        XCTAssertEqual(wider.count, held.count + ConversationTurnWindow.step)
        XCTAssertEqual(wider.suffix(held.count).map(\.id), held.map(\.id))
    }

    func testHeavyTurnsComeFewerAtATimeAndLightOnesAsBefore() {
        func answered(_ length: Int) -> ConversationPresentation {
            ConversationPresentation(harness: .codex, turns: (0..<60).map { index in
                var turn = turn("\(index)", messages: 0, status: .completed)
                turn.answers = [ConversationItem(id: "\(index)-answer", kind: .answer(text: String(repeating: "a", count: length),
                                                                                     isStreaming: false),
                                                 phase: .completed, source: .transcript(TranscriptEntry(content: .plan("a"))))]
                return turn
            })
        }
        func added(_ length: Int) -> Int {
            let page = answered(length), window = ConversationTurnWindow()
            return window.widened(in: page).apply(to: page).turns.count - window.apply(to: page).turns.count
        }
        XCTAssertEqual(added(200), ConversationTurnWindow.step)
        XCTAssertEqual(added(4_900), 4)
        XCTAssertEqual(added(500_000), 3, "a long answer is folded, so it weighs no more than its first part")
        let page = answered(500_000)
        var window = ConversationTurnWindow(), passes = 0
        while window.apply(to: page).turns.count < 60, passes < 60 {
            window = window.widened(in: page)
            passes += 1
        }
        XCTAssertEqual(window.apply(to: page).turns.count, 60)
    }

    func testASavedPlaceIsFoundAgainAfterARestart() throws {
        let page = rows(turn("one", messages: 2)).presentation
        let kept = ConversationPlaces.Place(turnID: "one", offset: 150)
        let bookmark = try XCTUnwrap(kept.bookmark(rowHeight: 600))
        XCTAssertEqual(bookmark, TranscriptReadingBookmark(anchorID: "one", fraction: 0.25, followsLatest: false))
        let place = try XCTUnwrap(ConversationPlaces.Place(bookmark)?.found(in: page))
        XCTAssertEqual(place.turnID, "one")
        XCTAssertEqual(place.distance(rowHeight: 800), 200, "the same words, in a window of another width")
        XCTAssertNil(kept.bookmark(rowHeight: 0))

        XCTAssertNil(ConversationPlaces.Place(TranscriptReadingBookmark()), "at its end, a conversation opens at its end")
        XCTAssertNil(ConversationPlaces.Place(TranscriptReadingBookmark(anchorID: "gone", fraction: 0.5, followsLatest: false))?
            .found(in: page))
        let part = ConversationTurnRows.partID(turnID: "one", index: 4)
        let whole = ConversationPlaces.Place(TranscriptReadingBookmark(anchorID: part, fraction: 0.5, followsLatest: false))?
            .found(in: page)
        XCTAssertEqual(whole?.turnID, "one")
        XCTAssertEqual(whole?.distance(rowHeight: 800), 0)
    }

    func testAPlaceInARowIsFoundInItsTurnOnceTheTurnIsWhole() {
        let part = ConversationTurnRows.partID(turnID: "two", index: 4)
        let place = ConversationPlaces.Place(turnID: part, offset: 120)
        XCTAssertEqual(place.found(in: rows(turn("two", messages: 60)).presentation), place)
        XCTAssertEqual(place.found(in: rows(turn("two", messages: 2)).presentation), .init(turnID: "two", offset: 0))
        XCTAssertNil(place.found(in: rows(turn("one", messages: 2)).presentation))
        XCTAssertNil(ConversationPlaces.Place(turnID: "two", offset: 120).found(in: rows(turn("one", messages: 60)).presentation))
    }

    private func answeredTurn(_ messages: Int, status: ConversationTurnStatus, endsOnCall: Bool = false) -> ConversationTurn {
        func item(_ name: String, _ kind: ConversationItemKind, _ phase: ConversationItemPhase = .completed) -> ConversationItem {
            ConversationItem(id: name, kind: kind, phase: phase, source: .transcript(TranscriptEntry(content: .plan(name))))
        }
        func call(_ name: String, _ phase: ConversationItemPhase = .completed) -> ConversationItem {
            item(name, .command(ConversationCommand(command: "ls", workingDirectory: nil, status: "completed", output: nil,
                                                    exitCode: nil, durationMilliseconds: nil)), phase)
        }
        var work = [call("first")]
        for index in 0..<messages {
            if index % 7 == 3 { work.append(item("ask-\(index)", .userMessage(text: "And this?", images: []))) }
            work.append(item("answer-\(index)", .answer(text: "Part \(index)", isStreaming: false)))
            work += [call("read-\(index)"), item("note-\(index)", .commentary(text: "Hm", isStreaming: false)), call("write-\(index)")]
        }
        if endsOnCall { work += [item("late", .answer(text: "Now", isStreaming: true), .running), call("last", .running)] }
        return ConversationTurn(id: "turn", status: status, timing: ConversationTurnTiming(),
                                prompt: [item("prompt", .userMessage(text: "Go", images: []))], work: work,
                                answers: endsOnCall ? [] : [item("end", .answer(text: "Done", isStreaming: false))])
    }

    private func read(_ stretches: [ConversationWorkStretch]) -> [String] {
        stretches.filter { $0.message != nil || !$0.work.isEmpty }.map { stretch in
            "\(stretch.message?.id ?? "-") hides \(stretch.hidden.map(\.id)) keeps \(stretch.kept.map(\.id))"
        }
    }

    func testTheRowsOfAFoldedTurnShowWhatTheWholeTurnShows() throws {
        for whole in [answeredTurn(41, status: .completed), answeredTurn(41, status: .running, endsOnCall: true),
                      answeredTurn(13, status: .running), answeredTurn(16, status: .failed, endsOnCall: false)] {
            XCTAssertTrue(whole.foldsWork)
            let split = try XCTUnwrap(ConversationTurnRows.splitFolded(whole))
            let folded = try XCTUnwrap(split.folded)
            XCTAssertGreaterThan(split.parts.count, 3)
            XCTAssertEqual(split.parts.count, folded.count)
            XCTAssertEqual(split.parts.flatMap(\.work), whole.work)
            XCTAssertEqual(split.parts.map(\.answers).last, whole.answers)
            let live = ConversationLiveWork.make(whole, harness: .claudeCode, workspaceURL: nil)
            let tail = ConversationLiveWork.make(try XCTUnwrap(split.parts.last), harness: .claudeCode, workspaceURL: nil,
                                                 stepsBefore: split.stepsBeforeTail)
            XCTAssertEqual(live, tail)
            let rows = zip(split.parts, folded).enumerated().flatMap { index, part in
                ConversationWorkGrouping.stretchesWhenFolded(part.0, in: part.1, live: index == folded.count - 1 ? tail : nil)
            }
            XCTAssertEqual(read(rows), read(ConversationWorkGrouping.stretchesWhenFolded(whole, live: live)))
        }
    }

    func testRowsOfAFoldedTurnStayAsTheyAreWhileItGoesOn() throws {
        let before = try XCTUnwrap(ConversationTurnRows.splitFolded(answeredTurn(30, status: .running)))
        let after = try XCTUnwrap(ConversationTurnRows.splitFolded(answeredTurn(31, status: .running)))
        for index in 1..<(before.parts.count - 1) {
            XCTAssertEqual(before.parts[index].id, after.parts[index].id)
            XCTAssertEqual(before.parts[index].work.map(\.id), after.parts[index].work.map(\.id))
            XCTAssertEqual(before.folded?[index], after.folded?[index])
        }
        XCTAssertNil(ConversationTurnRows.splitFolded(answeredTurn(5, status: .running)))
    }

    private func workedTurn(groups: Int, calls: Int) -> ConversationTurn {
        func item(_ name: String, _ kind: ConversationItemKind) -> ConversationItem {
            ConversationItem(id: name, kind: kind, phase: .completed, source: .transcript(TranscriptEntry(content: .plan(name))))
        }
        let work = (0..<groups).flatMap { group in
            [item("note-\(group)", .commentary(text: "Step \(group)", isStreaming: false))] + (0..<calls).map {
                item("call-\(group)-\($0)", .command(ConversationCommand(
                    command: "ls", workingDirectory: nil, status: "completed", output: nil, exitCode: nil, durationMilliseconds: nil)))
            }
        }
        return ConversationTurn(id: "turn", status: .completed, timing: ConversationTurnTiming(),
                                prompt: [item("prompt", .userMessage(text: "Go", images: []))], work: work,
                                answers: [item("end", .answer(text: "Done", isStreaming: false))])
    }

    func testTheOpenedWorkOfALongTurnComesInRowsOfThirtyLines() throws {
        let turn = workedTurn(groups: 33, calls: 12)
        XCTAssertTrue(turn.foldsWork)
        let split = try XCTUnwrap(ConversationTurnRows.splitOpened(turn))
        XCTAssertEqual(split.parts.flatMap(\.work), turn.work)
        XCTAssertEqual(split.parts.flatMap { ConversationWorkGrouping.runs($0.work).map(\.id) },
                       ConversationWorkGrouping.runs(turn.work).map(\.id))
        XCTAssertEqual(split.parts.first?.id, "turn")
        XCTAssertEqual(split.parts.last?.answers, turn.answers)
        XCTAssertEqual(split.folded?.count, split.parts.count)
        XCTAssertLessThanOrEqual(try XCTUnwrap(split.parts.map(\.work.count).max()), ConversationTurnRows.linesPerPart)
        XCTAssertGreaterThan(split.parts.count, 10)
        XCTAssertNil(ConversationTurnRows.splitOpened(workedTurn(groups: 3, calls: 12)), "a turn of every day stays whole")
        XCTAssertNil(ConversationTurnRows.splitOpened(workedTurn(groups: 1, calls: 400)), "its one group has a limit of its own")
    }

    func testOnlyAnOpenedTurnIsSplitThatWay() {
        let presentation = ConversationPresentation(harness: .claudeCode, turns: [workedTurn(groups: 33, calls: 12)])
        let cache = ConversationTurnRowCache()
        var isOpened = true
        cache.splitsOpened = { _ in isOpened }
        XCTAssertGreaterThan(cache.rows(of: presentation).presentation.turns.count, 10)
        isOpened = false
        cache.forget("turn")
        XCTAssertEqual(cache.rows(of: presentation).presentation, presentation)
    }

    func testAGroupOfFourHundredCallsMakesThirtyLines() {
        var lines = WorkFoldLines()
        XCTAssertEqual(lines.end(made: 0, of: 400, atMost: WorkFoldLines.step), 30)
        XCTAssertTrue(lines.hasMore(of: 400))
        XCTAssertFalse(lines.isFilling(made: 30, of: 400))
        XCTAssertEqual(lines.end(made: 0, of: 12, atMost: WorkFoldLines.step), 12)
        XCTAssertEqual([400, 34, 30, 12].map(lines.next), [30, 4, 0, 0])
        XCTAssertFalse(lines.hasMore(of: 30))
        lines.more()
        XCTAssertEqual(lines.end(made: 30, of: 400, atMost: WorkFoldLines.step), 60)
        lines.reach(301)
        var made = 60, passes = 0
        while lines.isFilling(made: made, of: 400) {
            let end = lines.end(made: made, of: 400, atMost: WorkFoldLines.pass)
            XCTAssertLessThanOrEqual(end - made, WorkFoldLines.pass)
            made = end
            passes += 1
        }
        XCTAssertEqual(made, 301, "a wanted call below the limit is reached")
        XCTAssertEqual(passes, 17)
        XCTAssertTrue(lines.hasMore(of: 400))
    }

    func testARunClosedAfterItsFailureStaysClosed() {
        func call(_ id: String, _ phase: ConversationItemPhase) -> ConversationItem {
            ConversationItem(id: id, kind: .command(ConversationCommand(command: id, status: "")), phase: phase,
                             source: .transcript(TranscriptEntry(content: .plan(id))))
        }
        let choices = ConversationDisclosureChoices()
        let ran = call("a", .completed), failed = call("b", .failed), key = ConversationDisclosureChoices.runKey([ran])
        func opens(_ items: [ConversationItem]) -> (listed: Bool, live: Bool) {
            (ConversationWorkDisclosure.groupStartsOpen(items, turnIsRunning: true, workWasOpened: false,
                                                        choice: choices.choice(key), putAway: choices.putAway(key)),
             ConversationWorkDisclosure.liveLineStartsOpen(items, choice: choices.choice(key), putAway: choices.putAway(key)))
        }
        choices.record(key, isOpen: false, of: [ran])
        XCTAssertTrue(opens([ran, ran]) == (false, false))
        XCTAssertTrue(opens([ran, failed]) == (true, true), "a failure opens")
        choices.record(key, isOpen: false, of: [ran, failed])
        XCTAssertTrue(opens([ran, failed, ran]) == (false, false), "closed with its failure in it")
        let seen = ConversationWorkDisclosure.Opening([ran, failed], putAway: [])
        XCTAssertTrue(opens([ran, failed, call("c", .failed)]) == (true, true), "another failure opens it again")
        XCTAssertNotEqual(ConversationWorkDisclosure.Opening([ran, failed, call("c", .failed)], putAway: choices.putAway(key)), seen,
                          "also when the closing itself was not drawn")
        choices.record(key, isOpen: true, of: [ran, failed])
        XCTAssertTrue(opens([ran, failed]) == (true, true))
    }

    func testNewCallsOfAnOpenGroupStayInSight() {
        var lines = WorkFoldLines()
        lines.follow(from: 30, made: 30, to: 31, isLive: false)
        XCTAssertFalse(lines.hasMore(of: 31))
        lines.follow(from: 90, made: 31, to: 91, isLive: false)
        XCTAssertTrue(lines.hasMore(of: 91), "one that waits behind Show more goes on waiting")
        lines.follow(from: 90, made: 31, to: 91, isLive: true)
        XCTAssertFalse(lines.hasMore(of: 91))
    }

    func testAnOpenedTurnIsDrawnWhole() {
        let presentation = ConversationPresentation(harness: .claudeCode, turns: [answeredTurn(40, status: .completed)])
        let cache = ConversationTurnRowCache()
        XCTAssertEqual(cache.rows(of: presentation).presentation.turns.count, 1)
        var isOpened = false
        cache.splitsFolded = { _ in !isOpened }
        cache.forget("turn")
        XCTAssertGreaterThan(cache.rows(of: presentation).presentation.turns.count, 3)
        isOpened = true
        cache.forget("turn")
        XCTAssertEqual(cache.rows(of: presentation).presentation, presentation)
    }
}
