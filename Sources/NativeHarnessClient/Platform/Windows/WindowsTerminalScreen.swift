import Foundation
@preconcurrency import SwiftTerm

@MainActor
final class WindowsTerminalScreen: @MainActor TerminalDelegate {
    static let scrollback = 5_000

    private(set) var isCursorHidden = false
    var onAnswer: ((ArraySlice<UInt8>) -> Void)?
    var onCopy: ((String) -> Void)?
    private(set) var scrolledRows = 0
    private var hasRung = false
    private(set) lazy var terminal = Terminal(
        delegate: self, options: TerminalOptions(cols: columns, rows: rows, cursorStyle: .steadyBlock, scrollback: scrollback))
    private let scrollback: Int
    private let columns: Int
    private let rows: Int

    init(size: TerminalGrid, scrollback: Int = WindowsTerminalScreen.scrollback) {
        self.scrollback = scrollback
        columns = size.columns
        rows = size.rows
    }

    func countScrolledRows() {
        if !terminal.isCurrentBufferAlternate { scrolledRows = terminal.getTopVisibleRow() }
    }

    func clearAboveCursor() {
        let cursor = terminal.getCursorLocation()
        guard cursor.y > 0, cursor.x < terminal.cols else { return }
        terminal.feed(text: "\u{1B}[A")
        guard terminal.getCursorLocation().y == cursor.y - 1 else { return }
        terminal.feed(text: "\u{1B}[1J\u{1B}[2K\u{1B}[B")
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) { onAnswer?(data) }
    func showCursor(source: Terminal) { isCursorHidden = false }
    func hideCursor(source: Terminal) { isCursorHidden = true }
    func bell(source: Terminal) { hasRung = true }

    func takeBell() -> Bool {
        defer { hasRung = false }
        return hasRung
    }

    func clipboardCopy(source: Terminal, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        onCopy?(text)
    }
}
