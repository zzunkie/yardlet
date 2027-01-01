import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ShownAnswerTable {
    var now: AnswerTable

    init(_ table: AnswerTable) {
        now = table
    }
}

@MainActor
struct AnswerTable {
    let headers: [TranscriptInlineContent]
    let rows: [[TranscriptInlineContent]]
    let alignments: [TranscriptTableAlignment]

    var columnCount: Int { max(headers.count, rows.map(\.count).max() ?? 0) }

    @discardableResult
    func copy(tells: Bool = true) -> Bool {
        ConversationStyle.copy(TranscriptTableCopy.markdown(headers: headers, rows: rows, alignments: alignments),
                               html: TranscriptTableCopy.html(headers: headers, rows: rows), tells: tells)
    }

    static func actions(of table: ShownAnswerTable, on card: Border, links: ConversationLinks) -> UIElement {
        let area = Grid()
        area.background = ConversationStyle.clear.brush
        area.children.append(card)
        let copyMark = ConversationStyle.icon(ConversationStyle.Glyph.copy, size: 11)
        let copy = Self.button(copyMark, L10n.string("Copy table"))
        let copied = CopyFeedback(L10n.string("Copy table"), mark: copyMark)
        copy.click.addHandler { sender, _ in copied.show(table.now.copy(tells: false), on: sender as? Button) }
        let expand = Self.button(ConversationStyle.icon("\u{E740}", size: 11), L10n.string("Expand table"))
        expand.click.addHandler { sender, _ in
            if let button = sender as? FrameworkElement { table.now.expand(over: button, links: links) }
        }
        let buttons = Border()
        buttons.background = WindowsTheme.elevated.brush
        buttons.borderBrush = WindowsTheme.separator.brush
        buttons.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        buttons.cornerRadius = ConversationStyle.corners(6)
        buttons.padding = Thickness(left: 3, top: 3, right: 3, bottom: 3)
        buttons.margin = Thickness(left: 6, top: 6, right: 6, bottom: 6)
        buttons.horizontalAlignment = .right
        buttons.verticalAlignment = .top
        buttons.child = ConversationStyle.row([copy, expand], spacing: 2)
        area.children.append(buttons)
        ConversationStyle.revealOnHover(buttons, in: area)
        card.contextRequested.addHandler { sender, args in
            guard let card = sender as? Border, let args else { return }
            args.handled = true
            let menu = DesignMenus.menu(of: .conversation)
            menu.items.append(TaskActions.item(L10n.string("Copy table")) { table.now.copy() })
            menu.items.append(TaskActions.item(L10n.string("Expand table")) { table.now.expand(over: card, links: links) })
            let options = FlyoutShowOptions()
            var point = Point(x: 0, y: 0)
            if (try? args.tryGetPosition(card, &point)) == true { options.position = point }
            try? menu.showAt(card, options)
        }
        return area
    }

    static func menuActions(of table: ShownAnswerTable, links: ConversationLinks) -> [TextMenu.Action] {
        [.init(title: L10n.string("Copy table")) { _ in table.now.copy() },
         .init(title: L10n.string("Expand table")) { table.now.expand(over: $0, links: links) }]
    }

    private static func button(_ mark: FontIcon, _ name: String) -> Button {
        mark.horizontalAlignment = .center
        let slot = Border()
        slot.width = 22
        slot.height = 22
        slot.child = mark
        let button = ConversationStyle.plainButton(slot, name: name) {}
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        try? ToolTipService.setToolTip(button, name)
        return button
    }

    private func expand(over owner: FrameworkElement, links: ConversationLinks) {
        guard let root = owner.xamlRoot else { return }
        let dialog = ContentDialog()
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.width = min(860, max(320, Double(root.size.width) - 160))
        scroller.maxHeight = min(560, max(200, Double(root.size.height) - 260))
        scroller.content = MarkdownView.wide(self, links: links)
        try? AutomationProperties.setName(scroller, L10n.string("Table"))
        dialog.title = L10n.string("Table")
        dialog.content = scroller
        dialog.primaryButtonText = L10n.string("Copy table")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .close
        dialog.place(over: root)
        dialog.primaryButtonClick.addHandler { dialog, args in
            args?.cancel = true
            DialogCopy.tell(copy(tells: false), on: dialog, titled: L10n.string("Copy table"))
        }
        Task { _ = try? await dialog.showAsync()?.get() }
    }
}

@MainActor
final class FileTableCells {
    static let narrowest = 72.0
    static let widest = 320.0
    private static let rowsMeasured = 200
    private static let cellsWritten = 500

    private let table: DelimitedFilePreview
    private var order: [Int]?
    private var shown: [(words: [String], blocks: [TextBlock])] = []
    private var marks: [Int: FontIcon] = [:]
    private var headers: [Int: Button] = [:]
    private var grips: [SidePanelGrip] = []
    private var sorted: (column: Int, ascending: Bool)?
    private var sorting: Task<Void, Never>?

    init(_ table: DelimitedFilePreview) {
        self.table = table
    }

    static func title(of table: DelimitedFilePreview, column: Int) -> String {
        let title = table.headers.indices.contains(column) ? table.headers[column] : ""
        return title.isEmpty ? L10n.format("Column %d", column + 1) : String(title.prefix(160))
    }

    nonisolated static func longest(in table: DelimitedFilePreview, column: Int, rows: Int) -> String {
        (0..<min(rows, table.rows.count)).map { String(table.cell(row: $0, column: column).prefix(160)) }
            .max { $0.displayColumns < $1.displayColumns } ?? ""
    }

