import Foundation
import UWP
import WinUI

@MainActor
final class SidePanelStrip {
    @MainActor enum Kind {
        case panel, browserWindow, terminal

        fileprivate var words: (strip: String, add: String, end: String) {
            switch self {
            case .panel: (L10n.string("Tabs"), L10n.string("Open panel"), L10n.string("Close panel"))
            case .browserWindow: (L10n.string("Browser"), L10n.string("New Tab"), L10n.string("Dock Back into Panel"))
            case .terminal: (L10n.string("Terminal"), L10n.string("New terminal"), L10n.string("Hide terminal"))
            }
        }

        fileprivate var endGlyph: String { self == .terminal ? TaskTerminalPanel.glyph : SidePanelTabGlyphs.panel }

        func closeName(_ title: String) -> String {
            self == .terminal ? L10n.string("Close tab") : L10n.format("Close tab %@", title)
        }
    }

    struct Item: Equatable {
        var tab: WorkSurfaceTab
        var isShown = false
        var page: Page?

        var closesWithOthers: Bool {
            tab.isClosable && ![TaskSurfaceNavigationProjection.launcherID, TaskPanelDetail.surfaceID].contains(tab.id)
        }

        struct Page: Equatable {
            let key: UUID
            var address: String?
            var isOpen = false
        }
    }

    enum Action: Equatable {
        case show, close, closeOthers, closeToTheRight, rename, restart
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
    var offersEnd = true {
        didSet {
            guard offersEnd != oldValue else { return }
            end.visibility = offersEnd ? .visible : .collapsed
            fit()
        }
    }
    private let kind: Kind
    private let look = SidePanelStripLook.shown
    private let track = Border()
    private let bar = Grid()
    private let row = StackPanel()
    private let scroller = ScrollViewer()
    private let add: Button
    private let end: Button
    private let status = MiddleLabel(size: ConversationStyle.captionSize, weight: 400)
    private let trailing = StackPanel()
    private let expand = SidePanelStrip.button("\u{E740}", name: L10n.string("Expand panel"))
    private var drag: (drag: TaskDrag, owner: UUID)?
    private var items: [Item] = []
    private var tabs: [SidePanelTabView] = []
    private static let spacing: Double = 4
    private static let leastStatusWidth: Double = 44

    init(_ kind: Kind) {
        self.kind = kind
        let words = kind.words
        add = Self.button("\u{E710}", name: words.add)
        end = Self.button(kind.endGlyph, name: words.end)
        view.minHeight = look.height
        view.padding = Thickness(left: look.inset, top: 0, right: look.inset, bottom: 0)
        view.child = bar
        bar.columnSpacing = Self.spacing
        SidebarStyle.columns(bar, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto,
                                   SidebarStyle.auto])
        row.orientation = .horizontal
        row.spacing = Double(PanelTabMetrics.spacing)
        row.verticalAlignment = .center
        try? AutomationProperties.setName(row, words.strip)
        if look.isDesign {
            track.background = DesignPartColors.track.brush
            track.padding = DesignParts.even(look.trackPadding)
            track.verticalAlignment = .center
            track.child = row
            track.sizeChanged.addHandler { sender, change in
                guard let change, change.newSize.height != change.previousSize.height else { return }
                (sender as? Border)?.cornerRadius = ConversationStyle.corners(Double(change.newSize.height) / 2)
            }
            scroller.content = track
        } else {
            scroller.content = row
        }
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
        trailing.spacing = Self.spacing
        trailing.verticalAlignment = .center
        status.view.horizontalAlignment = .right
        status.view.visibility = .collapsed
        end.click.addHandler { [weak self] _, _ in self?.closePanel() }
        expand.click.addHandler { [weak self] _, _ in self?.toggleExpansion() }
        expand.visibility = .collapsed
        end.margin = Thickness(left: -Self.spacing, top: 0, right: 0, bottom: 0)
        for (column, part) in [(1, add), (2, status.view), (3, trailing), (4, expand), (5, end)] as [(Int32, FrameworkElement)] {
            try? Grid.setColumn(part, column)
            bar.children.append(part)
        }
        for part in [view, trailing] as [FrameworkElement] {
            part.sizeChanged.addHandler { [weak self] _, _ in
                self?.fit()
                Task { @MainActor in self?.reveal() }
            }
        }
        TextScale.shared.follow(self) { [weak self] in
            guard let self else { return }
            for tab in self.tabs { tab.fitWords() }
            self.fit()
        }
    }

    func offer(_ drag: TaskDrag, owner: UUID) {
        guard self.drag == nil else { return }
        self.drag = (drag, owner)
        for tab in tabs { offerDrag(on: tab) }
    }

    func dropStrip(in root: UIElement) -> WindowDropGeometry.Strip? {
        guard let frame = TaskDrag.frame(of: view, in: root) else { return nil }
        let shown = zip(items, tabs).compactMap { item, tab in
            TaskDrag.frame(of: tab.view, in: root).map { (item.tab.id, $0) }
        }
        return .init(frame: frame, tabs: shown.map(\.1), ids: shown.map { AnyHashable($0.0) })
    }

    private func offerDrag(on view: SidePanelTabView) {
        guard let (drag, owner) = drag else { return }
        let id = view.id
        let handle = TaskDrag.Handle(button: view.handle) { [weak self] in
            self?.tabs.first { $0.id == id }?.view
        }
        drag.offer(on: view.view, handle: handle) { [weak self] in
            guard let tab = self?.items.first(where: { $0.tab.id == id })?.tab else { return nil }
            return .init(subject: .panelTab(owner: owner, tab: tab.id), preview: .init(title: tab.title, harness: tab.harness))
        }
    }

