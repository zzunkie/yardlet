import Foundation
import UWP
import WinUI

@MainActor
final class SidebarPage {
    let view = Grid()
    let place: SidebarPlace
    let head = StackPanel()
    let foot = Border()
    var onBack: () -> Void = {}
    var onReplaced: () -> Void = {}
    var onNearEnd: () -> Void = {}
    var chosenRow: () -> Control? = { nil }
    var search: TextBox?
    fileprivate(set) var hasKeyboard = false
    private let scroller = ScrollViewer()
    private var backRow = Button()

    static let rowHeight: Double = 32
    private static let near = 600.0

    init(_ place: SidebarPlace, title: String, list: FrameworkElement) {
        self.place = place
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        backRow = Self.action(ConversationStyle.Glyph.chevronLeft, title, weight: 500) { [weak self] in self?.onBack() }
        let words = L10n.string("Back to tasks")
        try? AutomationProperties.setName(backRow, words)
        try? ToolTipService.setToolTip(backRow, words)
        head.children.append(backRow)
        view.children.append(head)
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = list
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.moved() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.moved() }
        list.sizeChanged.addHandler { [weak self] _, _ in self?.moved() }
        try? Grid.setRow(scroller, 1)
        view.children.append(scroller)
        foot.borderBrush = WindowsTheme.separator.brush
        foot.padding = Thickness(left: 0, top: 5, right: 0, bottom: 5)
        foot.visibility = .collapsed
        try? Grid.setRow(foot, 2)
        view.children.append(foot)
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        view.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled, args.key == .escape else { return }
            args.handled = true
            self.onBack()
        }
    }

    private func moved() {
        guard scroller.viewportHeight > 0, scroller.verticalOffset > scroller.scrollableHeight - Self.near else { return }
        onNearEnd()
    }

    func show(foot content: FrameworkElement, underLine: Bool = true) {
        foot.child = content
        foot.borderThickness = Thickness(left: 0, top: underLine ? 1 : 0, right: 0, bottom: 0)
        foot.visibility = .visible
    }

    func focus() {
        try? view.updateLayout()
        if let row = chosenRow(), (try? row.focus(.programmatic)) == true { return }
        if let search, (try? search.focus(.programmatic)) == true { return }
        _ = try? backRow.focus(.programmatic)
    }

    func focusSearch() {
        try? view.updateLayout()
        _ = try? search?.focus(.programmatic)
        try? search?.selectAll()
    }

    static func action(_ glyph: String, _ title: String, weight: UInt16 = 400, color: ThemeColor = WindowsTheme.text,
                       isFilled: Bool = false, perform: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button)
        if isFilled { button.background = WindowsTheme.hoverFill.brush }
        SidebarStyle.least(rowHeight, of: button)
        button.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        button.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        let line = Grid()
        SidebarStyle.columns(line, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        let mark = SidebarStyle.glyph(glyph, size: 12, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        line.children.append(mark)
        let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: color)
        words.fontWeight = UWP.FontWeight(weight: weight)
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        button.content = line
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in perform() }
        return button
    }
}

@MainActor
final class SidebarColumn {
    let view = Grid()
    var onShow: () -> Void = {}
    private(set) var page: SidebarPage?
    private let sidebar: TaskSidebar
    private let tabs: SidebarTabRow?

    init(_ sidebar: TaskSidebar, tabs: SidebarTabRow? = nil) {
        self.sidebar = sidebar
        self.tabs = tabs
        if let tabs {
            MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star])
            view.children.append(tabs.view)
            try? Grid.setRow(sidebar.view, 1)
        }
        view.children.append(sidebar.view)
        sidebar.column = self
    }

    func show(_ next: SidebarPage) {
        onShow()
        guard page !== next else { return }
        if let page {
            remove(page)
            page.onReplaced()
        }
        page = next
        sidebar.view.visibility = .collapsed
        tabs?.isCovered = true
        if tabs != nil { try? Grid.setRowSpan(next.view, 2) }
        view.children.append(next.view)
        sidebar.columnChanged()
        Task { [weak self, weak next] in
            guard let self, let next, self.page === next else { return }
            next.focus()
        }
    }

    func close(_ old: SidebarPage, returns: Bool = false) {
        guard page === old else { return }
        let hadKeyboard = old.hasKeyboard
        remove(old)
        tabs?.isCovered = false
        sidebar.view.visibility = .visible
        sidebar.columnChanged()
        guard hadKeyboard else { return }
        if returns { return sidebar.focusRow(of: old.place) }
        Task { [weak self] in
            if let self, self.page == nil { self.sidebar.focusRow() }
        }
    }

    private func remove(_ old: SidebarPage) {
        page = nil
        var index: UInt32 = 0
        if view.children.indexOf(old.view, &index) { view.children.removeAt(index) }
        old.hasKeyboard = false
    }
}
