import Foundation
import XCTest
@testable import NativeHarnessClient

final class SavedConversationEndingTests: XCTestCase {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func at(_ seconds: Double, _ content: TranscriptEntryContent) -> TranscriptEntry {
        TranscriptEntry(createdAt: start.addingTimeInterval(seconds), content: content)
    }

    private static func user(_ seconds: Double, _ text: String) -> TranscriptEntry { at(seconds, .user(text: text)) }

    private static func answer(_ seconds: Double, _ text: String) -> TranscriptEntry {
        at(seconds, .assistant(text: text, isStreaming: false))
    }

    private static func error(_ seconds: Double, _ message: String) -> TranscriptEntry {
        at(seconds, .error(message: message, recoverable: true))
    }

    private func kept(_ shown: [TranscriptEntry], in saved: [TranscriptEntry], isFailed: Bool = true) -> [TranscriptEntry] {
        SavedConversationEnding.kept(from: shown, in: saved, isFailed: isFailed)
    }

    private static func stopped(_ entry: TranscriptEntry, _ seconds: Double) -> TranscriptEntry {
        var entry = entry
        entry.turnStoppedAt = start.addingTimeInterval(seconds)
        return entry
    }

    func testAFailureTheFileDoesNotTellStaysBelowItsMessage() {
        let failure = Self.error(9, "ended (1)")
        let shown = [Self.user(0, "Go on"), Self.answer(2, "Half an ans"), failure]
        let saved = [Self.user(0.4, "Go on"), Self.answer(3, "A finished part")]
        let first = kept(shown, in: saved)
        XCTAssertEqual(first, saved + [failure])
        XCTAssertEqual(kept(first, in: saved), first, "The next read keeps it too")
    }

    func testAMessageTheFileNeverGotStaysWithItsFailure() {
        let saved = [Self.user(0, "First"), Self.answer(2, "Done")]
        let request = Self.user(60, "Second"), failure = Self.error(61, "ended (0xC0000005)")
        let first = kept(saved + [request, Self.answer(60.5, "Ha"), failure], in: saved)
        var unsent = request
        unsent.isUnsent = true
        XCTAssertEqual(first, saved + [unsent, failure], "Retry sends the message itself")
        XCTAssertEqual(kept(first, in: saved), first)
        XCTAssertEqual(kept([request, failure], in: []), [unsent, failure])
    }

    func testSeveralMessagesInARowThatTheFileNeverGotAllStay() {
        let saved = [Self.user(0, "First"), Self.answer(2, "Done")]
        let second = Self.user(60, "A long second one"), third = Self.user(90, "Again")
        let one = kept(saved + [second, Self.error(61, "ended (1)")], in: saved)
        let failure = Self.error(91, "ended (1)")
        var unsent = third
        unsent.isUnsent = true
        let both = kept(one + [third, failure], in: saved)
        XCTAssertEqual(both, one + [unsent, failure])
        XCTAssertEqual(kept(both, in: saved), both)
        XCTAssertEqual(kept(one + [Self.stopped(third, 95)], in: saved, isFailed: false), one + [Self.stopped(third, 95)])
        let read = saved + [Self.user(90.3, "Again")]
        XCTAssertEqual(kept(one + [third, failure], in: read), read + [failure])
    }

    func testAPartOfTheFileWithoutARequestIsNoProofThatTheMessageIsMissing() {
        let failure = Self.error(9, "ended (1)"), part = [Self.answer(3, "A very long turn")]
        XCTAssertEqual(kept([Self.user(0, "Go on"), Self.answer(2, "A very"), failure], in: part), part + [failure])
    }

