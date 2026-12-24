import Foundation
import UWP
import WinUI

@MainActor
final class SidePanelStrip {
    struct Item: Equatable {
        var tab: WorkSurfaceTab
        var isShown = false
        var page: Page?

        struct Page: Equatable {
            let key: UUID
            var address: String?
            var isOpen = false
        }
    }

    enum Action: Equatable {
        case show, close, closeOthers, closeToTheRight
        case page(PageAction, UUID)
    }

    enum PageAction: Equatable {
        case newToTheRight, reload, duplicate, copyAddress, openOutside
        case mute(Bool)
    }

    let view = Border()
    var perform: @MainActor (Action, String) -> Void = { _, _ in }
    var addTab: @MainActor () -> Void = {}
    var closePanel: @MainActor () -> Void = {}
    var toggleExpansion: @MainActor () -> Void = {}
    private let bar = Grid()
    private let row = StackPanel()
    private let scroller = ScrollViewer()
    private let add: Button
    private let trailing = StackPanel()
    private let expand = SidePanelStrip.button("\u{E740}", name: L10n.string("Expand panel"))
    private var drag: (drag: TaskDrag, owner: UUID)?
    private var items: [Item] = []
    private var tabs: [SidePanelTabView] = []
    private static let height: Double = 40

    init(name: String, addName: String) {
        add = Self.button("\u{E710}", name: addName)
        view.height = Self.height
        view.padding = Thickness(left: 8, top: 0, right: 6, bottom: 0)
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.child = bar
        bar.columnSpacing = 4
        SidebarStyle.columns(bar, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto,
                                   SidebarStyle.auto])
        row.orientation = .horizontal
        row.spacing = Double(PanelTabMetrics.spacing)
        row.verticalAlignment = .center
        try? AutomationProperties.setName(row, name)
        scroller.content = row
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.verticalScrollMode = .disabled
        scroller.verticalScrollBarVisibility = .disabled
        bar.children.append(scroller)
        add.click.addHandler { [weak self] _, _ in
            guard let self, self.add.flyout == nil else { return }
            self.addTab()
        }
        trailing.orientation = .horizontal
        trailing.spacing = 2
        trailing.verticalAlignment = .center
        let close = Self.button("\u{E711}", name: L10n.string("Close panel"))
        close.click.addHandler { [weak self] _, _ in self?.closePanel() }
        expand.click.addHandler { [weak self] _, _ in self?.toggleExpansion() }
        expand.visibility = .collapsed
        for (column, part) in [(1, add), (3, trailing), (4, expand), (5, close)] as [(Int32, FrameworkElement)] {
            try? Grid.setColumn(part, column)
            bar.children.append(part)
        }
        for part in [view, trailing] as [FrameworkElement] {
            part.sizeChanged.addHandler { [weak self] _, _ in
                self?.fit()
                Task { @MainActor in self?.reveal() }
            }
        }
    }

    func offer(_ drag: TaskDrag, owner: UUID) {
        guard self.drag == nil else { return }
        self.drag = (drag, owner)
        for index in tabs.indices { offerDrag(at: index) }
    }

    func dropStrip(in root: UIElement) -> WindowDropGeometry.Strip? {
        guard let frame = TaskDrag.frame(of: view, in: root) else { return nil }
        let shown = zip(items, tabs).compactMap { item, tab in
            TaskDrag.frame(of: tab.view, in: root).map { (item.tab.id, $0) }
        }
        return .init(frame: frame, tabs: shown.map(\.1), ids: shown.map { AnyHashable($0.0) })
    }

    private func offerDrag(at index: Int) {
        guard let (drag, owner) = drag else { return }
        let handle = TaskDrag.Handle(button: tabs[index].handle) { [weak self] in
            guard let self, self.tabs.indices.contains(index) else { return nil }
            return self.tabs[index].view
        }
        drag.offer(on: tabs[index].view, handle: handle) { [weak self] in
            guard let self, self.items.indices.contains(index) else { return nil }
            let tab = self.items[index].tab
            return .init(subject: .panelTab(owner: owner, tab: tab.id), preview: .init(title: tab.title, harness: tab.harness))
        }
    }

    func offer(_ menu: MenuFlyout) {
        add.flyout = menu
    }

    func show(isExpanded: Bool) {
        let name = L10n.string(isExpanded ? "Restore split view" : "Expand panel")
        expand.content = ComposerParts.glyph(isExpanded ? "\u{E73F}" : "\u{E740}", size: 11)
        try? AutomationProperties.setName(expand, name)
        try? ToolTipService.setToolTip(expand, name)
        guard expand.visibility != .visible else { return }
        expand.visibility = .visible
        fit()
    }

    func describeAdd(_ help: String) {
        try? ToolTipService.setToolTip(add, help)
    }

    func show(actions: [FrameworkElement]) {
        trailing.children.clear()
        for action in actions {
            action.verticalAlignment = .center
            trailing.children.append(action)
        }
    }

    func show(_ items: [Item]) {
        guard items != self.items else { return }
        let shownBefore = self.items.first(where: \.isShown)?.tab.id
        self.items = items
        while tabs.count > items.count {
            tabs.removeLast()
            row.children.removeAtEnd()
        }
        while tabs.count < items.count { addView() }
        for (tab, item) in zip(tabs, items) { tab.show(item) }
        fit()
        if items.first(where: \.isShown)?.tab.id != shownBefore { reveal() }
    }

    func focusShown() {
        guard let shown = items.firstIndex(where: \.isShown), tabs.indices.contains(shown) else { return }
        try? scroller.updateLayout()
        tabs[shown].focus()
    }

    private func addView() {
        let index = tabs.count
        let tab = SidePanelTabView()
        tab.perform = { [weak self] action in
            guard let self, self.items.indices.contains(index) else { return }
            self.perform(action, self.items[index].tab.id)
        }
        tab.fill = { [weak self] menu in self?.fill(menu, at: index) }
        tabs.append(tab)
        row.children.append(tab.view)
        offerDrag(at: index)
    }

    private func fit() {
        let buttons = expand.visibility == .visible ? 3.0 : 2.0
        let around = view.padding.left + view.padding.right + buttons * 26 + 5 * bar.columnSpacing + trailing.actualWidth
        let room = max(0, view.actualWidth - around)
        scroller.maxWidth = room
        guard room > 0, !tabs.isEmpty else { return }
        let gaps = Double(PanelTabMetrics.spacing) * Double(tabs.count - 1)
        let widths = PanelTabMetrics.widths(natural: tabs.map { CGFloat($0.naturalWidth) },
                                            shown: items.firstIndex(where: \.isShown) ?? items.count, room: CGFloat(room - gaps))
        for (tab, width) in zip(tabs, widths) { tab.fit(Double(width)) }
    }

    private func reveal() {
        guard view.actualWidth > 0, let shown = items.firstIndex(where: \.isShown), tabs.indices.contains(shown) else { return }
        try? scroller.updateLayout()
        let widths = tabs.map { CGFloat($0.view.width) }
        let offset = PanelTabMetrics.offset(revealing: shown, widths: widths, from: CGFloat(scroller.horizontalOffset),
                                            room: CGFloat(scroller.viewportWidth))
        guard abs(Double(offset) - scroller.horizontalOffset) > 0.5 else { return }
        _ = try? scroller.changeView(Double(offset), nil, nil, true)
    }

    private static func button(_ glyph: String, name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText, fill: nil,
                                              radius: 7)
        button.width = 26
        button.height = 26
        button.verticalAlignment = .center
        return button
    }

    private func fill(_ menu: MenuFlyout, at index: Int) {
        menu.items.clear()
        guard items.indices.contains(index) else { return }
        let item = items[index], id = item.tab.id
        func add(_ title: String, enabled: Bool = true, _ action: Action) {
            let entry = TaskActions.item(L10n.string(title)) { [weak self] in self?.perform(action, id) }
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        if let page = item.page {
            let isMuted = item.tab.isMuted
            add("New Tab to the Right", .page(.newToTheRight, page.key))
            add("Reload", enabled: page.isOpen, .page(.reload, page.key))
            add("Duplicate", .page(.duplicate, page.key))
            if page.isOpen { add(isMuted ? "Unmute Tab" : "Mute Tab", .page(.mute(!isMuted), page.key)) }
            if BrowserTabAddress.copiable(page.address) != nil { add("Copy URL", .page(.copyAddress, page.key)) }
            if BrowserTabAddress.external(page.address) != nil {
                add("Open in External Browser", .page(.openOutside, page.key))
            }
            menu.items.append(MenuFlyoutSeparator())
        }
        add("Close Tab", .close)
        add("Close Other Tabs", enabled: items.count > 1, .closeOthers)
        add("Close Tabs to the Right", enabled: index + 1 < items.count, .closeToTheRight)
    }
}

