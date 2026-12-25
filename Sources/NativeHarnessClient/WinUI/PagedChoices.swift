import UWP
import WinUI

@MainActor
final class PagedChoices {
    nonisolated static let page = 50
    private static let near = 300.0

    let flyout = Flyout()
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private let choices: @MainActor () -> [PanelPicker.Choice]
    private var listed: [PanelPicker.Choice] = []
    private var drawn = 0

    init(_ name: String, choices: @escaping @MainActor () -> [PanelPicker.Choice]) {
        self.choices = choices
        list.spacing = 1
        list.xyFocusKeyboardNavigation = .enabled
        try? AutomationProperties.setName(list, name)
        scroller.content = list
        scroller.width = 400
        scroller.maxHeight = 420
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        InterfaceFonts.shared.fill(flyout, with: scroller)
        flyout.placement = .bottomEdgeAlignedLeft
        flyout.opening.addHandler { [weak self] _, _ in self?.fill() }
        flyout.opened.addHandler { [weak self] _, _ in
            guard let self, list.children.size > 0 else { return }
            _ = try? list.children.getAt(0)?.focus(.programmatic)
        }
        flyout.closed.addHandler { [weak self] _, _ in self?.empty() }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.addNearEnd() }
    }

    nonisolated static func next(after drawn: Int, of count: Int) -> Range<Int> {
        min(drawn, count)..<min(drawn + page, count)
    }

    private func fill() {
        empty()
        listed = choices()
        add()
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func empty() {
        list.children.clear()
        listed = []
        drawn = 0
    }

    private func addNearEnd() {
        guard drawn < listed.count,
              scroller.verticalOffset + scroller.viewportHeight + Self.near > list.actualHeight else { return }
        add()
    }

    private func add() {
        let next = Self.next(after: drawn, of: listed.count)
        for choice in listed[next] { list.children.append(row(choice)) }
        drawn = next.upperBound
    }

    private func row(_ choice: PanelPicker.Choice) -> Button {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.pixels(12)])
        let words = ComposerParts.label(DiffFileList.shortened(choice.title, to: 54), size: 13, color: WindowsTheme.text, weight: 400)
        words.verticalAlignment = .center
        line.children.append(words)
        let button = Button()
        if choice.isOn {
            let mark = ComposerParts.glyph(ConversationStyle.Glyph.check, size: 11, color: WindowsTheme.text)
            mark.verticalAlignment = .center
            try? Grid.setColumn(mark, 1)
            line.children.append(mark)
            try? AutomationProperties.setItemStatus(button, L10n.string("Selected"))
        }
        ComposerParts.styleFlat(button)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        button.minHeight = SidebarStyle.rowHeight
        button.content = line
        try? AutomationProperties.setName(button, choice.title)
        try? ToolTipService.setToolTip(button, choice.title)
        button.click.addHandler { [weak self] _, _ in
            choice.pick()
            try? self?.flyout.hide()
        }
        return button
    }
}
