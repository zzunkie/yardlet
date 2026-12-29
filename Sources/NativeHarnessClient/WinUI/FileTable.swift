import Foundation
import UWP
import WinUI

@MainActor
enum FileTable {
    private nonisolated static let rowsInStep = 100
    private nonisolated static let cellsInStep = 4_000
    private nonisolated static let cellsAtOnce = 300
    private static let cellPadding = Thickness(left: 6, top: 4, right: 8, bottom: 4)

    static func make(_ table: DelimitedFilePreview, name: String) -> (view: FrameworkElement, scroller: ScrollViewer?) {
        guard table.columnCount > 0 else {
            return (SidePanelParts.emptyState(title: L10n.string("No table data"), detail: nil, glyph: "\u{E80A}"), nil)
        }
        let cells = FileTableCells(table), widths = cells.widths(), head = columns(widths), rows = columns(widths)
        for (index, width) in widths.enumerated() { addHead(index, width: width, of: cells, to: head, over: rows) }
        addLines(to: rows, count: widths.count)
        rows.background = ConversationStyle.clear.brush
        FileTableCells.offerCopy(on: rows, of: cells)
        let page = StackPanel()
        page.children.append(rows)
        let steps = rowSteps(columns: table.columnCount)
        FilePreviews.extend(page, by: steps.step, atOnce: steps.atOnce, of: table.rows.count) { index in
            addRow(index, of: cells, to: rows)
        }
        let scroller = FilePreviews.scroller(page, name: name, sideways: true)
        scroller.viewChanged.addHandler { sender, _ in
            guard let sender = sender as? ScrollViewer, head.margin.left != -sender.horizontalOffset else { return }
            head.margin = Thickness(left: -sender.horizontalOffset, top: 0, right: 0, bottom: 0)
        }
        let view = Grid()
        for (index, part) in ([band(head), scroller] as [FrameworkElement]).enumerated() {
            let row = RowDefinition()
            row.height = index == 0 ? SidebarStyle.auto : SidebarStyle.star
            view.rowDefinitions.append(row)
            try? Grid.setRow(part, Int32(index))
            view.children.append(part)
        }
        view.gotFocus.addHandler { _, args in
            withExtendedLifetime(cells) {
                guard let button = args?.originalSource as? Button, let cell = button.parent as? Border,
                      let column = try? Grid.getColumn(cell) else { return }
                reveal(Int(column), of: head, in: scroller)
            }
        }
        return (view, scroller)
    }

    nonisolated static func rowSteps(columns: Int) -> (step: Int, atOnce: Int) {
        let step = max(10, min(rowsInStep, cellsInStep / columns))
        return (step, max(1, min(step, cellsAtOnce / columns)))
    }

    static func framed(_ table: DelimitedFilePreview) -> Border {
        let frame = Border()
        frame.maxHeight = 440
        frame.cornerRadius = ConversationStyle.corners(6)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = make(table, name: L10n.string("Table")).view
        return frame
    }

    private static func columns(_ widths: [Double]) -> Grid {
        let grid = Grid()
        SidebarStyle.columns(grid, widths.map { SidebarStyle.pixels($0) } + [SidebarStyle.star])
        return grid
    }

    private static func band(_ head: Grid) -> Border {
        let line = ConversationStyle.row([head]), band = Border()
        band.background = WindowsTheme.subtleFill.brush
        band.borderBrush = WindowsTheme.separator.brush
        band.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        band.child = line
        band.sizeChanged.addHandler { sender, change in
            guard let size = change?.newSize else { return }
            let shape = RectangleGeometry()
            shape.rect = .init(x: 0, y: 0, width: size.width, height: size.height)
            (sender as? Border)?.clip = shape
        }
        return band
    }

    private static func addHead(_ index: Int, width: Double, of cells: FileTableCells, to head: Grid, over rows: Grid) {
        guard let shown = head.columnDefinitions.getAt(UInt32(index)), let below = rows.columnDefinitions.getAt(UInt32(index))
        else { return }
        let cell = Border()
        cell.padding = cellPadding
        cell.child = cells.header(index)
        for part in [cell, cells.grip(for: [shown, below], width: width)] {
            try? Grid.setColumn(part, Int32(index))
            head.children.append(part)
        }
    }

    private static func addLines(to rows: Grid, count: Int) {
        for index in 0..<count {
            let line = Border()
            line.width = 1
            line.horizontalAlignment = .right
            line.background = WindowsTheme.separator.brush
            try? Grid.setColumn(line, Int32(index))
            try? Grid.setRowSpan(line, 1_000_000)
            rows.children.append(line)
        }
    }

    private static func addRow(_ index: Int, of cells: FileTableCells, to rows: Grid) {
        let row = RowDefinition()
        row.height = SidebarStyle.auto
        rows.rowDefinitions.append(row)
        let words = cells.row(index)
        if index % 2 == 1 {
            let stripe = Border()
            stripe.background = WindowsTheme.subtleFill.brush
            try? Grid.setRow(stripe, Int32(index))
            try? Grid.setColumnSpan(stripe, Int32(words.count + 1))
            rows.children.append(stripe)
        }
        for (column, block) in words.enumerated() {
            block.maxLines = 1
            block.margin = cellPadding
            try? Grid.setRow(block, Int32(index))
            try? Grid.setColumn(block, Int32(column))
            rows.children.append(block)
        }
    }

    private static func reveal(_ column: Int, of head: Grid, in scroller: ScrollViewer) {
        let widths = head.columnDefinitions.map { $0?.actualWidth ?? 0 }
        guard widths.indices.contains(column) else { return }
        let left = widths[..<column].reduce(0, +), right = left + widths[column]
        let from = scroller.horizontalOffset, room = scroller.viewportWidth
        guard left < from || right > from + room else { return }
        _ = try? scroller.changeView(left < from ? left : min(left, right - room), nil, nil, true)
    }
}
