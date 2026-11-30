import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// The keys every sheet and popover shares (`ModalKeyboardScope`, `ModalConfirmBehavior`): Escape goes
/// back a step before it closes, a sheet with a multi-line editor confirms with Command-Return, and
/// none of them takes a key from an input method's composition.
@MainActor
final class ModalKeyboardTests: XCTestCase {
    func testEscapeLeavesACompositionThenGoesBackThenCloses() {
        var steps: [String] = []
        var pages = 1
        func escape(composing: Bool = false, busy: Bool = false) -> ModalEscapeStep {
            ModalEscapeStep.run(isComposing: composing, isBusy: busy, back: {
                guard pages > 0 else { return false }
                pages -= 1
                steps.append("back")
                return true
            }, dismiss: { steps.append("dismiss") })
        }

        XCTAssertEqual(escape(composing: true), .composing)
        XCTAssertEqual(steps, [], "An input method's Escape neither goes back nor closes")
        XCTAssertEqual(escape(busy: true), .back, "A step back is taken even while the sheet is busy")
        XCTAssertEqual(escape(busy: true), .locked)
        XCTAssertEqual(escape(), .dismissed)
        XCTAssertEqual(steps, ["back", "dismiss"])
        XCTAssertEqual(ModalEscapeStep.run(isComposing: false, isBusy: false, back: nil) { steps.append("closed") },
                       .dismissed)
    }

    func testASheetWithAMultilineEditorConfirmsWithCommandReturn() {
        XCTAssertEqual(ModalConfirmBehavior.returnKey.binding, MacShortcut.confirmDialog.binding)
        let command = ModalConfirmBehavior.commandReturn.binding
        XCTAssertEqual(command?.key, .return)
        XCTAssertEqual(command?.modifiers, .command)
    }

    func testTheKeysReadTheTextViewWithTheKeyboard() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = editor
        XCTAssertFalse(MacShortcut.isEditingText(in: window))

        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(MacShortcut.isEditingText(in: window))
        XCTAssertTrue(MacShortcut.isEditingMultilineText(in: window), "A TextEditor keeps ↑ ↓ and Return")
        XCTAssertFalse(MacShortcut.isComposingText(in: window))

        editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(MacShortcut.isComposingText(in: window), "A Korean syllable being composed")
        editor.unmarkText()
        XCTAssertFalse(MacShortcut.isComposingText(in: window))

        editor.isFieldEditor = true
        XCTAssertTrue(MacShortcut.isEditingText(in: window))
        XCTAssertFalse(MacShortcut.isEditingMultilineText(in: window), "A single-line field lets the list have ↑ ↓")
    }
}
