import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// The shared sheet keys in a real hosting view, with key events dispatched as the app dispatches
/// them (key equivalents first, then the first responder): Escape's steps, Return in a `TextEditor`
/// against Command-Return, and a list's ↑ ↓ Return from the sheet's text field.
@MainActor
final class ModalKeyboardRenderingTests: XCTestCase {
    private struct Form: View {
        let log: Log
        @State private var note = ""
        @State private var search = "words"

        var body: some View {
            VStack {
                TextField("Search", text: $search)
                TextEditor(text: $note).frame(height: 60)
                Button("Send") { log.events.append("send:\(note)") }
                    .modalConfirm(.commandReturn)
            }
            .padding()
            .modalKeyboardScope(back: {
                guard !search.isEmpty else { return false }
                search = ""
                log.events.append("clear")
                return true
            }, dismiss: { log.events.append("dismiss") })
        }
    }

    private struct List: View {
        let log: Log
        @State private var query = ""
        @State private var selection: String?

        var body: some View {
            VStack {
                TextField("Search", text: $query)
                ForEach(["a", "b", "c"], id: \.self) { Text($0) }
            }
            .modalListNavigation(["a", "b", "c"], selection: $selection, choose: { log.events.append("choose:\($0)") })
        }
    }

    private final class Log { var events: [String] = [] }

    func testEscapeClearsTheSearchThenClosesAndReturnIsANewLineUntilCommandReturn() throws {
        let log = Log()
        let host = WindowlessRender.Host(Form(log: log), size: NSSize(width: 360, height: 220))
        defer { host.close() }
        host.settle()
        let editor = try XCTUnwrap(views(NSTextView.self, in: host.hosting).first { !$0.isFieldEditor })
        XCTAssertTrue(host.window.makeFirstResponder(editor))
        host.settle(passes: 2)

        try press("\u{1b}", keyCode: 53, in: host)
        XCTAssertEqual(log.events, ["clear"], "Escape takes a step back first")
        try press("\u{1b}", keyCode: 53, in: host)
        XCTAssertEqual(log.events, ["clear", "dismiss"])

        try press("h", keyCode: 4, in: host)
        try press("\r", keyCode: 36, in: host)
        try press("i", keyCode: 34, in: host)
        XCTAssertEqual(editor.string, "h\ni", "Return is a new line in the editor")
        XCTAssertEqual(log.events.count, 2, "Return does not send")
        try press("\r", keyCode: 36, modifiers: .command, in: host)
        XCTAssertEqual(log.events.last, "send:h\ni")

        // While an input method composes, Return and Command-Return are its own.
        let sent = log.events.count
        editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try press("\r", keyCode: 36, modifiers: .command, in: host)
        try press("\r", keyCode: 36, in: host)
        XCTAssertEqual(log.events.count, sent, "Nothing is sent or closed mid-composition")
    }

    @Observable final class Viewer { var window: ObjectIdentifier? }

    private struct ViewerForm: View {
        let log: Log
        let viewer: Viewer
        var body: some View { Form(log: log).environment(\.imageViewerWindow, viewer.window) }
    }

    func testAnImageViewerKeepsEscapeOnlyInItsOwnWindow() throws {
        let log = Log()
        let viewer = Viewer()
        let host = WindowlessRender.Host(ViewerForm(log: log, viewer: viewer), size: NSSize(width: 360, height: 220))
        defer { host.close() }
        let behind = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        defer { behind.close() }
        behind.isReleasedWhenClosed = false
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

        viewer.window = ObjectIdentifier(host.window)
        host.settle()
        XCTAssertFalse(host.window.performKeyEquivalent(with: escape), "The viewer over the sheet keeps its Escape")
        XCTAssertEqual(log.events, [])

        viewer.window = ObjectIdentifier(behind)
        host.settle()
        XCTAssertTrue(host.window.performKeyEquivalent(with: escape),
                      "A viewer in the window behind the sheet leaves the sheet its Escape")
        XCTAssertEqual(log.events, ["clear"])
    }

    func testAListMovesAndChoosesFromTheSheetsTextField() throws {
        let log = Log()
        let host = WindowlessRender.Host(List(log: log), size: NSSize(width: 300, height: 200))
        defer { host.close() }
        host.settle()
        let field = try XCTUnwrap(views(NSTextField.self, in: host.hosting).first { $0.isEditable })
        XCTAssertTrue(host.window.makeFirstResponder(field))
        host.settle(passes: 2)

        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        try press(down, keyCode: 125, in: host)
        try press(down, keyCode: 125, in: host)
        try press("\r", keyCode: 36, in: host)
        XCTAssertEqual(log.events, ["choose:b"])
        try press(up, keyCode: 126, in: host)
        try press(up, keyCode: 126, in: host)
        try press("\r", keyCode: 36, in: host)
        XCTAssertEqual(log.events, ["choose:b", "choose:c"], "↑ from the first row wraps to the last")
    }

    // MARK: - Support

    /// As the app dispatches a key: a composing input method's first (the scope's monitor,
    /// `ModalComposition`), then the window's key equivalents, then its first responder.
    private func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                       in host: WindowlessRender.Host<some View>) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        if let view = ModalComposition.composingView(for: event, in: host.window) {
            view.keyDown(with: event)
        } else if !host.window.performKeyEquivalent(with: event) {
            host.window.sendEvent(event)
        }
        host.settle(passes: 3)
    }

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        ([root] + root.subviews.flatMap { views(NSView.self, in: $0) }).compactMap { $0 as? T }
    }
}
