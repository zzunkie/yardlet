import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// Input method composition in the composer's text view (`ComposerMarkdownTextView`): range
/// normalization that keeps an overflow `replacementRange` from crashing the text storage,
/// draft synchronization when a composition is cancelled with an empty `setMarkedText`, the
/// selection notification guard that leaves a composing input method alone, cleanup when
/// the view leaves the window or loses focus while composing, and `replaceText` isolation
/// that avoids synchronous state mutation during `updateNSView`.
@MainActor
final class ComposerIMETests: XCTestCase {

    // MARK: - Helpers

    private func makeController(text: String = "") -> (ComposerTextController, Binding<String>) {
        var value = text
        let binding = Binding(get: { value }, set: { value = $0 })
        let controller = ComposerTextController()
        controller.text = binding
        if !text.isEmpty { controller.replaceText(with: text) }
        addTeardownBlock { _ = controller }
        return (controller, binding)
    }

    private func textView(_ controller: ComposerTextController) -> ComposerMarkdownTextView {
        controller.textView
    }

    // MARK: - 1. Overflow / out-of-bounds replacementRange

    func testInsertTextWithOverflowReplacementRangeDoesNotCrash() {
        let (controller, _) = makeController(text: "hello world")
        let tv = textView(controller)
        let initial = tv.string

        tv.insertText("x", replacementRange: NSRange(location: initial.utf16.count, length: Int.max))
        tv.insertText("y", replacementRange: NSRange(location: initial.utf16.count + 100, length: 0))
        tv.insertText("z", replacementRange: NSRange(location: 0, length: Int.max))
        tv.insertText("a", replacementRange: NSRange(location: 13, length: -1))
        tv.insertText("b", replacementRange: NSRange(location: -1, length: 0))
        tv.insertText("c", replacementRange: NSRange(location: Int.min, length: 0))
        tv.insertText("d", replacementRange: NSRange(location: 0, length: Int.min))
        tv.insertText("e", replacementRange: NSRange(location: Int.min, length: Int.min))
        tv.insertText("f", replacementRange: NSRange(location: NSNotFound, length: -1))
        tv.insertText("g", replacementRange: NSRange(location: NSNotFound, length: Int.max))

        XCTAssertFalse(tv.string.isEmpty, "The text view still has content")
        XCTAssertNotNil(tv.layoutManager, "The layout manager survived all edge cases")
    }

    func testSetMarkedTextWithOverflowReplacementRangeDoesNotCrash() {
        let (controller, _) = makeController(text: "hello world")
        let tv = textView(controller)

        let overflowRanges = [
            NSRange(location: tv.string.utf16.count, length: Int.max),
            NSRange(location: tv.string.utf16.count + 100, length: 0),
            NSRange(location: 13, length: Int.max),
            NSRange(location: 13, length: -1),
            NSRange(location: -1, length: 0),
            NSRange(location: Int.min, length: 0),
            NSRange(location: 0, length: Int.min),
            NSRange(location: Int.min, length: Int.min),
            NSRange(location: NSNotFound, length: -1),
        ]
        for range in overflowRanges {
            tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
            if tv.hasMarkedText() { tv.unmarkText() }
        }
        XCTAssertFalse(tv.string.isEmpty, "The text view still has content")
        XCTAssertNotNil(tv.layoutManager, "The layout manager survived")
    }

    // MARK: - safeReplacementRange unit tests

    func testSafeReplacementRangeNormalizesNegativeAndOverflow() {
        let safe = ComposerMarkdownTextView.safeReplacementRange
        let sentinel = NSRange(location: NSNotFound, length: 0)

        XCTAssertEqual(safe(NSRange(location: 0, length: 5), 10), NSRange(location: 0, length: 5))
        XCTAssertEqual(safe(NSRange(location: NSNotFound, length: 0), 10), sentinel)
        XCTAssertEqual(safe(NSRange(location: 13, length: -1), 10), sentinel, "ObjC (NSUInteger)-1")
        XCTAssertEqual(safe(NSRange(location: -1, length: 0), 10), sentinel, "Negative location")
        XCTAssertEqual(safe(NSRange(location: Int.min, length: 0), 10), sentinel, "Int.min location")
        XCTAssertEqual(safe(NSRange(location: 0, length: Int.min), 10), sentinel, "Int.min length")
        XCTAssertEqual(safe(NSRange(location: Int.min, length: Int.min), 10), sentinel)
        XCTAssertEqual(safe(NSRange(location: 11, length: 0), 10), sentinel, "Past end")
        XCTAssertEqual(safe(NSRange(location: 5, length: 6), 10), sentinel, "Exceeds storage")
        XCTAssertEqual(safe(NSRange(location: 10, length: 0), 10), NSRange(location: 10, length: 0))
        XCTAssertEqual(safe(NSRange(location: NSNotFound, length: -1), 10), sentinel, "NSNotFound with bad length")
        XCTAssertEqual(safe(NSRange(location: NSNotFound, length: Int.max), 0), sentinel)
    }

