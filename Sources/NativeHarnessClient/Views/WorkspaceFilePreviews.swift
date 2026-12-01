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

struct WorkspaceMarkdownPreview: View {
    let markdown: TranscriptMarkdownDocument
    let source: String
    let documentFolder: URL?
    var remoteImages: RemoteMarkdownImages?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ParityTheme.proseBlockSpacing) {
                ForEach(markdown.blocks.indices, id: \.self) { index in
                    TranscriptMarkdownBlockView(block: markdown.blocks[index], fullSource: source, dialect: .standard, path: [index])
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
        .environment(\.workspaceMarkdownDocument, markdown)
        .environment(\.transcriptWorkspaceURL, documentFolder)
        .environment(\.remoteMarkdownImages, remoteImages)
        .environment(\.conversationFindSlot, nil)
        .environment(\.transcriptWebImages, nil)
        .environment(\.transcriptTerminalRun, .init())
    }
}

/// AppKit reuses the cells, keeps the header pinned and scrolls it horizontally with the columns.
struct WorkspaceTablePreview: NSViewRepresentable {
    let preview: DelimitedFilePreview
    let revision: UUID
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

        let scroll = NSScrollView()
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
