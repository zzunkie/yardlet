import Foundation
import UWP
import WinUI

@MainActor
final class MiddleLabel {
    enum Ending: Equatable, Sendable {
        case automatic
        case words
        case from(String)
    }

    let view = Grid()
    private(set) var words = ""
    private let whole: TextBlock
    private let ending: Ending
    private let offersWhole: Bool

    init(_ words: String = "", size: Double = 13, color: ThemeColor = WindowsTheme.secondaryText, weight: UInt16 = 500,
         ending: Ending = .automatic, offersWhole: Bool = true, level: AutomationHeadingLevel? = nil) {
        self.ending = ending
        self.offersWhole = offersWhole
        self.weight = weight
        whole = ComposerParts.label("", size: size, color: color, weight: weight)
        whole.textReadingOrder = .detectFromContent
        if let level { try? AutomationProperties.setHeadingLevel(whole, level) }
        view.horizontalAlignment = .left
        view.verticalAlignment = .center
        view.children.append(whole)
        view.sizeChanged.addHandler { sender, _ in
            if let view = sender as? Grid { Self.fit(view, ending, offersWhole: offersWhole) }
        }
        whole.isTextTrimmedChanged.addHandler { sender, _ in
            if let view = sender?.parent as? Grid { Self.fit(view, ending, offersWhole: offersWhole) }
        }
        show(words)
    }

    var foreground: SolidColorBrush? {
        didSet {
            whole.foreground = foreground
            Self.dress(view)
        }
    }

    var weight: UInt16 {
        didSet {
            guard weight != oldValue else { return }
            whole.fontWeight = UWP.FontWeight(weight: weight)
            refit()
        }
    }

    var texts: [TextBlock] { [whole] + Self.blocks(of: view) }

    func hideFromScreenReaders() { try? AutomationProperties.setAccessibilityView(whole, .raw) }

    func useCodeFont() {
        whole.fontFamily = ConversationStyle.codeFont()
        view.tag = Self.ownFont
        refit()
    }

    func show(_ words: String) {
        guard words != self.words else { return }
        self.words = words
        whole.text = Self.line(words)
        refit()
    }

    private func refit() {
        if whole.isTextTrimmed { Self.fit(view, ending, offersWhole: offersWhole) }
    }
}

extension MiddleLabel {
    private static let ruler = ComposerParts.label("")
    private static let ownFont = "own font"

    private static func fit(_ view: Grid, _ ending: Ending, offersWhole: Bool) {
        guard let whole = view.children.getAt(0) as? TextBlock else { return }
        let isTrimmed = whole.isTextTrimmed
        if offersWhole { try? ToolTipService.setToolTip(view, isTrimmed ? whole.text : nil) }
        guard isTrimmed, let cut = pieces(whole.text, ending, in: view.actualWidth, width: { width(of: $0, like: whole) }) else {
            while view.children.size > 1 { view.children.removeAtEnd() }
            whole.opacity = 1
            return
        }
        if view.children.size == 1 { addPieces(to: view) }
        whole.opacity = 0
        (view.children.getAt(1) as? Border)?.width = cut.width
        let blocks = blocks(of: view)
        blocks.first?.text = cut.start
        blocks.last?.text = cut.end
        dress(view)
        mark(blocks, like: whole)
    }

    private static func mark(_ blocks: [TextBlock], like whole: TextBlock) {
        guard let marks = whole.textHighlighters, marks.size > 0, let mark = marks.getAt(0) else { return }
        for block in blocks {
            let own = TextHighlighter()
            own.background = mark.background
            own.foreground = mark.foreground
            own.ranges.append(TextRange(startIndex: 0, length: Int32(block.text.utf16.count)))
            block.textHighlighters?.clear()
            block.textHighlighters?.append(own)
        }
    }

    private static func width(of words: String, like whole: TextBlock) -> Double {
        ruler.fontFamily = whole.fontFamily
        ruler.fontSize = whole.fontSize
        ruler.fontWeight = whole.fontWeight
        ruler.text = words
        return HomeRows.width(ruler)
    }

    private static func addPieces(to view: Grid) {
        let strut = Border(), row = Grid()
        strut.horizontalAlignment = .left
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        for column in 0...1 {
            let block = ComposerParts.label("")
            block.textReadingOrder = .detectFromContent
            try? AutomationProperties.setAccessibilityView(block, .raw)
            try? Grid.setColumn(block, Int32(column))
            row.children.append(block)
        }
        view.children.append(strut)
        view.children.append(row)
    }