    func widths() -> [Double] {
        let words = ConversationStyle.text("", size: 12, wraps: false)
        let heading = ConversationStyle.text("", size: 12, semibold: true, wraps: false)
        func width(of text: String, in block: TextBlock) -> Double {
            block.text = text
            try? block.measure(.init(width: .infinity, height: .infinity))
            return Double(block.desiredSize.width) + 1
        }
        return (0..<table.columnCount).map { column in
            let title = width(of: Self.title(of: table, column: column), in: heading) + 13
            let longest = width(of: Self.longest(in: table, column: column, rows: Self.rowsMeasured), in: words)
            return min(Self.widest, max(Self.narrowest, (max(title, longest) + 16).rounded(.up)))
        }
    }

    func row(_ index: Int) -> [TextBlock] {
        let words = words(inRow: index)
        let blocks = words.map { words in
            let block = ConversationStyle.text(words, size: 12, wraps: false)
            if Self.needsTip(words) { try? ToolTipService.setToolTip(block, words) }
            return block
        }
        shown.append((words, blocks))
        return blocks
    }

    func header(_ column: Int) -> Button {
        let title = Self.title(of: table, column: column)
        let mark = ConversationStyle.icon(ConversationStyle.Glyph.chevronUp, size: 8)
        mark.visibility = .collapsed
        marks[column] = mark
        let words = ConversationStyle.text(title, size: 12, semibold: true, selectable: false, wraps: false)
        let content = Grid()
        content.columnSpacing = 5
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        content.children.append(words)
        try? Grid.setColumn(mark, 1)
        content.children.append(mark)
        let button = ConversationStyle.plainButton(content, name: title) { [weak self] in self?.sort(by: column) }
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        headers[column] = button
        return button
    }

    func grip(for column: ColumnDefinition, width: Double, resize: @escaping @MainActor (Double) -> Void) -> Border {
        let grip = SidePanelGrip(in: nil, name: L10n.string("Resize column"), growsRight: true)
        grip.width = { column.actualWidth }
        grip.onDrag = { resize(max(Self.narrowest, $0)) }
        grip.onReset = { resize(width) }
        grip.view.horizontalAlignment = .right
        grips.append(grip)
        return grip.view
    }

    func shownValue(row: Int, column: Int) -> String? {
        shown.indices.contains(row) && shown[row].words.indices.contains(column) ? shown[row].words[column] : nil
    }

    private func words(inRow row: Int) -> [String] {
        (0..<table.columnCount).map { table.cell(row: order?[row] ?? row, column: $0) }
    }

    private static func needsTip(_ words: String) -> Bool { words.count > 40 }

    private func write(_ row: Int) {
        let next = words(inRow: row), old = shown[row].words
        shown[row].words = next
        for (column, block) in shown[row].blocks.enumerated() where next[column] != old[column] {
            block.text = next[column]
            guard Self.needsTip(next[column]) || Self.needsTip(old[column]) else { continue }
            try? ToolTipService.setToolTip(block, Self.needsTip(next[column]) ? next[column] : nil)
        }
    }

    private func sort(by column: Int) {
        let ascending = sorted?.column == column ? !(sorted?.ascending ?? false) : true
        sorted = (column, ascending)
        sorting?.cancel()
        sorting = Task { [table] in
            let order = await Task.detached(priority: .userInitiated) {
                table.rowOrder(column: column, ascending: ascending)
            }.value
            guard !Task.isCancelled else { return }
            await self.show(order, sortedBy: column, ascending: ascending)
        }
    }

    private func show(_ order: [Int], sortedBy column: Int, ascending: Bool) async {
        self.order = order
        for (index, mark) in marks {
            mark.visibility = index == column ? .visible : .collapsed
            mark.glyph = ascending ? ConversationStyle.Glyph.chevronUp : ConversationStyle.Glyph.chevronDown
        }
        for (index, header) in headers {
            let status = index == column ? L10n.string(ascending ? "Sorted ascending" : "Sorted descending") : ""
            try? AutomationProperties.setItemStatus(header, status)
        }
        let atOnce = max(1, Self.cellsWritten / table.columnCount)
        for row in shown.indices {
            if row > 0, row.isMultiple(of: atOnce) {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
            }
            write(row)
        }
    }

    static func offerCopy(on grid: Grid, from first: Int, of cells: FileTableCells) {
        grid.contextRequested.addHandler { sender, args in
            guard let grid = sender as? Grid, let args else { return }
            var point = Point(x: 0, y: 0)
            guard (try? args.tryGetPosition(grid, &point)) == true,
                  let column = index(at: Double(point.x), in: grid.columnDefinitions.map { $0?.actualWidth ?? 0 }),
                  let row = index(at: Double(point.y), in: grid.rowDefinitions.map { $0?.actualHeight ?? 0 }),
                  let words = cells.shownValue(row: first + row, column: column)
            else { return }
            args.handled = true
            let menu = DesignMenus.menu(of: .conversation)
            menu.items.append(TaskActions.item(L10n.string("Copy cell")) {
                ConversationStyle.copy(words)
            })
            let options = FlyoutShowOptions()
            options.position = point
            try? menu.showAt(grid, options)
        }
    }

    nonisolated static func index(at place: Double, in sizes: [Double]) -> Int? {
        guard place >= 0 else { return nil }
        var end = 0.0
        for (index, size) in sizes.enumerated() {
            end += size
            if place < end { return index }
        }
        return nil
    }
}