    // MARK: - safeSelectedRange unit tests

    func testSafeSelectedRangeNormalizesNegativeAndOverflow() {
        let safe = ComposerMarkdownTextView.safeSelectedRange
        XCTAssertEqual(safe(NSRange(location: 0, length: 2), 5), NSRange(location: 0, length: 2))
        XCTAssertEqual(safe(NSRange(location: 10, length: 5), 3), NSRange(location: 3, length: 0))
        XCTAssertEqual(safe(NSRange(location: -1, length: 0), 3), NSRange(location: 3, length: 0))
        XCTAssertEqual(safe(NSRange(location: Int.min, length: 0), 3), NSRange(location: 3, length: 0))
        XCTAssertEqual(safe(NSRange(location: 0, length: -1), 3), NSRange(location: 0, length: 0))
        XCTAssertEqual(safe(NSRange(location: 0, length: Int.min), 3), NSRange(location: 0, length: 0))
        XCTAssertEqual(safe(NSRange(location: NSNotFound, length: 0), 3), NSRange(location: 3, length: 0))
        XCTAssertEqual(safe(NSRange(location: 1, length: 100), 3), NSRange(location: 1, length: 2))
    }

    func testSelectedRangeInSetMarkedTextIsClampedForEdgeCases() {
        let (controller, _) = makeController(text: "test")
        let tv = textView(controller)

        let edgeCases: [NSRange] = [
            NSRange(location: 10, length: 5),
            NSRange(location: -1, length: 0),
            NSRange(location: Int.min, length: 5),
            NSRange(location: NSNotFound, length: 0),
            NSRange(location: 0, length: -1),
            NSRange(location: 0, length: Int.min),
        ]
        for selected in edgeCases {
            tv.setMarkedText("ab", selectedRange: selected,
                             replacementRange: NSRange(location: NSNotFound, length: 0))
            if tv.hasMarkedText() { tv.unmarkText() }
        }
        XCTAssertNotNil(tv.layoutManager, "All edge-case selectedRanges were clamped safely")
    }

    func testSelectedRangeClampingWithNSAttributedStringAndEmoji() {
        let (controller, _) = makeController(text: "test")
        let tv = textView(controller)

        let attributed = NSAttributedString(string: "한글", attributes: [:])
        tv.setMarkedText(attributed, selectedRange: NSRange(location: 100, length: 50),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        if tv.hasMarkedText() { tv.unmarkText() }

        // "😀" is 2 UTF-16 code units
        tv.setMarkedText("😀", selectedRange: NSRange(location: 10, length: 10),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        if tv.hasMarkedText() { tv.unmarkText() }

        XCTAssertNotNil(tv.layoutManager, "NSAttributedString and emoji cases handled safely")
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
        XCTAssertEqual(tv.string, "hello ", "The text view lost the replaced text and the cancelled mark")
        XCTAssertEqual(binding.wrappedValue, tv.string,
                       "The draft matches the text view after composition cancellation")
        XCTAssertFalse(binding.wrappedValue.contains("ai"),
                       "The replaced text does not come back")

        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(tv.hasMarkedText())
    }

    func testEmptySetMarkedTextWithExplicitReplacementRangeSyncsDraft() {
        let (controller, binding) = makeController(text: "hello world")
        let tv = textView(controller)

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())

        let markedRange = tv.markedRange()
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                         replacementRange: markedRange)

        XCTAssertFalse(tv.hasMarkedText(), "The composition ended")
        XCTAssertEqual(binding.wrappedValue, tv.string, "The draft synced immediately")
    }

    // MARK: - 3. compositionEnded callback and selection notification guard

