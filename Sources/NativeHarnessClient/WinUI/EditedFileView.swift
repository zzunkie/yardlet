import Foundation
import UWP
import WinUI

@MainActor
final class EditedFileView: FileTextView {
    private static let top = 4.0

    let view = ScrollViewer()
    let editor: FileEditor
    var line: Int? { didSet { mark.visibility = .collapsed } }
    private let numbers: TextBlock
    private let mark = Border()
    private var lines: Int
    private var wantsLine = false
    private var bookmark: FileReadingBookmark?
    private let keep: @MainActor (FileReadingBookmark) -> Void

    init(_ editor: FileEditor, path: String, bookmark: FileReadingBookmark?,
         keep: @escaping @MainActor (FileReadingBookmark) -> Void) {
        self.editor = editor
        self.bookmark = bookmark
        self.keep = keep
        lines = editor.lineCount
        numbers = SidePanelParts.code(Self.numbers(lines), tone: .tertiary)
        numbers.textAlignment = .right
        numbers.verticalAlignment = .top
        numbers.minWidth = 28
        let columns = ConversationStyle.row([numbers, editor.box], spacing: 12)
        columns.padding = Thickness(left: 10, top: Self.top, right: 16, bottom: 12)
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        let page = Grid()
        page.verticalAlignment = .top
        page.children.append(mark)
        page.children.append(columns)
        view.horizontalScrollBarVisibility = .auto
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .auto
        view.bringIntoViewOnFocusChange = false
        view.content = page
        try? AutomationProperties.setName(view, path)
        FileLines.space(numbers)
        editor.onLines = { [weak self] in self?.count($0) }
        editor.box.sizeChanged.addHandler { [weak self] _, _ in
            self?.alignNumbers()
            self?.place()
        }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        view.viewChanged.addHandler { [weak self] _, args in
            if args?.isIntermediate == false { self?.keepPlace() }
        }
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    var isLoaded: Bool { editor.box.isLoaded }

    private static func numbers(_ count: Int) -> String {
        (1...max(1, count)).map(String.init).joined(separator: "\n")
    }

    private func followFont() {
        mark.visibility = .collapsed
        CodeFont.shared.apply(to: numbers, size: 12)
        editor.applyFont()
        FileLines.space(numbers)
    }

    private func alignNumbers() {
        guard lineHeight > 0, abs(numbers.lineHeight - lineHeight) > 0.005 else { return }
        numbers.lineHeight = lineHeight
    }

    private func count(_ lines: Int) {
        self.lines = lines
        mark.visibility = .collapsed
        numbers.text = Self.numbers(lines)
    }

    private var lineHeight: Double { editor.box.actualHeight / Double(max(1, lines)) }

    private func keepPlace() {
        guard bookmark == nil, !wantsLine, lineHeight > 0 else { return }
        let offset = max(0, view.verticalOffset - Self.top), line = Int(offset / lineHeight)
        keep(FileReadingBookmark(line: line + 1, lineOffset: offset - Double(line) * lineHeight,
                                 horizontalOffset: view.horizontalOffset))
    }

    func focus() { editor.focus(line: line) }

    func showLine() {
        wantsLine = line != nil
        place()
    }

    private func place() {
        guard editor.box.actualHeight > 0, view.actualHeight > 0 else { return }
        let height = lineHeight, bookmark = bookmark
        self.bookmark = nil
        guard wantsLine, let line else {
            guard let bookmark else { return }
            let top = Self.top + Double(min(bookmark.line, lines) - 1) * height + bookmark.lineOffset
            _ = try? view.changeView(bookmark.horizontalOffset, top, nil, true)
            return
        }
        wantsLine = false
        let top = Self.top + Double(min(max(1, line), lines) - 1) * height
        mark.height = height
        mark.margin = Thickness(left: 0, top: top, right: 0, bottom: 0)
        mark.visibility = .visible
        _ = try? view.changeView(nil, max(0, top - view.actualHeight / 3), nil, true)
    }
}