    func offer(_ menu: MenuFlyout) {
        add.flyout = menu
    }

    func show(isExpanded: Bool) {
        let name = L10n.string(isExpanded ? "Restore split view" : "Expand panel")
        expand.content = ComposerParts.glyph(isExpanded ? "\u{E73F}" : "\u{E740}", size: 12)
        try? AutomationProperties.setName(expand, name)
        try? ToolTipService.setToolTip(expand, name)
        guard expand.visibility != .visible else { return }
        expand.visibility = .visible
        end.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        fit()
    }

    func describeAdd(_ help: String) {
        try? ToolTipService.setToolTip(add, help)
    }

    func describeEnd(_ help: String) {
        try? ToolTipService.setToolTip(end, help)
    }

    func show(status words: String?, isAlert: Bool = false) {
        status.show(words ?? "")
        status.foreground = (isAlert ? ComposerParts.red : WindowsTheme.secondaryText).brush
        fit()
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
        let old = tabs, held = old.enumerated().lazy.compactMap { index, tab in tab.held.map { (index, tab.id, $0) } }.first
        let kept = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tabs = items.map { kept[$0.tab.id] ?? makeView($0.tab.id) }
        row.keepChildren(tabs.map(\.view), shown: old.map(\.view))
        for (tab, item) in zip(tabs, items) { tab.show(item) }
        fit()
        if let (index, id, held) = held {
            if let tab = tabs.first(where: { $0.id == id }) {
                tab.focus(held.part, held.state)
            } else if !tabs.isEmpty {
                tabs[min(index, tabs.count - 1)].takeOver(held.state)
            }
        }
        if items.first(where: \.isShown)?.tab.id != shownBefore { reveal() }
    }

    func focusShown() {
        guard let shown = items.firstIndex(where: \.isShown), tabs.indices.contains(shown) else { return }
        try? scroller.updateLayout()
        tabs[shown].focus()
    }

    private func makeView(_ id: String) -> SidePanelTabView {
        let tab = SidePanelTabView(id, kind: kind)
        tab.perform = { [weak self] action in self?.perform(action, id) }
        tab.fill = { [weak self] menu in self?.fill(menu, for: id) }
        tab.onWidth = { [weak self] in self?.fit() }
        offerDrag(on: tab)
        return tab
    }

    private func fit() {
        let buttons = 1 + (expand.visibility == .visible ? 1.0 : 0) + (offersEnd ? 1.0 : 0)
        let columnGaps = expand.visibility == .visible ? 5.0 : 4.0
        let around = view.padding.left + view.padding.right + buttons * ComposerParts.buttonSize + columnGaps * Self.spacing
            + trailing.actualWidth
        let room = max(0, view.actualWidth - around)
        scroller.maxWidth = room
        let gaps = Double(PanelTabMetrics.spacing) * Double(max(0, tabs.count - 1)) + 2 * look.trackPadding
        if look.isDesign { track.visibility = tabs.isEmpty ? .collapsed : .visible }
        let widths = PanelTabMetrics.widths(natural: tabs.map { CGFloat($0.naturalWidth) },
                                            shown: items.firstIndex(where: \.isShown) ?? items.count, room: CGFloat(room - gaps))
        let left = room - gaps - Double(widths.reduce(0, +))
        status.view.visibility = status.words.isEmpty || left < Self.leastStatusWidth ? .collapsed : .visible
        guard room > 0 else { return }
        for (tab, width) in zip(tabs, widths) { tab.fit(Double(width)) }
    }

    private func reveal() {
        guard view.actualWidth > 0, let shown = items.firstIndex(where: \.isShown), tabs.indices.contains(shown) else { return }
        try? scroller.updateLayout()
        let widths = tabs.map { CGFloat($0.view.width) }
        let offset = PanelTabMetrics.offset(revealing: shown, widths: widths, from: CGFloat(scroller.horizontalOffset),
                                            room: CGFloat(scroller.viewportWidth - 2 * look.trackPadding))
        guard abs(Double(offset) - scroller.horizontalOffset) > 0.5 else { return }
        _ = try? scroller.changeView(Double(offset), nil, nil, true)
    }

    private static func button(_ glyph: String, name: String) -> Button {
        ComposerParts.iconButton(glyph, name: name, size: 12, foreground: WindowsTheme.secondaryText, fill: nil,
                                 radius: SidePanelStripLook.shown.buttonRadius)
    }

    private func fill(_ menu: MenuFlyout, for id: String) {
        menu.items.clear()
        guard let index = items.firstIndex(where: { $0.tab.id == id }) else { return }
        let item = items[index]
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
        if kind == .terminal {
            add("Rename…", .rename)
            add("Restart", .restart)
            menu.items.append(MenuFlyoutSeparator())
        }
        add("Close Tab", enabled: item.tab.isClosable, .close)
        add("Close Other Tabs", enabled: items.contains { $0.tab.id != id && $0.closesWithOthers }, .closeOthers)
        add("Close Tabs to the Right", enabled: items[(index + 1)...].contains(where: \.closesWithOthers), .closeToTheRight)
        DesignMenus.dress(menu, of: .titleBar)
    }
}