@MainActor
private final class SidePanelTabView {
    let view = Grid()
    var perform: @MainActor (SidePanelStrip.Action) -> Void = { _ in }
    var fill: @MainActor (MenuFlyout) -> Void = { _ in }
    private(set) var naturalWidth: Double = 0
    private let button = Button()
    private let mute: Button
    private let close: Button
    private let icon = Border()
    private let title = ComposerParts.label("", size: 12)
    private let waits = SidePanelTabMark.dot()
    private let agent = SidePanelTabMark.sparkles()
    private let menu = MenuFlyout()
    private var drawn: SidePanelStrip.Item?

    init() {
        close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 9,
                                         foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        mute = ComposerParts.iconButton("\u{E767}", name: L10n.string("Mute Tab"), size: 11,
                                        foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        view.height = 26
        view.cornerRadius = ComposerParts.corners(6)
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let words = Grid()
        words.columnSpacing = 6
        SidebarStyle.columns(words, [SidebarStyle.auto, SidebarStyle.star])
        icon.width = 16
        icon.height = 16
        let marked = Grid()
        marked.width = 24
        marked.height = 24
        marked.margin = Thickness(left: -4, top: -4, right: -4, bottom: -4)
        for part in [icon, waits, agent] as [FrameworkElement] { marked.children.append(part) }
        for (column, part) in ([marked, title] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            words.children.append(part)
        }
        ComposerParts.styleFlat(button)
        button.height = 26
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 8, top: 0, right: 6, bottom: 0)
        button.content = words
        button.click.addHandler { [weak self] _, _ in self?.perform(.show) }
        view.children.append(button)
        mute.width = 20
        mute.height = 20
        mute.visibility = .collapsed
        mute.click.addHandler { [weak self] _, _ in
            guard let self, let item = self.drawn, let page = item.page else { return }
            self.perform(.page(.mute(item.tab.audio != .muted), page.key))
        }
        try? Grid.setColumn(mute, 1)
        view.children.append(mute)
        close.width = 20
        close.height = 20
        close.margin = Thickness(left: 0, top: 0, right: 3, bottom: 0)
        close.click.addHandler { [weak self] _, _ in self?.perform(.close) }
        try? Grid.setColumn(close, 2)
        view.children.append(close)
        menu.opening.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.fill(self.menu)
        }
        view.contextFlyout = menu
        view.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let tab = sender as? UIElement, let point = try? args.getCurrentPoint(tab),
                  point.properties.isMiddleButtonPressed else { return }
            args.handled = true
            self.perform(.close)
        }
    }

    var handle: ButtonBase { button }

    func focus() {
        _ = try? button.focus(.programmatic)
    }

    func show(_ item: SidePanelStrip.Item) {
        guard item != drawn else { return }
        let before = drawn
        drawn = item
        let tab = item.tab
        view.background = item.isShown ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        title.text = tab.title
        title.foreground = (item.isShown ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        close.isEnabled = tab.isClosable
        if before.map({ Self.looks($0.tab) != Self.looks(tab) }) ?? true { icon.child = Self.mark(tab) }
        if before?.tab.audio != tab.audio || before?.tab.title != tab.title { drawMute(tab) }
        waits.visibility = tab.waitNote == nil ? .collapsed : .visible
        agent.visibility = tab.isAgentUsing ? .visible : .collapsed
        let states = [tab.waitNote ?? "", tab.isAgentUsing ? L10n.string("The agent is using this tab") : ""]
        try? AutomationProperties.setName(button, tab.title)
        try? AutomationProperties.setItemStatus(button, Self.lines([item.isShown ? L10n.string("Selected") : ""] + states, ", "))
        try? AutomationProperties.setName(close, L10n.format("Close tab %@", tab.title))
        try? ToolTipService.setToolTip(button, Self.lines([tab.title, tab.detail ?? item.page?.address ?? ""] + states, "\n"))
        try? title.measure(.init(width: .infinity, height: .infinity))
        naturalWidth = 8 + 16 + 6 + Double(title.desiredSize.width).rounded(.up) + (canMute ? mute.width : 0) + 6 + 23
    }

    private var canMute: Bool { drawn?.tab.audio != nil && drawn?.page?.isOpen == true }

    private func drawMute(_ tab: WorkSurfaceTab) {
        let isMuted = tab.audio == .muted
        (mute.content as? FontIcon)?.glyph = isMuted ? "\u{E74F}" : "\u{E767}"
        try? AutomationProperties.setName(mute, L10n.format(isMuted ? "Unmute tab %@" : "Mute tab %@", tab.title))
        try? ToolTipService.setToolTip(mute, L10n.string(isMuted ? "Unmute Tab" : "Mute Tab"))
    }

    private static func lines(_ texts: [String], _ separator: String) -> String {
        texts.filter { !$0.isEmpty }.joined(separator: separator)
    }

    func fit(_ width: Double) {
        view.width = width
        let isTitled = width >= min(Double(PanelTabMetrics.titledWidth), naturalWidth) - 0.5
        let shown: Visibility = isTitled ? .visible : .collapsed
        title.visibility = shown
        mute.visibility = isTitled && canMute ? .visible : .collapsed
        close.visibility = shown
        button.padding = Thickness(left: 8, top: 0, right: isTitled ? 6 : 0, bottom: 0)
    }

    private struct Looks: Equatable {
        var isLoading: Bool, isDiscarded: Bool
        var harness: HarnessKind?
        var favicon: Data?
        var symbol: String
    }

    private static func looks(_ tab: WorkSurfaceTab) -> Looks {
        Looks(isLoading: tab.isLoading, isDiscarded: tab.isDiscarded, harness: tab.harness, favicon: tab.favicon,
              symbol: tab.systemName)
    }

    private static func mark(_ tab: WorkSurfaceTab) -> UIElement {
        if tab.isLoading { return ConversationStyle.spinner(size: 12) }
        let mark = SidePanelTabGlyphs.element(for: tab, size: 14)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        mark.opacity = tab.isDiscarded ? 0.55 : 1
        return mark
    }
}

