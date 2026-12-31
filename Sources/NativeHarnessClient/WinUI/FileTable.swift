import Foundation
import UWP
import WinUI

@MainActor
enum FileTable {
    private nonisolated static let rowsInStep = 100
    private nonisolated static let cellsInStep = 4_000
    private nonisolated static let cellsAtOnce = 300
    private nonisolated static let cellsInPart = 120
    fileprivate static let cellPadding = Thickness(left: 6, top: 4, right: 8, bottom: 4)

    static func make(_ table: DelimitedFilePreview, name: String) -> (view: FrameworkElement, scroller: ScrollViewer?) {
        guard table.columnCount > 0 else {
            return (SidePanelParts.emptyState(title: L10n.string("No table data"), detail: nil, glyph: "\u{E80A}"), nil)
        }
        let cells = FileTableCells(table), widths = cells.widths(), head = columns(widths)
        let steps = rowSteps(columns: table.columnCount), below = FileTableColumns(widths)
        let rows = FileTableRows(cells, columns: below, inPart: rowsInPart(columns: table.columnCount))
        for (index, width) in widths.enumerated() { addHead(index, width: width, of: cells, to: head, over: below) }
        let page = StackPanel()
        page.children.append(rows.view)
        FilePreviews.extend(page, by: steps.step, atOnce: steps.atOnce, of: table.rows.count) { rows.add($0) }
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

    nonisolated static func rowsInPart(columns: Int) -> Int { max(1, min(rowsInStep, cellsInPart / columns)) }

    nonisolated static func place(of row: Int, inPart size: Int) -> (part: Int, row: Int) { (row / size, row % size) }

    static func framed(_ table: DelimitedFilePreview) -> Border {
        let frame = Border()
        frame.maxHeight = 440
        frame.cornerRadius = ConversationStyle.corners(6)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = make(table, name: L10n.string("Table")).view
        return frame
    }

    fileprivate static func columns(_ widths: [Double]) -> Grid {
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

    private static func addHead(_ index: Int, width: Double, of cells: FileTableCells, to head: Grid,
                                over below: FileTableColumns) {
        guard let shown = head.columnDefinitions.getAt(UInt32(index)) else { return }
        let cell = Border()
        cell.padding = cellPadding
        cell.child = cells.header(index)
        let grip = cells.grip(for: shown, width: width) { wanted in
            shown.width = SidebarStyle.pixels(wanted)
            below.resize(index, to: wanted)
        }
        for part in [cell, grip] {
            try? Grid.setColumn(part, Int32(index))
            head.children.append(part)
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

@MainActor
private final class FileTableColumns {
    private var widths: [Double]
    private var parts: [[ColumnDefinition]] = []

    init(_ widths: [Double]) { self.widths = widths }

    func resize(_ column: Int, to width: Double) {
        widths[column] = width
        for part in parts where part.indices.contains(column) { part[column].width = SidebarStyle.pixels(width) }
    }

    func part() -> Grid {
        let part = FileTable.columns(widths)
        parts.append(part.columnDefinitions.compactMap(\.self))
        for index in widths.indices {
            let line = Border()
            line.width = 1
            line.horizontalAlignment = .right
            line.background = WindowsTheme.separator.brush
            try? Grid.setColumn(line, Int32(index))
            try? Grid.setRowSpan(line, 1_000_000)
            part.children.append(line)
        }
        return part
    }
}

@MainActor
private final class FileTableRows {
    let view = StackPanel()
    private let cells: FileTableCells
    private let inPart: Int
    private let columns: FileTableColumns
    private var parts: [Grid] = []

    init(_ cells: FileTableCells, columns: FileTableColumns, inPart: Int) {
        self.cells = cells
        self.columns = columns
        self.inPart = inPart
        view.background = ConversationStyle.clear.brush
    }

    func add(_ index: Int) {
        let place = FileTable.place(of: index, inPart: inPart)
        while parts.count <= place.part { addPart() }
        let part = parts[place.part], row = RowDefinition()
        row.height = SidebarStyle.auto
        part.rowDefinitions.append(row)
        let words = cells.row(index)
        if index % 2 == 1 {
            let stripe = Border()
            stripe.background = WindowsTheme.subtleFill.brush
            try? Grid.setRow(stripe, Int32(place.row))
            try? Grid.setColumnSpan(stripe, Int32(words.count + 1))
            part.children.append(stripe)
        }
        for (column, block) in words.enumerated() {
            block.maxLines = 1
            block.margin = FileTable.cellPadding
            try? Grid.setRow(block, Int32(place.row))
            try? Grid.setColumn(block, Int32(column))
            part.children.append(block)
        }
    }

    private func addPart() {
        let part = columns.part()
        part.background = ConversationStyle.clear.brush
        ScreenReader.gather(part)
        FileTableCells.offerCopy(on: part, from: parts.count * inPart, of: cells)
        parts.append(part)
        view.children.append(part)
    }
}
