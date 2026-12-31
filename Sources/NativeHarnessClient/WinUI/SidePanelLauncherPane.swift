import Foundation
import Observation
import UWP
import WinUI

@MainActor
private final class MenuChoice {
    var isMade = false { didSet { act() } }
    var isOpen = false { didSet { act() } }
    private let make: @MainActor () -> Void

    init(_ make: @escaping @MainActor () -> Void) { self.make = make }

    private func act() {
        guard isMade, !isOpen else { return }
        isMade = false
        Task { @MainActor [make] in make() }
    }
}

@MainActor
final class SidePanelLauncherPane {
    struct Reading: Equatable {
        var choices: [WorkSurfaceTab] = []
        var pages: [WorkSurfaceTab] = []
        var tasks: [WorkSurfaceTab] = []
    }

    let view = ScrollViewer()
    private let read: @MainActor () -> Reading
    private let open: @MainActor (String) -> Void
    private let openPage: @MainActor (String) -> Void
    private let removePage: @MainActor (String) -> Void
    private let search = TextBox()
    private let stack = StackPanel()
    private let choices = StackPanel()
    private let pages = StackPanel()
    private let tasks = StackPanel()
    private let found = StackPanel()
    private var shown: Reading?
    private var listed: [WorkSurfaceTab]?
    private var reads = 0
    private var orderPlace = NewPlace()

    init(read: @escaping @MainActor () -> Reading, open: @escaping @MainActor (String) -> Void,
         openPage: @escaping @MainActor (String) -> Void, removePage: @escaping @MainActor (String) -> Void) {
        self.read = read
        self.open = open
        self.openPage = openPage
        self.removePage = removePage
        stack.spacing = 22
        stack.maxWidth = 552
        stack.padding = Thickness(left: 16, top: 28, right: 16, bottom: 28)
        stack.verticalAlignment = .center
        for part in [choices, pages, tasks] {
            part.spacing = 1
            stack.children.append(part)
        }
        let searchRow = SearchRow.style(search, words: L10n.string("Search tasks"), fill: WindowsTheme.subtleFill)
        searchRow.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        search.textChanged.addHandler { [weak self] _, _ in self?.list() }
        search.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter else { return }
            self.list()
            guard let first = self.listed?.first else { return }
            args.handled = true
            self.openTask(first.id)
        }
        found.spacing = 1
        for part in [Self.heading(L10n.string("Tasks")), searchRow, found] as [FrameworkElement] { tasks.children.append(part) }
        let ground = Grid()
        ground.children.append(stack)
        view.content = ground
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        try? AutomationProperties.setName(view, L10n.string("New tab"))
        follow()
    }

    func stop() {
        reads += 1
    }

    func focus() -> Bool {
        guard shown?.tasks.isEmpty == false else { return false }
        return (try? search.focus(.programmatic)) == true
    }

    private func follow() {
        reads += 1
        let current = reads
        let next = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.reads == current else { return }
                self.follow()
            }
        }
        draw(next)
    }

    private func draw(_ next: Reading) {
        let before = shown
        guard next != before else { return }
        let held = search.focusState == .unfocused ? KeptKeyboard(in: stack) : nil
        shown = next
        if next.choices != before?.choices {
            choices.children.clear()
            for choice in next.choices { choices.children.append(Self.row(choice) { [weak self] in self?.open(choice.id) }) }
        }
        if next.pages != before?.pages {
            pages.visibility = next.pages.isEmpty ? .collapsed : .visible
            pages.children.clear()
            pages.children.append(Self.heading(L10n.string("Pages in this task")))
            for page in next.pages {
                let button = Self.row(page, help: page.id) { [weak self] in self?.openPage(page.id) }
                button.contextFlyout = Self.removal(L10n.string("Remove from list")) { [weak self] in self?.removePage(page.id) }
                pages.children.append(button)
            }
        }
        tasks.visibility = next.tasks.isEmpty ? .collapsed : .visible
        let order = listed?.map(\.id)
        list()
        if let order, order != listed?.map(\.id) { orderPlace.appear() }
        held?.restore(in: stack)
    }

    private func openTask(_ id: String) {
        if orderPlace.takesPress { open(id) }
    }

    private func list() {
        let next = SidePanelLauncherList.shown(shown?.tasks ?? [], query: search.text)
        guard next != listed else { return }
        listed = next
        found.children.clear()
        if next.isEmpty {
            let empty = ComposerParts.label(L10n.string("No matching tasks"), size: 13)
            empty.margin = Thickness(left: 10, top: 8, right: 10, bottom: 8)
            found.children.append(empty)
        }
        for task in next { found.children.append(Self.row(task) { [weak self] in self?.openTask(task.id) }) }
    }

    static func removal(_ title: String, _ remove: @escaping @MainActor () -> Void) -> MenuFlyout {
        let menu = MenuFlyout(), choice = MenuChoice(remove)
        menu.items.append(TaskActions.item(title) { choice.isMade = true })
        menu.opening.addHandler { _, _ in choice.isOpen = true }
        menu.closed.addHandler { _, _ in choice.isOpen = false }
        return menu
    }

    static func heading(_ title: String) -> TextBlock {
        let heading = ComposerParts.label(title, size: 12, weight: 400)
        heading.margin = Thickness(left: 10, top: 0, right: 0, bottom: 5)
        return heading
    }

    static func row(_ tab: WorkSurfaceTab, help: String? = nil, action: @escaping @MainActor () -> Void) -> Button {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.sign(18, size: 12), SidebarStyle.star, SidebarStyle.auto])
        let icon = SidePanelTabGlyphs.element(for: tab)
        icon.horizontalAlignment = .center
        icon.verticalAlignment = .center
        line.children.append(icon)
        let color = tab.isAvailable ? WindowsTheme.text : WindowsTheme.tertiaryText
        let title = ComposerParts.label(tab.title, size: 13, color: color, weight: 400)
        try? Grid.setColumn(title, 1)
        line.children.append(title)
        if let words = tab.shortcut ?? tab.detail {
            let trailing = MiddleLabel(words, size: 12, color: WindowsTheme.tertiaryText, weight: 400, offersWhole: false)
            trailing.view.maxWidth = 180 * TextScale.shared.value.ratio(12)
            try? Grid.setColumn(trailing.view, 2)
            line.children.append(trailing.view)
        }
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.content = line
        SidebarStyle.least(34, of: button)
        button.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.isEnabled = tab.isAvailable
        try? AutomationProperties.setName(button, tab.title)
        KeptKeyboard.name(button, tab.id)
        try? AutomationProperties.setItemStatus(button, tab.detail ?? "")
        if let help {
            HoverHint.show(help, on: button)
        } else {
            try? ToolTipService.setToolTip(button, tab.detail.map { "\(tab.title) · \($0)" } ?? tab.title)
        }
        button.click.addHandler { _, _ in action() }
        return button
    }
}
