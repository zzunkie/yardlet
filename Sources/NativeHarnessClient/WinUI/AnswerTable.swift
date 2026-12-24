import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
struct AnswerTable {
    let headers: [TranscriptInlineContent]
    let rows: [[TranscriptInlineContent]]
    let alignments: [TranscriptTableAlignment]

    @discardableResult
    func copy() -> Bool {
        ConversationStyle.copy(TranscriptTableCopy.markdown(headers: headers, rows: rows, alignments: alignments),
                               html: TranscriptTableCopy.html(headers: headers, rows: rows))
    }

    func actions(on card: Border, links: ConversationLinks) -> UIElement {
        let area = Grid()
        area.background = ConversationStyle.clear.brush
        area.children.append(card)
        let copy = Self.button(ConversationStyle.Glyph.copy, L10n.string("Copy table"))
        let copied = CopiedMark()
        copy.click.addHandler { sender, _ in
            if self.copy() { copied.show(on: sender as? Button) }
        }
        let expand = Self.button("\u{E740}", L10n.string("Expand table"))
        expand.click.addHandler { sender, _ in
            if let button = sender as? FrameworkElement { self.expand(over: button, links: links) }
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
            let menu = MenuFlyout()
            menu.items.append(TaskActions.item(L10n.string("Copy table")) { self.copy() })
            menu.items.append(TaskActions.item(L10n.string("Expand table")) { self.expand(over: card, links: links) })
            let options = FlyoutShowOptions()
            var point = Point(x: 0, y: 0)
            if (try? args.tryGetPosition(card, &point)) == true { options.position = point }
            try? menu.showAt(card, options)
        }
        return area
    }

    private static func button(_ glyph: String, _ name: String) -> Button {
        let mark = ConversationStyle.icon(glyph, size: 11)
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
        dialog.primaryButtonClick.addHandler { _, args in
            args?.cancel = true
            self.copy()
        }
        Task { _ = try? await dialog.showAsync()?.get() }
    }

    @MainActor
    private final class CopiedMark {
        private var shown = 0

        func show(on button: Button?) {
            guard let mark = (button?.content as? Border)?.child as? FontIcon else { return }
            mark.glyph = ConversationStyle.Glyph.check
            shown += 1
            let current = shown
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if current == shown { mark.glyph = ConversationStyle.Glyph.copy }
            }
        }
    }
}

@MainActor
final class FileTableCells {
    static let narrowest = 72.0
    static let widest = 320.0

    private let table: DelimitedFilePreview
    private var order: [Int]?
    private var shown: [[TextBlock]] = []
    private var marks: [Int: FontIcon] = [:]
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

    func row(_ index: Int) -> [TextBlock] {
        let cells = (0..<table.columnCount).map { column in
            let block = ConversationStyle.text("", size: 12, wraps: false)
            put(value(row: index, column: column), in: block)
            return block
        }
        shown.append(cells)
        return cells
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
        let button = ConversationStyle.plainButton(content, name: title) { self.sort(by: column) }
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        return button
    }

    func grip(for column: ColumnDefinition) -> Border {
        let grip = SidePanelGrip(in: nil, name: L10n.string("Resize column"), growsRight: true)
        grip.width = { column.actualWidth }
        grip.onDrag = {
            column.maxWidth = .infinity
            column.width = SidebarStyle.pixels(max(Self.narrowest, $0))
        }
        grip.onReset = {
            column.width = SidebarStyle.auto
            column.maxWidth = Self.widest
        }
        grip.view.horizontalAlignment = .right
        grips.append(grip)
        return grip.view
    }

    func value(row: Int, column: Int) -> String {
        table.cell(row: order?[row] ?? row, column: column)
    }

    private func put(_ words: String, in block: TextBlock) {
        block.text = words
        try? ToolTipService.setToolTip(block, words.count > 40 ? words : nil)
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
            self.show(order, sortedBy: column, ascending: ascending)
        }
    }

    private func show(_ order: [Int], sortedBy column: Int, ascending: Bool) {
        self.order = order
        for (row, cells) in shown.enumerated() {
            for (column, block) in cells.enumerated() { put(value(row: row, column: column), in: block) }
        }
        for (index, mark) in marks {
            mark.visibility = index == column ? .visible : .collapsed
            mark.glyph = ascending ? ConversationStyle.Glyph.chevronUp : ConversationStyle.Glyph.chevronDown
        }
    }

    static func offerCopy(on grid: Grid, of cells: FileTableCells) {
        grid.contextRequested.addHandler { sender, args in
            guard let grid = sender as? Grid, let args else { return }
            var point = Point(x: 0, y: 0)
            guard (try? args.tryGetPosition(grid, &point)) == true,
                  let column = index(at: Double(point.x), in: grid.columnDefinitions.map { $0?.actualWidth ?? 0 }),
                  let row = index(at: Double(point.y), in: grid.rowDefinitions.map { $0?.actualHeight ?? 0 }), row > 0
            else { return }
            args.handled = true
            let menu = MenuFlyout()
            menu.items.append(TaskActions.item(L10n.string("Copy cell")) {
                ConversationStyle.copy(cells.value(row: row - 1, column: column))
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