    func testSelectionNotificationsFireDuringCompositionButAppKitSuppliesTheRange() {
        let (controller, _) = makeController(text: "hello")
        let tv = textView(controller)

        var compositionNotifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: tv, queue: nil) { _ in
                MainActor.assumeIsolated {
                    if tv.hasMarkedText() { compositionNotifications += 1 }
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
        XCTAssertGreaterThan(compositionNotifications, 0,
                             "AppKit still fires selection notifications during composition")

        tv.insertText("간", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(tv.hasMarkedText(), "The composition ended after commit")
    }

    func testCompositionEndedCallbackUpdatesCaretAfterCommit() {
        var callbackFired = false
        var callbackRange: NSRange?
        var callbackText: String?

        let (controller, binding) = makeController(text: "hello ")
        let tv = textView(controller)
        controller.actions.compositionEnded = { editor in
            callbackFired = true
            callbackRange = editor.selectedRange()
            callbackText = editor.string
        }

        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(callbackFired, "No callback while composing")

        tv.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(callbackFired)

        tv.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(callbackFired, "The callback fired when the composition ended")
        XCTAssertEqual(callbackText, "hello 가")
        XCTAssertEqual(callbackRange, NSRange(location: 7, length: 0), "Caret is after the committed character")
        XCTAssertEqual(binding.wrappedValue, "hello 가", "The draft synced before the callback")
    }

    func testCompositionEndedCallbackFiresOnCancellation() {
        var callbackFired = false

        let (controller, _) = makeController(text: "hello ")
        let tv = textView(controller)
        controller.actions.compositionEnded = { _ in callbackFired = true }

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertTrue(callbackFired, "The callback fired when composition was cancelled with empty setMarkedText")
    }

    func testCallbackDoesNotFireForPlainASCIIInsert() {
        var callbackCount = 0

        let (controller, binding) = makeController(text: "hello")
        let tv = textView(controller)
        controller.actions.compositionEnded = { _ in callbackCount += 1 }

        tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(callbackCount, 0, "Plain ASCII insert does not fire the callback")
        XCTAssertEqual(binding.wrappedValue, "hellox", "The draft synced through textDidChange")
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

    // MARK: - 5. replaceText isolation

    func testReplaceTextClearsCompositionWithoutWritingBindingOrFiringCallback() {
        var bindingWrites = 0
        var callbackCount = 0
        var value = "hello"
        let binding = Binding(
            get: { value },
            set: { value = $0; bindingWrites += 1 }
        )
        let controller = ComposerTextController()
        controller.text = binding
        controller.replaceText(with: "hello")
        addTeardownBlock { _ = controller }

        let tv = controller.textView
        bindingWrites = 0
        controller.actions.compositionEnded = { _ in callbackCount += 1 }

        tv.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())
        XCTAssertEqual(bindingWrites, 0, "No binding writes while composing")

        controller.replaceText(with: "new text")

        XCTAssertFalse(tv.hasMarkedText(), "The composition was cleared by replaceText")
        XCTAssertEqual(tv.string, "new text", "The text view shows the replaced text")
        XCTAssertEqual(bindingWrites, 0,
                       "replaceText did not write the binding (no stale sync, no draft contamination)")
        XCTAssertEqual(value, "hello",
                       "The binding still holds the caller's value, not the old composition")
        XCTAssertEqual(callbackCount, 0, "compositionEnded callback was not fired during replaceText")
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

        tv.insertText("x", replacementRange: NSRange(location: tv.textStorage!.length + 999, length: Int.max))
        let afterOverflow = tv.string

        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertFalse(tv.hasMarkedText())
        XCTAssertTrue(tv.string.hasSuffix("가"), "The committed text is at the end")
        XCTAssertTrue(binding.wrappedValue.hasSuffix("가"),
                      "Normal composition works after a safely handled overflow")
    }

    func testNegativeReplacementRangeFollowedByNormalCompositionWorks() {
        let (controller, binding) = makeController(text: "test")
        let tv = textView(controller)

        tv.insertText("x", replacementRange: NSRange(location: 3, length: -1))
        tv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertFalse(tv.hasMarkedText())
        XCTAssertTrue(tv.string.hasSuffix("가"), "The committed text is at the end")
        XCTAssertTrue(binding.wrappedValue.hasSuffix("가"),
                      "Normal composition works after a safely handled negative range")
    }
}
