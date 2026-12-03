import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var workspaceMarkdownDocument: TranscriptMarkdownDocument?
    @Entry var remoteMarkdownImages: RemoteMarkdownImages?
}

struct RemoteMarkdownImages: Equatable {
    let state: WorkspaceFilesState
    let workspace: URL
    let folder: URL

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state === rhs.state && lhs.workspace == rhs.workspace && lhs.folder == rhs.folder
    }

    @MainActor func load(_ source: URL) async -> URL? {
        guard let target = WorkspaceMarkdownLinks.fileURL(source, relativeTo: folder) else { return nil }
        let location = WorkspaceMarkdownLinks.hostLocation(target, in: workspace)
        guard !location.isOutsideWorkspace,
              case let .media(media)? = try? await state.provider.read(location, in: workspace),
              media.kind == .image else { return nil }
        return media.url
    }
}

/// A Markdown file read as a document: its front matter as a list of fields, then its blocks in a column of
/// reading width, with more room around headings than a message gives them. Only the entries on screen are laid
/// out (`WorkspaceMarkdownFile.entries`).
struct WorkspaceMarkdownPreview: View {
    @Environment(\.yardletInterfaceScale) private var scale
    let markdown: WorkspaceMarkdownFile
    let source: String
    /// The file's revision, which a long table's view reloads by.
    let revision: UUID
    let documentFolder: URL?
    var remoteImages: RemoteMarkdownImages?

    /// The text column's width at most, before the interface scale.
    static let readingWidth: CGFloat = 760

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !markdown.frontMatter.isEmpty {
                    WorkspaceFrontMatterView(fields: markdown.frontMatter)
                        .padding(.bottom, (markdown.entries.isEmpty ? 0 : 26) * scale)
                }
                ForEach(markdown.entries.indices, id: \.self) { index in
                    entry(markdown.entries[index])
                        .padding(.top, index == 0 ? 0 : spacing(before: index) * scale)
                }
            }
            .frame(maxWidth: Self.readingWidth * scale, alignment: .leading)
            .padding(.horizontal, 24 * scale)
            .padding(.top, 22 * scale)
            .padding(.bottom, 40 * scale)
            .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
        .environment(\.workspaceMarkdownDocument, markdown.document)
        .environment(\.transcriptWorkspaceURL, documentFolder)
        .environment(\.remoteMarkdownImages, remoteImages)
        .environment(\.conversationFindSlot, nil)
        .environment(\.transcriptWebImages, nil)
        .environment(\.transcriptTerminalRun, .init())
    }

    @ViewBuilder
    private func entry(_ entry: WorkspaceMarkdownFile.Entry) -> some View {
        switch entry {
        case let .block(.heading(level, text), _):
            VStack(alignment: .leading, spacing: (level == 1 ? 10 : 8) * scale) {
                TranscriptInlineMarkdownText(text: text, font: headingFont(level), lineSpacing: 2)
                if level <= 2 {
                    Rectangle().fill(ParityTheme.separator).frame(height: 1)
                }
            }
            .accessibilityAddTraits(.isHeader)
        case let .block(.paragraph(text), _):
            TranscriptInlineMarkdownText(text: text, font: ParityTheme.conversationFont(scale: scale), lineSpacing: 6)
        case let .block(block, index):
            TranscriptMarkdownBlockView(block: block, fullSource: source, dialect: .standard, path: [index])
        case let .listItems(block, index, offset, count):
            TranscriptMarkdownBlockView(block: block, fullSource: source, dialect: .standard, path: [index],
                                        listItemOffset: offset, listItemCount: count)
        case let .table(table, _):
            WorkspaceTablePreview(preview: table, revision: revision, isEmbedded: true)
                .frame(height: min(CGFloat(table.rows.count + 1) * 25 + 4, 440) * scale)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(ParityTheme.separator) }
        }
    }

    /// The room above the entry at `index`: most above a heading, by its level; between the parts of one long
    /// list, the list's own room between items.
    private func spacing(before index: Int) -> CGFloat {
        let entries = markdown.entries
        switch entries[index] {
        case let .block(.heading(level, _), _):
            return [1: 34, 2: 30, 3: 24][level] ?? 20
        case let .listItems(.unorderedList(_, isLoose), _, offset, _) where offset > 0,
             let .listItems(.orderedList(_, _, isLoose), _, offset, _) where offset > 0:
            return isLoose ? 15 : 10
        default:
            if case .block(.heading, _) = entries[index - 1] { return 12 }
            return 16
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .system(size: 26 * scale, weight: .bold)
        case 2: .system(size: 21 * scale, weight: .semibold)
        case 3: .system(size: 17 * scale, weight: .semibold)
        case 4: .system(size: 15 * scale, weight: .semibold)
        default: .system(size: 14 * scale, weight: .semibold)
        }
    }
}

/// A file's front matter: its keys in a quiet column beside their values, between hairlines.
struct WorkspaceFrontMatterView: View {
    @Environment(\.yardletInterfaceScale) private var scale
    let fields: [WorkspaceFrontMatter.Field]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            rule
            Grid(alignment: .topLeading, horizontalSpacing: 18 * scale, verticalSpacing: 0) {
                ForEach(fields.indices, id: \.self) { index in
                    if index > 0 {
                        rule.gridCellUnsizedAxes(.horizontal)
                    }
                    GridRow {
                        Text(verbatim: fields[index].key)
                            .font(.system(size: 12 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: keyWidth, alignment: .leading)
                        Text(verbatim: text(fields[index].value))
                            .font(.system(size: 13 * scale))
                            .lineSpacing(3 * scale)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 7 * scale)
                }
            }
            rule
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Front matter"))
    }