@MainActor
private enum SidePanelTabMark {
    static func dot() -> FrameworkElement {
        let dot = Ellipse()
        dot.fill = ComposerParts.orange.brush
        return ringed(dot, size: 7, at: .top)
    }

    static func sparkles() -> FrameworkElement {
        let mark = ComposerParts.glyph("\u{E945}", size: 8, color: WindowsTheme.accent)
        return ringed(mark, size: 9, at: .bottom)
    }

    private static func ringed(_ mark: FrameworkElement, size: Double, at edge: VerticalAlignment) -> FrameworkElement {
        let ring = Border()
        ring.width = size + 3
        ring.height = size + 3
        ring.cornerRadius = ComposerParts.corners((size + 3) / 2)
        ring.background = WindowsTheme.canvasShade.brush
        ring.padding = Thickness(left: 1.5, top: 1.5, right: 1.5, bottom: 1.5)
        ring.horizontalAlignment = .right
        ring.verticalAlignment = edge
        ring.isHitTestVisible = false
        ring.visibility = .collapsed
        ring.child = mark
        return ring
    }
}

@MainActor
enum SidePanelTabGlyphs {
    static func element(for tab: WorkSurfaceTab, size: Double) -> FrameworkElement {
        if let harness = tab.harness, let icon = HarnessIcon.element(for: harness, size: size) { return icon }
        if let favicon = tab.favicon, !favicon.isEmpty { return PackagedImage.element(favicon, size: size) }
        let code = TaskSurfaceNavigationProjection.filePath(inTab: tab.id).map { RailCards.glyph(URL(filePath: $0)) }
            ?? glyph(tab.systemName)
        return ComposerParts.glyph(code, size: size - 2)
    }

    static func glyph(_ systemName: String) -> String {
        switch systemName {
        case "plus.rectangle": "\u{E8A5}"
        case "globe": "\u{E774}"
        case "terminal": "\u{E756}"
        case "plus": "\u{E710}"
        default: CommandPaletteGlyphs.glyph(systemName)
        }
    }
}
