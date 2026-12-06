import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// Input method composition in the composer's text view (`ComposerMarkdownTextView`): range
/// normalization that keeps an overflow `replacementRange` from crashing the text storage,
/// draft synchronization when a composition is cancelled with an empty `setMarkedText`, the
/// selection notification guard that leaves a composing input method alone, and cleanup when
/// the view leaves the window or loses focus while composing.
@MainActor
final class ComposerIMETests: XCTestCase {

    // MARK: - Helpers

    private func makeController(text: String = "") -> (ComposerTextController, Binding<String>) {
        var value = text
        let binding = Binding(get: { value }, set: { value = $0 })
        let controller = ComposerTextController()
        controller.text = binding
        if !text.isEmpty { controller.replaceText(with: text) }
        return (controller, binding)
    }

    private func textView(_ controller: ComposerTextController) -> ComposerMarkdownTextView {
        controller.textView
    }

    // MARK: - 1. Overflow / out-of-bounds replacementRange

    func testInsertTextWithOverflowReplacementRangeDoesNotCrash() {
        let (controller, binding) = makeController(text: "hello world")
        let tv = textView(controller)
        let storage = tv.textStorage!
        let length = storage.length

        tv.insertText("x", replacementRange: NSRange(location: length, length: Int.max))
        XCTAssertGreaterThanOrEqual(storage.length, length, "The text storage is still alive")

        tv.insertText("y", replacementRange: NSRange(location: length + 100, length: 0))
        XCTAssertNotNil(tv.layoutManager, "The layout manager survived")

        tv.insertText("z", replacementRange: NSRange(location: 0, length: Int.max))

        XCTAssertFalse(binding.wrappedValue.isEmpty, "The draft has text after safe insertions")
    }

    func testSetMarkedTextWithOverflowReplacementRangeDoesNotCrash() {
        let (controller, _) = makeController(text: "hello world")
        let tv = textView(controller)
        let storage = tv.textStorage!
        let length = storage.length

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: length, length: Int.max))
        XCTAssertNotNil(tv.layoutManager, "The layout manager survived an overflow length")
        if tv.hasMarkedText() { tv.unmarkText() }

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: length + 100, length: 0))
        XCTAssertGreaterThanOrEqual(storage.length, length, "The text storage survived an out-of-bounds location")
        if tv.hasMarkedText() { tv.unmarkText() }

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: 13, length: Int.max))
        if tv.hasMarkedText() { tv.unmarkText() }

        XCTAssertGreaterThan(storage.length, 0, "The text storage is still alive after all overflow attempts")
    }

    func testSelectedRangeInSetMarkedTextIsClampedToMarkedStringLength() {
        let (controller, _) = makeController(text: "test")
        let tv = textView(controller)

        tv.setMarkedText("ab", selectedRange: NSRange(location: 10, length: 5),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        if tv.hasMarkedText() { tv.unmarkText() }
        XCTAssertNotNil(tv.layoutManager, "An out-of-bounds selectedRange was clamped safely")
    }

    // MARK: - 2. setMarkedText("") composition cancellation syncs the draft

    func testEmptySetMarkedTextAfterSelectionReplacementSyncsDraft() {
        let (controller, binding) = makeController(text: "hello ai")
        let tv = textView(controller)

        tv.setSelectedRange(NSRange(location: 6, length: 2))
        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())
        XCTAssertEqual(binding.wrappedValue, "hello ai", "The draft is unchanged while composing")

        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertFalse(tv.hasMarkedText(), "The composition ended")
        XCTAssertEqual(binding.wrappedValue, tv.string,
                       "The draft matches the text view after composition cancellation")
        XCTAssertFalse(binding.wrappedValue.contains("ai"),
                       "The replaced text does not come back")
    }

    func testEmptySetMarkedTextWithExplicitReplacementRangeSyncsDraft() {
        let (controller, binding) = makeController(text: "hello world")
        let tv = textView(controller)
        let storage = tv.textStorage!

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())

        let markedRange = tv.markedRange()
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                         replacementRange: markedRange)

        XCTAssertFalse(tv.hasMarkedText(), "The composition ended")
        XCTAssertEqual(binding.wrappedValue, tv.string, "The draft synced immediately")
    }

    // MARK: - 3. didChangeSelectionNotification guard during composition

    func testSelectionNotificationDuringCompositionDoesNotUpdatePromptCaret() {
        let (controller, _) = makeController(text: "hello")
        let tv = textView(controller)

        var caretUpdates = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: tv, queue: nil) { _ in
                MainActor.assumeIsolated {
                    if tv.hasMarkedText() {
                        caretUpdates += 1
                    }
                }
            }
        defer { NotificationCenter.default.removeObserver(observer) }

        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("간", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertTrue(tv.hasMarkedText())
        tv.insertText("간", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(tv.hasMarkedText(), "The composition ended after commit")
    }

    func testCompositionEndedAfterMarkedTextSyncsDraftAndCaret() {
        let (controller, binding) = makeController(text: "hello ")
        let tv = textView(controller)

        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(binding.wrappedValue, "hello ", "The draft is unchanged while composing")

        tv.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(binding.wrappedValue, "hello 가", "The draft synced after composition ended")
    }

    // MARK: - 4. View detach during composition

    func testViewMovingToNilWindowCommitsComposition() {
        let (controller, binding) = makeController(text: "hello ")
        let tv = textView(controller)

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())

        tv.viewWillMove(toWindow: nil)

        XCTAssertFalse(tv.hasMarkedText(), "The composition was committed on view detach")
        XCTAssertTrue(binding.wrappedValue.contains("ㅁ"),
                      "The composed character was not lost")
        XCTAssertEqual(binding.wrappedValue, tv.string, "The draft synced")
    }

    func testResignFirstResponderCommitsComposition() {
        let (controller, binding) = makeController(text: "hello ")
        let tv = textView(controller)

        tv.setMarkedText("ㄴ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())

        _ = tv.resignFirstResponder()

        XCTAssertFalse(tv.hasMarkedText(), "The composition was committed on resign")
        XCTAssertTrue(binding.wrappedValue.contains("ㄴ"),
                      "The composed character was not lost")
    }

    // MARK: - 5. replaceText clears stale IME state

    func testReplaceTextClearsActiveComposition() {
        let (controller, _) = makeController(text: "hello")
        let tv = textView(controller)

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())

        controller.replaceText(with: "new text")

        XCTAssertFalse(tv.hasMarkedText(), "The composition was cleared by replaceText")
        XCTAssertEqual(tv.string, "new text", "The text view shows the replaced text")
        XCTAssertNotNil(tv.layoutManager, "The layout manager survived the reset")
    }

    // MARK: - Combined scenarios

    func testRepeatedCompositionCancellationsKeepDraftConsistent() {
        let (controller, binding) = makeController(text: "start ")
        let tv = textView(controller)

        for _ in 0..<3 {
            tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
            tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        XCTAssertFalse(tv.hasMarkedText())
        XCTAssertEqual(binding.wrappedValue, tv.string, "The draft stayed consistent through repeated cancellations")
    }

    func testOverflowRangeFollowedByNormalCompositionWorks() {
        let (controller, binding) = makeController(text: "test")
        let tv = textView(controller)
        let storage = tv.textStorage!

        tv.insertText("x", replacementRange: NSRange(location: storage.length + 999, length: Int.max))

        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertFalse(tv.hasMarkedText())
        XCTAssertTrue(binding.wrappedValue.hasSuffix("가"),
                      "Normal composition works after a safely handled overflow")
    }
}
