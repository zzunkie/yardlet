import UWP
import WinUI

@MainActor
final class DiffFileList {
    private struct Facts: Equatable {
        let path: String
        let status: String
        let added: Int
        let removed: Int

        init(_ file: DiffFile) {
            path = file.path
            status = file.status
            added = file.additionCount
            removed = file.deletionCount
        }
    }

    private struct Row {
        let facts: Facts
        let view: Grid
        let fill: Border
        let button: Button
    }

    private static let step = 40
    private static let near = 600.0

    let view = ScrollViewer()
    private let column = StackPanel()
    private let choose: @MainActor (DiffFile) -> Void
    private let menu: @MainActor (DiffFile) -> MenuFlyout?
    private var files: [DiffFile] = []
    private var rows: [Row] = []
    private var selected: Int?

    init(choose: @escaping @MainActor (DiffFile) -> Void, menu: @escaping @MainActor (DiffFile) -> MenuFlyout?) {
        self.choose = choose
        self.menu = menu
        column.spacing = 3
        column.padding = Thickness(left: 6, top: 6, right: 6, bottom: 6)
        view.content = column
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        view.viewChanged.addHandler { [weak self] _, _ in self?.addNearEnd() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.addNearEnd() }
        column.sizeChanged.addHandler { [weak self] _, _ in self?.addNearEnd() }
    }

    func show(_ next: [DiffFile], selected id: DiffFile.ID?) {
        let before = selected
        selected = next.firstIndex { $0.id == id }
        if next != files {
            let held = rows.firstIndex { $0.button.focusState != .unfocused }
            let heldPath = held.map { rows[$0].facts.path }
            files = next
            while rows.count > next.count {
                rows.removeLast()
                column.children.removeAtEnd()
            }
            for index in rows.indices where rows[index].facts != Facts(next[index]) {
                rows[index] = makeRow(at: index)
                column.children.setAt(UInt32(index), rows[index].view)
            }
            if rows.count < Self.step { addRows() }
            addNearEnd()
            if let held, let last = rows.last {
                let isThere = rows.indices.contains(held), stays = isThere && rows[held].facts.path == heldPath
                let row = (stays ? rows[held] : rows.first { $0.facts.path == heldPath }) ?? (isThere ? rows[held] : last)
                if row.button.focusState == .unfocused { _ = try? row.button.focus(.programmatic) }
            }
        }
        guard before != selected else { return }
        for index in [before, selected] { if let index, rows.indices.contains(index) { mark(rows[index], at: index) } }
    }

    private func addNearEnd() {
        guard rows.count < files.count, view.viewportHeight > 0,
              view.verticalOffset + view.viewportHeight + Self.near > column.actualHeight else { return }
        addRows()
    }

    private func addRows() {
        for index in rows.count..<min(files.count, rows.count + Self.step) {
            let row = makeRow(at: index)
            rows.append(row)
            column.children.append(row.view)
        }
    }

    private func mark(_ row: Row, at index: Int) {
        let isOn = index == selected
        row.fill.visibility = isOn ? .visible : .collapsed
        let counts = "+\(row.facts.added), −\(row.facts.removed)"
        try? AutomationProperties.setItemStatus(row.button, isOn ? "\(L10n.string("Selected")), \(counts)" : counts)
    }

    private func file(at index: Int) -> DiffFile? { files.indices.contains(index) ? files[index] : nil }

    private func makeRow(at index: Int) -> Row {
        let file = files[index]
        let path = ConversationStyle.text(Self.shortened(file.path, to: 40), size: ConversationStyle.calloutSize,
                                          selectable: false)
        path.fontWeight = UWP.FontWeight(weight: 500)
        path.maxLines = 2
        path.textTrimming = .characterEllipsis
        let facts = Grid(), counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        SidebarStyle.columns(facts, [SidebarStyle.star, SidebarStyle.auto])
        facts.children.append(ConversationStyle.text(file.status, size: ConversationStyle.captionSize, tone: .secondary,
                                                     selectable: false, wraps: false))
        counts.spacing = 8
        try? Grid.setColumn(counts, 1)
        facts.children.append(counts)
        let words = StackPanel()
        words.spacing = 5
        words.children.append(path)
        words.children.append(facts)
        let button = Button()
        ComposerParts.styleFlat(button, radius: 7)
        button.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = words
        try? AutomationProperties.setName(button, L10n.format("%@, %@", file.path, file.status))
        try? ToolTipService.setToolTip(button, file.path)
        button.click.addHandler { [weak self] _, _ in
            guard let self, let file = self.file(at: index) else { return }
            self.choose(file)
        }
        SidePanelParts.offerMenu(on: button) { [weak self] in
            guard let self, let file = self.file(at: index) else { return nil }
            return self.menu(file)
        }
        let fill = Border(), place = Grid()
        fill.background = WindowsTheme.selectedFill.brush
        fill.cornerRadius = ConversationStyle.corners(7)
        for part in [fill, button] as [FrameworkElement] { place.children.append(part) }
        let row = Row(facts: Facts(file), view: place, fill: fill, button: button)
        mark(row, at: index)
        return row
    }

    nonisolated static func shortened(_ path: String, to limit: Int) -> String {
        guard path.displayColumns > limit, let slash = path.lastIndex(of: "/") else { return path }
        let name = String(path[slash...])
        var room = limit - name.displayColumns - 1
        let start = path[..<slash].prefix { character in
            room -= String(character).displayColumns
            return room >= 0
        }
        return String(start) + "…" + name
    }
}
