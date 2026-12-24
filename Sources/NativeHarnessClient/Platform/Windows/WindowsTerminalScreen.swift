import Foundation
@preconcurrency import SwiftTerm

@MainActor
final class WindowsTerminalScreen: @MainActor TerminalDelegate {
    static let scrollback = 5_000

    private(set) var isCursorHidden = false
    private(set) var title: String?
    var onAnswer: ((ArraySlice<UInt8>) -> Void)?
    var onCopy: ((String) -> Void)?
    private(set) lazy var terminal = Terminal(
        delegate: self, options: TerminalOptions(cols: columns, rows: rows, cursorStyle: .steadyBlock, scrollback: scrollback))
    private let scrollback: Int
    private let columns: Int
    private let rows: Int

    init(size: WindowsPseudoConsole.Size, scrollback: Int = WindowsTerminalScreen.scrollback) {
        self.scrollback = scrollback
        columns = size.columns
        rows = size.rows
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) { onAnswer?(data) }
    func showCursor(source: Terminal) { isCursorHidden = false }
    func hideCursor(source: Terminal) { isCursorHidden = true }
    func setTerminalTitle(source: Terminal, title: String) { self.title = title }

    func clipboardCopy(source: Terminal, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        onCopy?(text)
    }
}
