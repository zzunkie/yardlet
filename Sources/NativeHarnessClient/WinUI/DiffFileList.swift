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
        let key: String
        let view: Grid
        let fill: Border
        let button: Button
        let facts: Grid
        var shown: Facts?
        var isMarked = false
    }

    private static let step = 40
    private static let near = 600.0

    let view = ScrollViewer()
    private let column = StackPanel()
    private let choose: @MainActor (DiffFile) -> Void
    private let menu: @MainActor (DiffFile) -> MenuFlyout?
    private var files: [DiffFile] = []
    private var rows: [Row] = []
    private var keys: [String] = []
    private var selected: String?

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
        let changed = next != files
        if changed {
            files = next
            keys = Self.keys(of: next.map(\.path))
        }
        selected = next.firstIndex { $0.id == id }.map { keys[$0] }
        if changed {
            let focus = HomeRowFocus(in: focusable), before = rows.map(\.view)
            let held = rows.first { $0.button.focusState != .unfocused }.flatMap { keys.firstIndex(of: $0.key) }
            let kept = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            rows = keys.prefix(max(rows.count, Self.step, held.map { $0 + 1 } ?? 0)).map { kept[$0] ?? makeRow($0) }
            for index in rows.indices { fill(index) }
            column.keepChildren(rows.map(\.view), shown: before)
            addNearEnd()
            focus?.restore(in: focusable)
        }
        for index in rows.indices { mark(index) }
    }

    private var focusable: [HomeRowFocus.Row] { rows.map { .init(key: $0.key, button: $0.button) } }

    nonisolated static func keys(of paths: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return paths.map { path in
            let count = seen[path, default: 0]
            seen[path] = count + 1
            return count == 0 ? path : "\(path)\u{1F}\(count)"
        }
    }

    private func addNearEnd() {
        guard rows.count < files.count, view.viewportHeight > 0,
              view.verticalOffset + view.viewportHeight + Self.near > column.actualHeight else { return }
        addRows()
    }

    private func addRows() {
        for index in rows.count..<min(files.count, rows.count + Self.step) {
            let row = makeRow(keys[index])
            rows.append(row)
            fill(index)
            mark(index)
            column.children.append(row.view)
        }
    }

    private func mark(_ index: Int) {
        let row = rows[index], isOn = row.key == selected
        guard isOn != row.isMarked else { return }
        rows[index].isMarked = isOn
        row.fill.visibility = isOn ? .visible : .collapsed
        tell(index)
    }

    private func tell(_ index: Int) {
        guard let shown = rows[index].shown else { return }
        let counts = "+\(shown.added), −\(shown.removed)"
        try? AutomationProperties.setItemStatus(rows[index].button,
                                                rows[index].isMarked ? "\(L10n.string("Selected")), \(counts)" : counts)
    }

    private func file(_ key: String) -> DiffFile? { keys.firstIndex(of: key).map { files[$0] } }

    private func fill(_ index: Int) {
        let file = files[index], next = Facts(file), row = rows[index]
        guard next != row.shown else { return }
        rows[index].shown = next
        let counts = SidePanelParts.counts(added: next.added, removed: next.removed)
        counts.spacing = 8
        try? Grid.setColumn(counts, 1)
        row.facts.children.clear()
        row.facts.children.append(ConversationStyle.text(next.status, size: ConversationStyle.captionSize, tone: .secondary,
                                                         selectable: false, wraps: false))
        row.facts.children.append(counts)
        try? AutomationProperties.setName(row.button, L10n.format("%@, %@", next.path, next.status))
        tell(index)
    }

    private func makeRow(_ key: String) -> Row {
        let name = file(key)?.path ?? key
        let path = ConversationStyle.text(Self.shortened(name, to: 40), size: ConversationStyle.calloutSize, selectable: false)
        path.fontWeight = UWP.FontWeight(weight: 500)
        path.maxLines = 2
        path.textTrimming = .characterEllipsis
        let facts = Grid()
        SidebarStyle.columns(facts, [SidebarStyle.star, SidebarStyle.auto])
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
        try? ToolTipService.setToolTip(button, name)
        button.click.addHandler { [weak self] _, _ in
            guard let self, let file = self.file(key) else { return }
            self.choose(file)
        }
        SidePanelParts.offerMenu(on: button) { [weak self] in
            guard let self, let file = self.file(key) else { return nil }
            return self.menu(file)
        }
        let fill = Border(), place = Grid()
        fill.background = WindowsTheme.selectedFill.brush
        fill.cornerRadius = ConversationStyle.corners(7)
        fill.visibility = .collapsed
        for part in [fill, button] as [FrameworkElement] { place.children.append(part) }
        return Row(key: key, view: place, fill: fill, button: button, facts: facts)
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
