import Foundation
import UWP
import WinUI

@MainActor
final class MarkdownTable {
    private struct Row {
        let cells: [TranscriptInlineContent]
        let isHeader: Bool
        var widths: [CGFloat] = []
        var words: [CGFloat]?
    }

    private static let inset: Double = 10
    private static let widestWhenOpened: CGFloat = 520

    let view = StackPanel()
    private let partSize: Int
    private var parts: [Grid] = []
    private let table: ShownAnswerTable
    private let tone: ConversationStyle.Tone
    private let place: MarkdownView.Place
    private let actions: [TextMenu.Action]
    private var rows: [Row] = []
    private var fitted: [CGFloat] = []
    private var width: CGFloat?

    init(_ table: AnswerTable, tone: ConversationStyle.Tone, at place: MarkdownView.Place) {
        let shown = ShownAnswerTable(table)
        self.table = shown
        self.tone = tone
        self.place = place
        actions = place.texts == nil ? [] : AnswerTable.menuActions(of: shown, links: place.links)
        partSize = FileTable.rowsInPart(columns: max(1, table.columnCount))
        view.padding = Thickness(left: Self.inset, top: Self.inset, right: Self.inset, bottom: Self.inset)
        view.spacing = Double(TranscriptTableWidths.rowSpacing)
        view.horizontalAlignment = .left
        fitted = Array(repeating: 0, count: table.columnCount)
        showRows()
    }

    func card() -> UIElement {
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .disabled
        scroller.verticalScrollMode = .disabled
        scroller.content = view
        scroller.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self.width = CGFloat(change.newSize.width)
            self.fit()
        }
        let card = Border()
        card.background = WindowsTheme.subtleFill.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(8)
        card.child = EdgeFade.area(scroller, [.left, .right], length: 32, on: .block)
        return AnswerTable.actions(of: table, on: card, links: place.links)
    }

    func show(_ block: TranscriptMarkdownBlock) -> Bool {
        guard case let .table(headers, rows, alignments) = block else { return false }
        let next = AnswerTable(headers: headers, rows: rows, alignments: alignments)
        guard next.alignments == table.now.alignments, next.columnCount == table.now.columnCount else { return false }
        table.now = next
        showRows()
        fit()
        return true
    }

    func fitWhenOpened() {
        set(content.map { min($0, Self.widestWhenOpened) })
    }

    private func showRows() {
        let next = [table.now.headers] + table.now.rows
        let same = zip(next, rows).prefix { $0 == $1.cells }.count
        if same < rows.count {
            for row in rows[same...].reversed() {
                guard let part = parts.last else { break }
                for _ in row.cells { part.children.removeAtEnd() }
                part.rowDefinitions.removeAtEnd()
                guard part.rowDefinitions.size == 0 else { continue }
                view.children.removeAtEnd()
                parts.removeLast()
            }
            rows.removeSubrange(same...)
            place.texts?.remove(under: place.path, from: same)
        }
        for cells in next.dropFirst(same) { append(cells) }
    }

    private func append(_ cells: [TranscriptInlineContent]) {
        let index = rows.count, spot = FileTable.place(of: index, inPart: partSize)
        if spot.part == parts.count { addPart() }
        let grid = parts[spot.part]
        var shown = Row(cells: cells, isHeader: index == 0)
        let row = RowDefinition()
        row.height = GridLength(value: 0, gridUnitType: .auto)
        grid.rowDefinitions.append(row)
        for (column, cell) in cells.enumerated() {
            let text = text(cell, row: index, column: column)
            shown.widths.append(Self.width(of: text))
            let holder = Border()
            if shown.isHeader {
                holder.padding = Thickness(left: 0, top: 0, right: 0, bottom: 8)
                holder.borderBrush = WindowsTheme.separator.brush
                holder.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
            }
            holder.child = text
            try? Grid.setRow(holder, Int32(spot.row))
            try? Grid.setColumn(holder, Int32(column))
            grid.children.append(holder)
        }
        rows.append(shown)
    }

    private func addPart() {
        let part = Grid()
        part.columnSpacing = Double(TranscriptTableWidths.columnSpacing)
        part.rowSpacing = Double(TranscriptTableWidths.rowSpacing)
        part.horizontalAlignment = .left
        for width in fitted {
            let column = ColumnDefinition()
            column.width = GridLength(value: Double(width), gridUnitType: width > 0 ? .pixel : .auto)
            part.columnDefinitions.append(column)
        }
        ScreenReader.gather(part)
        parts.append(part)
        view.children.append(part)
    }

    private func text(_ cell: TranscriptInlineContent, row: Int, column: Int) -> TextBlock {
        let prose = MarkdownProse(cell, size: ConversationStyle.calloutSize, tone: tone, links: place.links)
        let text = prose.block, placed = prose.links
        if let texts = place.texts {
            texts.add(text, at: .cell(place.path, row: row == 0 ? nil : row - 1, column: column),
                      showing: cell.plainText, links: placed, actions: actions, part: .init(isShown: place.isShown),
                      unfold: place.unfold)
        } else {
            if !placed.isEmpty { TextMenu.offer(on: text, links: placed) }
            WholeWords.offerCopy(on: text)
        }
        let alignments = table.now.alignments
        text.textAlignment = switch alignments.indices.contains(column) ? alignments[column] : .leading {
        case .leading: .detectFromContent
        case .center: .center
        case .trailing: .right
        }
        if row == 0 { text.fontWeight = UWP.FontWeight(weight: 600) }
        text.margin = Thickness(left: 0, top: 0, right: 0, bottom: -ConversationStyle.spaceBelow(ConversationStyle.calloutSize))
        return text
    }

    private var content: [CGFloat] { widest(rows.map(\.widths)) }

    private var words: [CGFloat] {
        for (index, row) in rows.enumerated() where row.words == nil {
            rows[index].words = row.cells.map { Self.longestWord(in: $0, isHeader: row.isHeader) }
        }
        return widest(rows.map { $0.words ?? [] })
    }

    private func widest(_ rows: [[CGFloat]]) -> [CGFloat] {
        rows.reduce(into: Array(repeating: 0, count: fitted.count)) { widest, row in
            for (column, width) in row.enumerated() { widest[column] = max(widest[column], width) }
        }
    }

    private func fit() {
        guard let width else { return }
        let content = content
        let available = width - 2 * CGFloat(Self.inset) - TranscriptTableWidths.spacing(content.count)
        if content.reduce(0, +) <= available {
            set(content)
        } else if TranscriptTableWidths.fits(content: content, available: available) {
            set(TranscriptTableWidths.fitting(content: content, words: words, available: available))
        } else {
            set(TranscriptTableWidths.scrolling(content: content, words: words))
        }
    }

    private func set(_ widths: [CGFloat]) {
        for (index, width) in widths.enumerated() where width != fitted[index] {
            for part in parts {
                part.columnDefinitions.getAt(UInt32(index))?.width = GridLength(value: Double(width), gridUnitType: .pixel)
            }
        }
        fitted = widths
    }

    private static func longestWord(in cell: TranscriptInlineContent, isHeader: Bool) -> CGFloat {
        let words = cell.plainText.split(whereSeparator: \.isWhitespace)
        func room(_ word: Substring) -> Int { word.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } }
        guard let longest = words.max(by: { room($0) < room($1) }) else { return 0 }
        return width(of: ConversationStyle.text(String(longest), size: ConversationStyle.calloutSize, semibold: isHeader))
    }

    private static func width(of text: TextBlock) -> CGFloat {
        try? text.measure(.init(width: .infinity, height: .infinity))
        return CGFloat(text.desiredSize.width).rounded(.up) + 1
    }
}
