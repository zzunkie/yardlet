import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum FilePreviews {
    static let entriesAtOnce = 200
    static let rowsAtOnce = 100

    static func loading() -> FrameworkElement {
        let ring = ConversationStyle.spinner(size: 16)
        ring.horizontalAlignment = .center
        try? AutomationProperties.setName(ring, L10n.string("Loading…"))
        return ring
    }

    static func image(_ url: URL, in workspace: URL? = nil, name: String,
                      ready: @escaping @MainActor (WinUI.Control) -> Void = { _ in },
                      unavailable: @escaping @MainActor () -> UIElement) -> UIElement {
        let reading = AnswerPictureReading.of(url, in: workspace, isLarge: true)
        let place = Border()
        place.padding = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        fill(place, reading, url, name: name, ready: ready, unavailable: unavailable)
        if case .reading = reading.state {
            reading.follow { fill(place, reading, url, name: name, ready: ready, unavailable: unavailable) }
        }
        return place
    }

    private static func fill(_ place: Border, _ reading: AnswerPictureReading, _ url: URL, name: String,
                             ready: @MainActor (WinUI.Control) -> Void, unavailable: @MainActor () -> UIElement) {
        switch reading.state {
        case .reading: place.child = loading()
        case .failed: place.child = unavailable()
        case let .shown(bitmap, size):
            let picture = ConversationPicture(key: url.absoluteString, name: name, source: .url(url))
            let button = AnswerPictures.button(bitmap, picture) { root in ImageViewer.open([ImageViewer.Item(picture)], over: root) }
            button.maxWidth = Double(size.width)
            button.maxHeight = Double(size.height)
            button.horizontalAlignment = .center
            button.verticalAlignment = .center
            button.previewKeyDown.addHandler { _, args in
                guard let args, args.key == .c, ComposerKeys.isControlDown else { return }
                args.handled = true
                Task { if let data = await picture.originalData() { await ImageActions.copy(data) } }
            }
            place.child = button
            ready(button)
        }
    }

    static func film(_ url: URL, name: String, unavailable: @escaping @MainActor () -> UIElement) -> UIElement {
        let place = Border()
        place.child = loading()
        Task {
            guard let file = try? await StorageFile.getFileFromPathAsync(url.nativePath)?.get(),
                  let source = try? MediaSource.createFromStorageFile(file) else {
                place.child = unavailable()
                return
            }
            let player = MediaPlayerElement()
            player.autoPlay = false
            player.areTransportControlsEnabled = true
            player.source = source
            player.margin = Thickness(left: 16, top: 16, right: 16, bottom: 16)
            player.loaded.addHandler { sender, _ in
                guard let player = sender as? MediaPlayerElement, player.source == nil else { return }
                player.source = try? MediaSource.createFromStorageFile(file)
            }
            player.unloaded.addHandler { sender, _ in
                guard let player = sender as? MediaPlayerElement, !player.isLoaded else { return }
                player.source = nil
            }
            try? AutomationProperties.setName(player, name)
            place.child = player
            QAEventLog.shared.write("files film: \(name)")
        }
        return place
    }

    static func markdown(_ file: WorkspaceMarkdownFile, name: String, links: ConversationLinks) -> ScrollViewer {
        let page = StackPanel()
        page.maxWidth = 760
        page.padding = Thickness(left: 24, top: 16, right: 24, bottom: 40)
        if !file.frontMatter.isEmpty { page.children.append(frontMatter(file.frontMatter)) }
        let entries = StackPanel()
        page.children.append(entries)
        extend(page, by: entriesAtOnce, of: file.entries.count) { index in
            let element = MarkdownView.pageElement(file.entries[index], links: links)
            element?.margin = Thickness(left: 0, top: index == 0 ? 0 : spacing(before: index, in: file.entries), right: 0, bottom: 0)
            if let element { entries.children.append(element) }
        }
        return scroller(page, name: name, sideways: false)
    }

    private static func spacing(before index: Int, in entries: [WorkspaceMarkdownFile.Entry]) -> Double {
        switch entries[index] {
        case let .block(.heading(level, _), _): return [1: 34, 2: 30, 3: 24][level] ?? 20
        case let .listItems(_, _, offset, _) where offset > 0: return ConversationStyle.proseLineSpacing
        default:
            if case .block(.heading, _) = entries[index - 1] { return 12 }
            return 16
        }
    }

    private static func frontMatter(_ fields: [WorkspaceFrontMatter.Field]) -> FrameworkElement {
        let grid = Grid()
        grid.columnSpacing = 18
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star])
        for (index, field) in fields.enumerated() {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
            let words = switch field.value {
            case let .text(text): text
            case let .list(items): items.joined(separator: ", ")
            }
            let key = ConversationStyle.text(field.key, size: 12, tone: .secondary)
            key.maxWidth = 150
            for (column, block) in [key, ConversationStyle.text(words, size: 13)].enumerated() {
                block.margin = Thickness(left: 0, top: 6, right: 0, bottom: 6)
                try? Grid.setRow(block, Int32(index))
                try? Grid.setColumn(block, Int32(column))
                grid.children.append(block)
            }
        }
        let frame = Border()
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 1)
        frame.margin = Thickness(left: 0, top: 0, right: 0, bottom: 26)
        frame.child = grid
        try? AutomationProperties.setName(frame, L10n.string("Front matter"))
        return frame
    }

    static func table(_ table: DelimitedFilePreview, name: String) -> UIElement {
        guard table.columnCount > 0 else {
            return SidePanelParts.emptyState(title: L10n.string("No table data"), detail: nil, glyph: "\u{E80A}")
        }
        return scroller(rows(of: table), name: name, sideways: true)
    }

    static func rows(of table: DelimitedFilePreview) -> StackPanel {
        let page = StackPanel()
        page.padding = Thickness(left: 10, top: 6, right: 16, bottom: 16)
        let grid = Grid()
        grid.horizontalAlignment = .left
        let columns = (0..<table.columnCount).map { _ in
            let column = ColumnDefinition()
            column.width = SidebarStyle.auto
            column.maxWidth = FileTableCells.widest
            grid.columnDefinitions.append(column)
            return column
        }
        let cells = FileTableCells(table)
        func add(_ words: FrameworkElement, row: Int, column: Int) {
            let cell = Border()
            cell.padding = Thickness(left: 6, top: 4, right: 12, bottom: 4)
            cell.borderBrush = WindowsTheme.separator.brush
            cell.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
            cell.child = words
            try? Grid.setRow(cell, Int32(row))
            try? Grid.setColumn(cell, Int32(column))
            grid.children.append(cell)
        }
        func addRow() {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
        }
        addRow()
        for (index, column) in columns.enumerated() {
            add(cells.header(index), row: 0, column: index)
            let grip = cells.grip(for: column)
            try? Grid.setColumn(grip, Int32(index))
            grid.children.append(grip)
        }
        FileTableCells.offerCopy(on: grid, of: cells)
        grid.background = ConversationStyle.clear.brush
        page.children.append(grid)
        extend(page, by: max(10, min(rowsAtOnce, 4_000 / table.columnCount)), of: table.rows.count) { index in
            addRow()
            for (column, words) in cells.row(index).enumerated() { add(words, row: index + 1, column: column) }
        }
        return page
    }

    static func extend(_ page: StackPanel, by step: Int, of count: Int, add: @escaping @MainActor (Int) -> Void) {
        var shown = min(step, count)
        for index in 0..<shown { add(index) }
        guard shown < count else { return }
        let more = HyperlinkButton()
        more.content = L10n.format("Show %lld more", Int64(min(step, count - shown)))
        more.click.addHandler { sender, _ in
            let next = min(shown + step, count)
            for index in shown..<next { add(index) }
            shown = next
            guard let button = sender as? HyperlinkButton else { return }
            button.content = L10n.format("Show %lld more", Int64(min(step, count - shown)))
            button.visibility = shown < count ? .visible : .collapsed
        }
        page.children.append(more)
    }

    static func scroller(_ content: UIElement, name: String, sideways: Bool) -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = sideways ? .auto : .disabled
        scroller.horizontalScrollMode = sideways ? .enabled : .disabled
        scroller.content = content
        try? AutomationProperties.setName(scroller, name)
        return scroller
    }

    static func isPDF(_ file: URL) -> Bool { file.pathExtension.lowercased() == "pdf" }

    static func menu(for file: URL, openPage: (@MainActor (URL) -> Void)? = nil) -> MenuFlyout {
        let menu = MenuFlyout()
        if let openPage {
            menu.items.append(TaskActions.item(L10n.string("Open in the browser panel")) { openPage(file) })
        }
        for (title, action) in outside(file) { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    static func outside(_ file: URL) -> [(title: String, action: @MainActor () -> Void)] {
        [(L10n.string("Open in its app"), { WindowsFileExplorer.open(file) }),
         (L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }),
         (L10n.string("Copy path"), { ConversationStyle.copy(ConversationLinkMenu.copiedPath(file)) })]
    }

    static func places(of file: URL) -> [(title: String, open: @MainActor () -> Void)] {
        var places: [(title: String, open: @MainActor () -> Void)] = []
        if !WindowsFileExplorer.runs(file) {
            places.append((L10n.string("Open in its app"), { WindowsFileExplorer.open(file) }))
        }
        places.append((L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }))
        return places
    }

    static func elsewhere(_ url: URL, openPage: (@MainActor (URL) -> Void)?) -> StackPanel {
        var places = places(of: url)
        if let openPage { places.insert((L10n.string("Open in the browser panel"), { openPage(url) }), at: 0) }
        let buttons = places.map { title, open in
            let button = ConversationStyle.grayButton(title, action: open)
            button.horizontalAlignment = .center
            return button
        }
        let stack = ConversationStyle.row(buttons, spacing: 8)
        stack.horizontalAlignment = .center
        stack.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        return stack
    }
}