    private static func dress(_ view: Grid) {
        guard let whole = view.children.getAt(0) as? TextBlock else { return }
        let hasOwnFont = view.tag as? String == ownFont
        for block in blocks(of: view) {
            if hasOwnFont { block.fontFamily = whole.fontFamily }
            block.fontSize = whole.fontSize
            block.fontWeight = whole.fontWeight
            block.foreground = whole.foreground
        }
    }

    private static func blocks(of view: Grid) -> [TextBlock] {
        guard view.children.size > 2, let row = view.children.getAt(2) as? Grid else { return [] }
        return [row.children.getAt(0), row.children.getAt(1)].compactMap { $0 as? TextBlock }
    }
}

extension MiddleLabel {
    private nonisolated static let shortest = 16
    private nonisolated static let longestName = 28
    private nonisolated static let shortestName = 8
    private nonisolated static let endOfName = 14
    private nonisolated static let endOfWords = 12
    private nonisolated static let shortestEnd = 3
    private nonisolated static let shareOfEnd = 0.65

    nonisolated static func pieces(_ text: String, _ ending: Ending = .automatic, in room: Double,
                                   width: (String) -> Double) -> (start: String, end: String, width: Double)? {
        let (start, end) = split(text, ending)
        guard !end.isEmpty else { return nil }
        let startWidth = width(start), endWidth = width(end), most = max(room * shareOfEnd, room - startWidth)
        var kept = end, keptWidth = endWidth
        while keptWidth > most {
            let all = kept.reduce(0) { $0 + columns($1) }, fitting = min(Int(Double(all) * most / keptWidth), all - 1)
            guard fitting >= shortestEnd else { return nil }
            kept = String(kept[last(fitting, of: kept)...])
            keptWidth = width(kept)
        }
        return (start + end.dropLast(kept.count), kept, startWidth + endWidth)
    }

    private nonisolated static func line(_ text: String) -> String {
        text.contains(where: \.isNewline) ? String(text.map { $0.isNewline ? " " : $0 }) : text
    }

    nonisolated static func split(_ text: String, _ ending: Ending = .automatic) -> (start: String, end: String) {
        let words = line(text)
        guard !fits(words[...], shortest), !words.unicodeScalars.contains(where: isRightToLeft) else { return (words, "") }
        var cut = place(in: words, ending)
        while cut > words.startIndex, words[words.index(before: cut)].isWhitespace { cut = words.index(before: cut) }
        guard cut > words.startIndex else { return (words, "") }
        return (String(words[..<cut]), String(words[cut...]))
    }

    private nonisolated static func place(in words: String, _ ending: Ending) -> String.Index {
        switch ending {
        case .words:
            return last(endOfWords, of: words)
        case let .from(mark):
            guard let mark = words.range(of: mark, options: .backwards)?.lowerBound, mark > words.startIndex,
                  fits(words[mark...], longestName) else { return last(endOfName, of: words) }
            return mark
        case .automatic:
            break
        }
        let hasSpace = words.contains(where: \.isWhitespace)
        if words.contains("://") || (!hasSpace && words.contains("@")) { return last(endOfName, of: words) }
        guard let slash = words.dropLast().lastIndex(where: { $0 == "/" || $0 == "\\" }), slash > words.startIndex else {
            return last(isFileName(words) ? endOfName : endOfWords, of: words)
        }
        let name = words[words.index(after: slash)...]
        if hasSpace, fits(name, shortestName - 1) { return last(endOfWords, of: words) }
        return fits(name, longestName) ? slash : last(endOfName, of: words)
    }

    private nonisolated static func isFileName(_ words: String) -> Bool {
        guard let dot = words.lastIndex(of: "."), dot > words.startIndex else { return false }
        let kind = words[words.index(after: dot)...]
        return !kind.isEmpty && kind.count <= 10 && kind.allSatisfy { $0.isLetter || $0.isNumber }
    }

    private nonisolated static func fits(_ words: Substring, _ limit: Int) -> Bool {
        var room = limit
        for character in words {
            room -= columns(character)
            if room < 0 { return false }
        }
        return true
    }

    private nonisolated static func last(_ limit: Int, of words: String) -> String.Index {
        var cut = words.endIndex, room = limit
        while cut > words.startIndex {
            let before = words.index(before: cut)
            room -= columns(words[before])
            guard room >= 0 else { break }
            cut = before
        }
        return cut
    }

    private nonisolated static func columns(_ character: Character) -> Int {
        character.unicodeScalars.contains { $0.value >= 0x1100 } ? 2 : 1
    }

    private nonisolated static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        (0x590...0x8FF).contains(scalar.value) || (0xFB1D...0xFDFF).contains(scalar.value) || (0xFE70...0xFEFF).contains(scalar.value)
    }
}
