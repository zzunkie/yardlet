import Foundation
import UWP
import WinUI

@MainActor
final class ScheduleTaskPicker {
    struct Item: Equatable, Identifiable {
        let id: UUID
        let title: String
        let place: String
        let harness: HarnessKind

        var line: String { "\(title) — \(place)" }
    }

    nonisolated static let page = 50

    nonisolated static func found(_ items: [Item], query: String) -> [Item] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return items }
        return items.filter { item in words.allSatisfy { item.line.localizedCaseInsensitiveContains($0) } }
    }

    let view: Button
    private let title: TextBlock?
    private let items: [Item]
    private let pick: @MainActor (UUID) -> Void
    private let flyout = Flyout()
    private let search = TextBox()
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private var chosen: UUID?
    private var listed: [Item] = []
    private var query: String?
    private var first: Button?

    init(_ items: [Item], chosen: UUID?, pick: @escaping @MainActor (UUID) -> Void) {
        self.items = items
        self.chosen = chosen
        self.pick = pick
        (view, title) = SettingsGroup.choiceControl(named: L10n.string("Task"), title: "", limit: 330)
        make()
        show()
    }

    private func make() {
        let content = StackPanel()
        content.width = 400
        content.spacing = 8
        search.placeholderText = L10n.string("Search tasks")
        search.fontSize = 13
        try? AutomationProperties.setName(search, L10n.string("Search tasks"))
        DroppedWords.take(on: search)
        search.textChanged.addHandler { [weak self] _, _ in self?.find() }
        search.keyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .enter:
                self.find()
                guard let item = self.listed.first else { return }
                args.handled = true
                self.choose(item)
            case .down:
                self.find()
                args.handled = true
                _ = try? self.first?.focus(.keyboard)
            default: break
            }
        }
        content.children.append(search)
        list.spacing = 1
        ListKeys.moveRows(in: list)
        try? AutomationProperties.setName(list, L10n.string("Tasks"))
        scroller.content = list
        scroller.maxHeight = 320
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        content.children.append(scroller)
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.placement = .bottomEdgeAlignedLeft
        flyout.opening.addHandler { [weak self] _, _ in
            self?.search.text = ""
            self?.query = nil
            self?.find()
        }
        flyout.opened.addHandler { [weak self] _, _ in _ = try? self?.search.focus(.programmatic) }
        view.flyout = flyout
    }

    private func show() {
        let words = items.first { $0.id == chosen }?.line ?? L10n.string("Choose a task")
        title?.text = words
        try? AutomationProperties.setName(view, L10n.string("Task") + ", " + words)
        try? ToolTipService.setToolTip(view, words)
    }

    private func find() {
        guard search.text != query else { return }
        query = search.text
        listed = Self.found(items, query: search.text)
        first = nil
        list.children.clear()
        if listed.isEmpty {
            let empty = SettingsGroup.text(L10n.string("No matching tasks"))
            empty.margin = Thickness(left: 8, top: 8, right: 8, bottom: 8)
            list.children.append(empty)
        }
        append(from: 0)
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func append(from start: Int) {
        let shown = listed.dropFirst(start).prefix(Self.page)
        var next: Button?
        for item in shown {
            let row = row(item)
            if next == nil { next = row }
            list.children.append(row)
        }
        if start == 0 { first = next }
        guard listed.count > start + shown.count else { return }
        let more = Button()
        TaskSidebar.showMore(in: more)
        more.click.addHandler { [weak self] _, _ in self?.showMore(from: start + shown.count) }
        list.children.append(more)
    }

    private func showMore(from start: Int) {
        list.children.removeAtEnd()
        let place = list.children.size
        append(from: start)
        try? list.updateLayout()
        _ = try? (list.children.getAt(place) as? Button)?.focus(.programmatic)
    }

    private func row(_ item: Item) -> Button {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.pixels(16), SidebarStyle.star, SidebarStyle.auto, SidebarStyle.sign(12, size: 11)])
        func place(_ element: FrameworkElement, _ column: Int32) {
            element.verticalAlignment = .center
            try? Grid.setColumn(element, column)
            line.children.append(element)
        }
        if let icon = HarnessIcon.element(for: item.harness) { place(icon, 0) }
        place(ComposerParts.label(item.title, size: 13, color: WindowsTheme.text, weight: 400), 1)
        let project = ComposerParts.label(item.place, size: 12, weight: 400)
        project.maxWidth = 130
        place(project, 2)
        if item.id == chosen { place(ComposerParts.glyph("\u{E73E}", size: 11, color: WindowsTheme.text), 3) }
        let button = Button()
        ComposerParts.styleFlat(button)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        SidebarStyle.least(SidebarStyle.choiceHeight, of: button)
        button.content = line
        try? AutomationProperties.setName(button, item.line)
        if item.id == chosen { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
        button.click.addHandler { [weak self] _, _ in self?.choose(item) }
        return button
    }

    private func choose(_ item: Item) {
        chosen = item.id
        show()
        pick(item.id)
        try? flyout.hide()
    }
}
