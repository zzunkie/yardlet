import Foundation
import UWP
import WinAppSDK
import WinUI

@MainActor
final class FileListView {
    @MainActor
    private final class Row {
        let button: Button
        var index: Int?

        init(_ button: Button) { self.button = button }
    }

    private static let near = 280.0

    let view = Grid()
    private let scroller = ScrollViewer()
    private let page = Grid()
    private let none = SidePanelParts.notice(L10n.string("No files found"))
    private let limited = SidePanelParts.notice(L10n.string("File list is limited"))
    private let open: @MainActor (String) -> Void
    private let menu: @MainActor (String) -> MenuFlyout?
    private var paths: [String] = []
    private var rows: [Row] = []
    private var rowHeight = 28.0

    init(open: @escaping @MainActor (String) -> Void, menu: @escaping @MainActor (String) -> MenuFlyout?) {
        self.open = open
        self.menu = menu
        for height in [SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        page.margin = Thickness(left: 6, top: 0, right: 6, bottom: 8)
        page.verticalAlignment = .top
        none.horizontalAlignment = .center
        none.verticalAlignment = .top
        scroller.content = page
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        view.children.append(scroller)
        view.children.append(none)
        try? Grid.setRow(limited, 1)
        view.children.append(limited)
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.drawVisible() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.drawVisible() }
    }

    func show(_ paths: [String], isLimited: Bool, fromTop: Bool) {
        self.paths = paths
        let words = ComposerParts.label("Ag", size: 12)
        try? words.measure(.init(width: .infinity, height: .infinity))
        rowHeight = max(28, Double(words.desiredSize.height).rounded(.up) + 8)
        page.height = Double(paths.count) * rowHeight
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
        let first = min(paths.count - 1, max(0, Int((top - Self.near) / rowHeight)))
        let last = min(paths.count - 1, max(first, Int((top + height + Self.near) / rowHeight)))
        let shown = Set(rows.compactMap(\.index))
        var free = rows.filter { row in
            row.index.map { !(first...last).contains($0) && row.button.focusState == .unfocused } ?? true
        }
        for index in first...last where !shown.contains(index) {
            draw(free.popLast() ?? addRow(), at: index)
        }
    }

    private func addRow() -> Row {
        let button = Button(), row = Row(button), number = rows.count
        SidePanelParts.styleRow(button, isSelected: false)
        button.verticalAlignment = .top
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
        button.content = SidePanelParts.path(paths[index])
        button.margin = Thickness(left: 0, top: Double(index) * rowHeight, right: 0, bottom: 0)
        button.height = rowHeight
        button.tabIndex = Int32(index)
        button.visibility = .visible
        try? AutomationProperties.setName(button, paths[index])
        try? AutomationProperties.setPositionInSet(button, Int32(index + 1))
        try? AutomationProperties.setSizeOfSet(button, Int32(paths.count))
    }
}