    private var rule: some View {
        Rectangle().fill(ParityTheme.separator).frame(height: 1)
    }

    /// The keys' column: as wide as the longest key, at most 150 pt, past which a key wraps.
    private var keyWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 12 * scale, weight: .medium)
        let widest = fields.map { ($0.key as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(ceil(widest) + 1, 150 * scale)
    }

    private func text(_ value: WorkspaceFrontMatter.Value) -> String {
        switch value {
        case let .text(text): text
        case let .list(items): items.joined(separator: ", ")
        }
    }
}

/// AppKit reuses the cells, keeps the header pinned and scrolls it horizontally with the columns.
struct WorkspaceTablePreview: NSViewRepresentable {
    let preview: DelimitedFilePreview
    let revision: UUID
    /// In a document that scrolls: the wheel scrolls the document where the table can go no further.
    var isEmbedded = false
    @Environment(\.yardletInterfaceScale) private var scale

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .plain
        table.headerView = WorkspaceTableHeaderView()
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = false
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = .solidVerticalGridLineMask
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu
        context.coordinator.table = table

        let scroll = isEmbedded ? WorkspaceEmbeddedScrollView() : NSScrollView()
        if isEmbedded { scroll.verticalScrollElasticity = .none }
        scroll.documentView = table
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(preview, revision: revision, scale: scale)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.sortTask?.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        weak var table: NSTableView?
        var sortTask: Task<Void, Never>?
        private var preview: DelimitedFilePreview?
        private var revision: UUID?
        private var order: [Int]?
        private var scale: CGFloat = 1

        func show(_ preview: DelimitedFilePreview, revision: UUID, scale: CGFloat) {
            guard let table, self.revision != revision || self.scale != scale else { return }
            let previousScale = self.scale
            self.scale = scale
            table.rowHeight = ceil(24 * scale)
            table.intercellSpacing = NSSize(width: 8 * scale, height: 1)
            if self.revision == revision {
                for column in table.tableColumns {
                    let width = column.width * scale / previousScale
                    column.minWidth = 72 * scale
                    column.width = width
                }
            } else {
                sortTask?.cancel()
                self.preview = preview
                self.revision = revision
                order = nil
                table.sortDescriptors = []
                for column in table.tableColumns { table.removeTableColumn(column) }
                for index in 0..<preview.columnCount {
                    let identifier = NSUserInterfaceItemIdentifier(String(index))
                    let column = NSTableColumn(identifier: identifier)
                    let title = preview.headers.indices.contains(index) ? preview.headers[index] : ""
                    // A blank header still has a name by which it can be sorted and read out.
                    column.title = title.isEmpty ? L10n.format("Column %d", index + 1) : String(title.prefix(160))
                    column.headerCell.lineBreakMode = .byTruncatingTail
                    column.minWidth = 72 * scale
                    column.width = 144 * scale
                    column.sortDescriptorPrototype = NSSortDescriptor(key: identifier.rawValue, ascending: true)
                    table.addTableColumn(column)
                }
            }
            table.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { preview?.rows.count ?? 0 }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let preview, let key = tableColumn?.identifier.rawValue, let column = Int(key) else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("file-table-cell")
            let view = tableView.makeView(withIdentifier: identifier, owner: self) as? WorkspaceTableCell
                ?? WorkspaceTableCell()
            view.identifier = identifier
            view.label.font = .systemFont(ofSize: 12 * scale)
            view.label.stringValue = preview.cell(row: order?[row] ?? row, column: column)
            return view
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sortTask?.cancel()
            guard let preview, let descriptor = tableView.sortDescriptors.first,
                  let key = descriptor.key, let column = Int(key) else { return }
            let ascending = descriptor.ascending
            sortTask = Task { [weak self] in
                let order = await Task.detached(priority: .userInitiated) {
                    preview.rowOrder(column: column, ascending: ascending)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.order = order
                tableView.deselectAll(nil)
                tableView.reloadData()
            }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, let preview, table.clickedRow >= 0, table.clickedColumn >= 0,
                  let column = Int(table.tableColumns[table.clickedColumn].identifier.rawValue) else { return }
            let value = preview.cell(row: order?[table.clickedRow] ?? table.clickedRow, column: column)
            menu.addItem(ActionMenuItem(L10n.string("Copy cell"), action: { TranscriptClipboard.copy(value) }))
        }
    }
}

/// A scroll view within a scrolling document: a vertical turn of the wheel that it cannot follow, at its top or
/// bottom or with nothing to scroll, goes on to the document around it.
final class WorkspaceEmbeddedScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let deltaY = event.scrollingDeltaY
        if abs(deltaY) > abs(event.scrollingDeltaX), let document = documentView {
            // The pinned header's inset lets the first rows scroll out from under it before the top is reached.
            let visible = contentView.bounds
            let insets = contentView.contentInsets
            let atTop = visible.minY <= document.bounds.minY - insets.top + 0.5
            let atBottom = visible.maxY >= document.bounds.maxY + insets.bottom - 0.5
            if deltaY > 0 ? atTop : atBottom {
                nextResponder?.scrollWheel(with: event)
                return
            }
        }
        super.scrollWheel(with: event)
    }
}

/// The native header stays pinned as rows scroll behind its clip view.
private final class WorkspaceTableHeaderView: NSTableHeaderView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

private final class WorkspaceTableCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
}
