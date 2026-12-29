import Foundation
import UWP
import WinAppSDK
import WinUI

@MainActor
final class FileListView {
    @MainActor
    private final class Row {
        static let gap = 2.0

        let button = Button()
        var index: Int?
        private let name = MiddleLabel(size: ConversationStyle.calloutSize, color: WindowsTheme.text, weight: 400,
                                       offersWhole: false)
        private let folder = MiddleLabel(size: ConversationStyle.captionSize, weight: 400, offersWhole: false)

        init() {
            SidePanelParts.styleRow(button, isSelected: false)
            button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
            button.verticalAlignment = .top
            let words = StackPanel()
            words.verticalAlignment = .center
            words.children.append(name.view)
            words.children.append(folder.view)
            try? Grid.setColumn(words, 1)
            let content = Grid()
            content.columnSpacing = 10
            SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star])
            content.children.append(ConversationStyle.icon(ComposerParts.Glyph.file, size: 14))
            content.children.append(words)
            button.content = content
        }

        func show(_ path: String) {
            let slash = path.lastIndex(of: "/")
            name.show(slash.map { String(path[path.index(after: $0)...]) } ?? path)
            folder.show(slash.map { String(path[..<$0]) } ?? "")
            folder.view.visibility = folder.words.isEmpty ? .collapsed : .visible
            try? AutomationProperties.setName(button, path)
            try? ToolTipService.setToolTip(button, path)
        }

        static func heights() -> (name: Double, withFolder: Double) {
            let lines = [ConversationStyle.calloutSize, ConversationStyle.captionSize].map { size in
                let line = ComposerParts.label("Ag", size: size, weight: 400)
                try? line.measure(.init(width: .infinity, height: .infinity))
                return Double(line.desiredSize.height).rounded(.up)
            }
            return (max(32, lines[0] + 16), max(46, lines.reduce(16, +)))
        }
    }

    private static let near = 280.0

    let view = Grid()
    private let scroller = ScrollViewer()
    private let page = Grid()
    private let none = SidePanelParts.emptyState(title: L10n.string("No files found"), detail: nil,
                                                 glyph: ComposerParts.Glyph.folder)
    private let limited = SidePanelParts.notice(L10n.string("File list is limited"))
    private let open: @MainActor (String) -> Void
    private let menu: @MainActor (String) -> MenuFlyout?
    private var paths: [String] = []
    private var rows: [Row] = []
    private var tops = [0.0]

    init(open: @escaping @MainActor (String) -> Void, menu: @escaping @MainActor (String) -> MenuFlyout?) {
        self.open = open
        self.menu = menu
        for height in [SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        page.margin = Thickness(left: 4, top: 4, right: 4, bottom: 4)
        page.verticalAlignment = .top
        none.visibility = .collapsed
        limited.visibility = .collapsed
        limited.horizontalAlignment = .center
        scroller.content = page
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        view.children.append(scroller)
        view.children.append(none)
        try? Grid.setRow(limited, 1)
        view.children.append(limited)
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.drawVisible() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.drawVisible() }
        TextScale.shared.follow(self) { [weak self] in
            guard let self, !self.paths.isEmpty else { return }
            self.show(self.paths, isLimited: self.limited.visibility == .visible, fromTop: false)
        }
    }

    func show(_ paths: [String], isLimited: Bool, fromTop: Bool) {
        self.paths = paths
        let heights = Row.heights()
        tops = [0]
        for path in paths {
            tops.append(tops[tops.count - 1] + (path.utf8.contains(47) ? heights.withFolder : heights.name) + Row.gap)
        }
        page.height = tops[paths.count]
        none.visibility = paths.isEmpty ? .visible : .collapsed
        limited.visibility = isLimited ? .visible : .collapsed
        for row in rows {
            if !fromTop, let index = row.index, index < paths.count { draw(row, at: index) } else { row.index = nil }
        }
        if fromTop { _ = try? scroller.changeView(nil, 0, nil, true) }
        drawVisible(from: fromTop ? 0 : Double(scroller.verticalOffset))
        for row in rows where row.index == nil { row.button.visibility = .collapsed }
    }

    private func drawVisible(from offset: Double? = nil) {
        guard !paths.isEmpty else { return }
        let top = offset ?? Double(scroller.verticalOffset), height = max(600, Double(scroller.viewportHeight))
        let first = index(at: top - Self.near), last = index(at: top + height + Self.near)
        let shown = Set(rows.compactMap(\.index))
        var free = rows.filter { row in
            row.index.map { !(first...last).contains($0) && row.button.focusState == .unfocused } ?? true
        }
        for index in first...last where !shown.contains(index) {
            draw(free.popLast() ?? addRow(), at: index)
        }
    }

    private func index(at y: Double) -> Int {
        var low = 0, high = paths.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private func addRow() -> Row {
        let row = Row(), button = row.button, number = rows.count
        button.click.addHandler { [weak self] _, _ in
            guard let self, let path = self.path(ofRow: number) else { return }
            self.open(path)
        }
        SidePanelParts.offerMenu(on: button) { [weak self] in
            guard let self, let path = self.path(ofRow: number) else { return nil }
            return self.menu(path)
        }
        rows.append(row)
        page.children.append(button)
        return row
    }

    private func path(ofRow number: Int) -> String? {
        rows[number].index.flatMap { paths.indices.contains($0) ? paths[$0] : nil }
    }

    private func draw(_ row: Row, at index: Int) {
        let button = row.button
        row.index = index
        row.show(paths[index])
        button.margin = Thickness(left: 0, top: tops[index], right: 0, bottom: 0)
        button.height = tops[index + 1] - tops[index] - Row.gap
        button.tabIndex = Int32(index)
        button.visibility = .visible
        try? AutomationProperties.setPositionInSet(button, Int32(index + 1))
        try? AutomationProperties.setSizeOfSet(button, Int32(paths.count))
    }
}