    func testATurnYardletContinuedItselfLeavesNoEmptyMessage() {
        let opener = TranscriptEntry(createdAt: Self.start.addingTimeInterval(30), content: .user(text: ""), origin: .provider)
        let shown = [Self.user(0, "Go on"), Self.answer(2, "Half"), opener]
        let told = [Self.user(0.3, "Go on"), Self.answer(2.2, "Half"), Self.stopped(Self.answer(33, "More"), 35)]
        XCTAssertEqual(kept(shown + [Self.stopped(Self.answer(33, "More"), 35)], in: told, isFailed: false), told)
        let failure = Self.error(36, "ended (1)"), saved = Array(told.prefix(2))
        XCTAssertEqual(kept(shown + [failure], in: saved), saved + [failure])
        let cut = saved + [Self.error(25, "The connection was lost")]
        XCTAssertEqual(kept(shown + [failure], in: cut), cut + [failure], "The earlier error isn't this one")
    }

    func testTheSameWordsSentTwiceStayWhenTheSecondWereNeverSaved() {
        let saved = [Self.user(0, "Try again"), Self.stopped(Self.answer(2, "Half"), 5)]
        let again = Self.user(60, "Try again"), failure = Self.error(61, "ended (1)")
        var unsent = again
        unsent.isUnsent = true
        XCTAssertEqual(kept(saved + [again, failure], in: saved), saved + [unsent, failure])
        XCTAssertEqual(kept([Self.user(-0.2, "Try again"), saved[1], again, failure], in: saved), saved + [unsent, failure])
    }

    func testAMessageThatWaitedBeforeClaudeTookItIsNotShownTwice() {
        let failure = Self.error(40, "ended (1)")
        let saved = [Self.user(0, "First"), Self.answer(2, "Working"), Self.user(5, "And this\n")]
        XCTAssertEqual(kept([saved[0], saved[1], Self.user(30, "And this"), failure], in: saved),
                       saved + [failure])
    }

    func testAFileThatTellsTheFailureOrWentOnIsShownAsItIs() {
        let shown = [Self.user(0, "Go on"), Self.error(9, "API Error: 529 Overloaded")]
        let told = [Self.user(0.4, "Go on"), Self.error(8.9, "Overloaded")]
        XCTAssertEqual(kept(shown, in: told), told)
        let wentOn = [Self.user(0.4, "Go on"), Self.user(120, "Try again"), Self.answer(125, "Done")]
        XCTAssertEqual(kept(shown, in: wentOn), wentOn)
        let fine = [Self.user(0, "Go on"), Self.error(3, "ended (1)"), Self.user(20, "Again"), Self.answer(22, "Done")]
        XCTAssertEqual(kept(fine, in: wentOn), wentOn, "An older error is no failure of the last turn")
    }

    func testAFileWithoutTimesTakesTheFailureOnce() {
        let saved = [TranscriptEntry(createdAt: TranscriptEntry.unrecordedTime, content: .user(text: "Go on"))]
        let failure = Self.error(9, "ended (1)")
        XCTAssertEqual(kept([Self.user(0, "Go on"), failure], in: saved), saved + [failure])
    }

    func testAStopTheFileDoesNotTellStaysWithTheMessageThatWasNeverRead() {
        let saved = [Self.user(0, "First"), Self.answer(2, "Done")]
        let request = Self.user(60, "Second")
        let first = kept(saved + [Self.stopped(request, 95)], in: saved, isFailed: false)
        XCTAssertEqual(first, saved + [Self.stopped(request, 95)])
        XCTAssertEqual(kept(first, in: saved, isFailed: false), first)
        let read = saved + [Self.user(60.2, "Second"), Self.answer(63, "A finished part")]
        XCTAssertEqual(kept(saved + [request, Self.stopped(Self.answer(64, "Half"), 95)], in: read, isFailed: false),
                       saved + [read[2], Self.stopped(read[3], 95)])
    }

    func testAFileThatTellsTheStopIsShownAsItIs() {
        let shown = [Self.user(0, "Go on"), Self.stopped(Self.answer(3, "Half"), 9)]
        let told = [Self.stopped(Self.user(0.3, "Go on"), 9.1)]
        XCTAssertEqual(kept(shown, in: told, isFailed: false), told)
        let read = [Self.user(0.3, "Go on")]
        XCTAssertEqual(kept([Self.user(0, "Go on"), Self.error(4, "An old one")], in: read, isFailed: false), read,
                       "A task that isn't failed keeps no error")
    }
}
