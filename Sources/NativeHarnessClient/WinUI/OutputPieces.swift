import UWP
import WinUI

struct OutputCuts {
    static let length = 20_000
    static let reach = 4_000

    private var rest: Substring

    init(_ text: String) { rest = text[...] }

    var isEmpty: Bool { rest.isEmpty }

    mutating func next() -> String {
        guard let end = rest.index(rest.startIndex, offsetBy: Self.length, limitedBy: rest.endIndex), end < rest.endIndex else {
            defer { rest = "" }
            return String(rest)
        }
        let ahead = rest[end...].prefix(Self.reach)
        let line = ahead.firstIndex(where: \.isNewline)
        let piece = String(rest[..<(line ?? end)])
        rest = rest[(line.map { rest.index(after: $0) } ?? end)...]
        return piece
    }
}

@MainActor
final class OutputPieces {
    private static let near = 600.0

    private let column = StackPanel()
    private let first = ConversationWorkLines.outputWords("")
    private var shown = ""
    private var cuts = OutputCuts("")

    init() { column.children.append(first) }

    func makeView() -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.content = column
        scroller.viewChanged.addHandler { sender, _ in self.addNearEnd(of: sender as? ScrollViewer) }
        return scroller
    }

    func show(_ text: String) {
        guard text != shown else { return }
        shown = text
        while column.children.size > 1 { column.children.removeAtEnd() }
        cuts = OutputCuts(text)
        first.text = cuts.next()
    }

    private func addNearEnd(of scroller: ScrollViewer?) {
        guard let scroller, !cuts.isEmpty, scroller.verticalOffset + Self.near > scroller.scrollableHeight else { return }
        column.children.append(ConversationWorkLines.outputWords(cuts.next()))
    }
}
