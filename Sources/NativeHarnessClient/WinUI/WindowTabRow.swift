import Foundation
import UWP
import WinUI

@MainActor
final class WindowTabRow {
    struct Drawing: Equatable {
        var tabs: [WindowTab] = []
        var selection: WindowItem?
        var canReopenClosed = false
    }

    struct Actions {
        var select: @MainActor (WindowItem) -> Void = { _ in }
        var close: @MainActor (WindowItem) -> Void = { _ in }
        var closeOthers: @MainActor (WindowItem) -> Void = { _ in }
        var closeToRight: @MainActor (WindowItem) -> Void = { _ in }
        var togglePin: (@MainActor (WindowItem) -> Void)?
        var move: @MainActor (WindowItem, _ before: WindowItem?) -> Void = { _, _ in }
        var reopenClosed: @MainActor () -> Void = {}
        var newTab: @MainActor () -> Void = {}
    }

    private struct Drag {
        let item: WindowItem
        let start: Double
        var isMoving = false
    }

    static let tabHeight: Double = 36
    private static let addWidth: Double = 32
    private static let dragRoom: Double = 56
    private static let dragSlop: Double = 6
    private static let liftRoom: Double = 12

    let view = Grid()
    var actions = Actions()
    var taskDrag: TaskDrag?
    private let line = StackPanel()
    private let scroller = ScrollViewer()
    private let row = StackPanel()
    private let add = ComposerParts.iconButton("\u{E710}", name: L10n.string("New Tab"), size: 11,
                                               foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
    private var elements: [WindowItem: WindowTabElement] = [:]
    private var placed: [WindowItem] = []
    private var drawing = Drawing()
    private var drag: Drag?

    init() {
        view.height = WindowChrome.titleBarHeight
        view.padding = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        row.orientation = .horizontal
        scroller.content = row
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.verticalScrollMode = .disabled
        scroller.verticalScrollBarVisibility = .disabled
        scroller.height = Self.tabHeight
        line.orientation = .horizontal
        line.horizontalAlignment = .left
        line.verticalAlignment = .bottom
        line.children.append(scroller)
        add.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            try? ToolTipService.setToolTip(self.add, WindowsShortcut.newTab.named(L10n.string("New Tab")))
            return true
        }
        add.click.addHandler { [weak self] _, _ in self?.actions.newTab() }
        line.children.append(add)
        view.children.append(line)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        try? AutomationProperties.setName(row, L10n.string("Tabs"))
    }

    var interactive: [FrameworkElement] { [scroller, add] }

    func dropStrip(in root: UIElement) -> WindowDropGeometry.Strip? {
        guard let frame = TaskDrag.frame(of: view, in: root) else { return nil }
        let shown = drawing.tabs.compactMap { tab in
            elements[tab.id].flatMap { TaskDrag.frame(of: $0.view, in: root) }.map { (tab.id, $0) }
        }
        return .init(frame: frame, tabs: shown.map(\.1), ids: shown.map { AnyHashable($0.0) })
    }

    func show(_ next: Drawing) {
        guard next != drawing else { return }
        let before = drawing.selection
        drawing = next
        if let drag, !next.tabs.contains(where: { $0.id == drag.item }) {
            self.drag = nil
            taskDrag?.cancel()
        }
        for tab in next.tabs where elements[tab.id] == nil { elements[tab.id] = make(tab.id) }
        place(next.tabs.map(\.id))
        fit()
        guard drag == nil, next.selection != before, let shown = next.selection.flatMap({ elements[$0] }) else { return }
        try? view.updateLayout()
        try? shown.view.startBringIntoView()
    }

    private func place(_ order: [WindowItem]) {
        guard order != placed else { return }
        let held = drag.map(\.item).flatMap { order.contains($0) && placed.contains($0) ? $0 : nil }
        if let held {
            for item in placed where item != held {
                var index: UInt32 = 0
                if let view = elements[item]?.view, row.children.indexOf(view, &index) { row.children.removeAt(index) }
            }
            for (index, item) in order.enumerated() where item != held {
                if let view = elements[item]?.view { row.children.insertAt(UInt32(index), view) }
            }
        } else {
            row.keepChildren(order.compactMap { elements[$0]?.view }, shown: placed.compactMap { elements[$0]?.view })
        }
        placed = order
        let kept = Set(order)
        elements = elements.filter { kept.contains($0.key) }
    }

    private func fit() {
        let width = view.actualWidth
        guard width > 0, !drawing.tabs.isEmpty else { return }
        let pinned = Double(drawing.tabs.filter(\.isPinned).count) * WindowTabWidths.pinned
        let room = max(0, width - view.padding.left - Self.addWidth - Self.dragRoom)
        let widths = WindowTabWidths.widths(count: drawing.tabs.count(where: { !$0.isPinned }), room: room - pinned)
        var total: Double = 0
        for (index, tab) in drawing.tabs.enumerated() {
            let isSelected = tab.id == drawing.selection
            let width = tab.isPinned ? WindowTabWidths.pinned : isSelected ? widths.shown : widths.other
            let follows = index > 0 && !isSelected && drawing.tabs[index - 1].id != drawing.selection
            elements[tab.id]?.show(tab, isSelected: isSelected, width: width, showsDivider: follows)
            total += width
        }
        scroller.width = min(total, room)
    }

    private func make(_ item: WindowItem) -> WindowTabElement {
        let element = WindowTabElement()
        element.onSelect = { [weak self] in self?.actions.select(item) }
        element.onClose = { [weak self] in self?.close(item) }
        element.view.contextFlyout = menu(for: item)
        let view = element.view
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let element = self.elements[item], let args, let point = try? args.getCurrentPoint(self.row) else { return }
            if point.properties.isMiddleButtonPressed {
                element.isMiddlePressed = true
                args.handled = true
            } else if point.properties.isLeftButtonPressed {
                args.handled = true
                self.drag = Drag(item: item, start: Double(point.position.x))
                _ = try? element.view.capturePointer(args.pointer)
            }
        }
        view.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args, self.drag?.item == item, let point = try? args.getCurrentPoint(self.row) else { return }
            if !self.lifts(item, args) { self.moveDragged(to: Double(point.position.x)) }
            args.handled = true
        }
        view.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let element = self.elements[item], let args else { return }
            if self.drag?.item == item {
                self.drag = nil
                self.drop(item)
                _ = try? element.view.releasePointerCapture(args.pointer)
                args.handled = true
            } else if element.isMiddlePressed {
                element.isMiddlePressed = false
                args.handled = true
                self.close(item)
            }
        }
        view.pointerCaptureLost.addHandler { [weak self] _, _ in
            guard let self, self.drag?.item == item else { return }
            self.drag = nil
            self.taskDrag?.cancel()
        }
        view.pointerExited.addHandler { [weak self] _, _ in self?.elements[item]?.isMiddlePressed = false }
        taskDrag?.record(view) { [weak self] in self?.lift(of: item) }
        return element
    }

    private func lift(of item: WindowItem) -> TaskDrag.Start? {
        let subject = WindowDragSubject.windowTab(item)
        guard subject.task != nil, let tab = drawing.tabs.first(where: { $0.id == item }) else { return nil }
        let harness: HarnessKind? = if case let .task(kind) = tab.kind { kind } else { nil }
        return .init(subject: subject, preview: .init(title: tab.title, harness: harness))
    }

    private func lifts(_ item: WindowItem, _ args: PointerRoutedEventArgs) -> Bool {
        guard let taskDrag, let start = lift(of: item), let point = taskDrag.place(of: args),
              let strip = TaskDrag.frame(of: view, in: taskDrag.root) else { return false }
        if strip.insetBy(dx: 0, dy: -Self.liftRoom).contains(point) {
            if taskDrag.isDragging { taskDrag.cancel() }
            return false
        }
        if taskDrag.isDragging {
            taskDrag.move(start.subject, preview: start.preview, to: point)
        } else {
            taskDrag.begin(start, at: point) { [weak self] in self?.drag = nil }
        }
        return true
    }

    private func drop(_ item: WindowItem) {
        if let taskDrag, taskDrag.isDragging { taskDrag.end(.windowTab(item)) } else { actions.select(item) }
    }

    private func close(_ item: WindowItem) {
        guard drawing.tabs.contains(where: { $0.id == item && !$0.isPinned }) else { return }
        actions.close(item)
    }

    private func moveDragged(to x: Double) {
        guard var drag else { return }
        if !drag.isMoving {
            guard abs(x - drag.start) > Self.dragSlop else { return }
            drag.isMoving = true
            self.drag = drag
        }
        let tabs = drawing.tabs
        guard let index = tabs.firstIndex(where: { $0.id == drag.item }) else { return }
        let middles = middles()
        if index > 0, tabs[index - 1].isPinned == tabs[index].isPinned, x < middles[index - 1] {
            actions.move(drag.item, tabs[index - 1].id)
        } else if index + 1 < tabs.count, tabs[index + 1].isPinned == tabs[index].isPinned, x > middles[index + 1] {
            actions.move(drag.item, index + 2 < tabs.count ? tabs[index + 2].id : nil)
        }
    }

    private func middles() -> [Double] {
        var start: Double = 0
        return drawing.tabs.map { tab in
            let width = elements[tab.id]?.view.width ?? 0
            defer { start += width }
            return start + width / 2
        }
    }

    private func menu(for item: WindowItem) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            self.fill(menu, for: item)
        }
        return menu
    }

    private func fill(_ menu: MenuFlyout, for item: WindowItem) {
        let tabs = drawing.tabs
        guard let index = tabs.firstIndex(where: { $0.id == item }) else { return }
        func add(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let entry = TaskActions.item(title, action: action)
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        if let togglePin = actions.togglePin {
            add(L10n.string(tabs[index].isPinned ? "Unpin Tab" : "Pin Tab")) { togglePin(item) }
            menu.items.append(MenuFlyoutSeparator())
        }
        add(L10n.string("Close tab"), enabled: !tabs[index].isPinned) { [weak self] in self?.actions.close(item) }
        add(L10n.string("Close Other Tabs"), enabled: tabs.contains { $0.id != item && !$0.isPinned }) { [weak self] in
            self?.actions.closeOthers(item)
        }
        add(L10n.string("Close Tabs to the Right"), enabled: tabs[(index + 1)...].contains { !$0.isPinned }) { [weak self] in
            self?.actions.closeToRight(item)
        }
        menu.items.append(MenuFlyoutSeparator())
        add(L10n.string("Reopen Closed Tab"), enabled: drawing.canReopenClosed) { [weak self] in
            self?.actions.reopenClosed()
        }
    }
}

@MainActor
private final class WindowTabElement {
    private struct State: Equatable {
        var tab: WindowTab
        var isSelected: Bool
        var showsTitle: Bool
        var showsDivider: Bool
    }

    let view = Grid()
    var onSelect: @MainActor () -> Void = {}
    var onClose: @MainActor () -> Void = {}
    var isMiddlePressed = false
    private let plate = Border()
    private let divider = Rectangle()
    private let button = Button()
    private let content = Grid()
    private let mark = Border()
    private let title = SidebarStyle.label("", size: SidebarStyle.labelFontSize)
    private let status = Border()
    private let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 8,
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 4)
    private var drawn: State?
    private var isHovering = false

    init() {
        view.height = WindowTabRow.tabHeight
        view.background = SidebarStyle.clear
        plate.isHitTestVisible = false
        view.children.append(plate)
        divider.width = 1
        divider.height = 16
        divider.horizontalAlignment = .left
        divider.verticalAlignment = .center
        divider.fill = WindowsTheme.strongSeparator.brush
        divider.isHitTestVisible = false
        view.children.append(divider)

        mark.width = 16
        mark.height = 16
        mark.verticalAlignment = .center
        status.width = 14
        status.height = 14
        status.verticalAlignment = .center
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        content.columnSpacing = 8
        content.children.append(mark)
        try? Grid.setColumn(title, 1)
        content.children.append(title)
        try? Grid.setColumn(status, 2)
        content.children.append(status)
        ComposerParts.styleFlat(button, pointerOver: SidebarStyle.clear, pressed: SidebarStyle.clear)
        button.content = content
        button.isHitTestVisible = false
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.click.addHandler { [weak self] _, _ in self?.onSelect() }
        view.children.append(button)

        close.width = 20
        close.height = 20
        close.horizontalAlignment = .right
        close.margin = Thickness(left: 0, top: 0, right: 6, bottom: 0)
        close.isTabStop = false
        close.click.addHandler { [weak self] _, _ in self?.onClose() }
        view.children.append(close)
        view.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        view.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
    }

    private func hover(_ isHovering: Bool) {
        self.isHovering = isHovering
        drawPlate()
    }

    func show(_ tab: WindowTab, isSelected: Bool, width: Double, showsDivider: Bool) {
        if view.width != width { view.width = width }
        let state = State(tab: tab, isSelected: isSelected,
                          showsTitle: !tab.isPinned && (isSelected || width >= WindowTabWidths.titled),
                          showsDivider: showsDivider)
        guard state != drawn else { return }
        let before = drawn
        drawn = state
        if before?.tab.kind != tab.kind { mark.child = Self.mark(tab.kind) }
        if before?.tab.title != tab.title {
            title.text = tab.title
            try? AutomationProperties.setName(close, L10n.format("Close tab %@", tab.title))
        }
        if before?.tab.status != tab.status { status.child = tab.status.map(SidebarStatusMark.view) }
        title.fontWeight = UWP.FontWeight(weight: tab.hasUnreadUpdate && !isSelected ? 600 : 400)
        title.foreground = (isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        title.visibility = state.showsTitle ? .visible : .collapsed
        mark.horizontalAlignment = state.showsTitle ? .left : .center
        try? Grid.setColumnSpan(mark, state.showsTitle ? 1 : 3)
        content.columnSpacing = state.showsTitle ? 8 : 0
        var lines = [tab.title]
        if case let .task(harness) = tab.kind { lines.append(harness.displayName) }
        if let status = tab.status { lines.append(status.accessibilityName) }
        try? ToolTipService.setToolTip(view, lines.joined(separator: "\n"))
        let name = [tab.title] + (tab.status.map { [$0.accessibilityName] } ?? [])
        try? AutomationProperties.setName(button, name.joined(separator: ", "))
        try? AutomationProperties.setItemStatus(button, isSelected ? L10n.string("Selected") : "")
        drawPlate()
    }

    private func drawPlate() {
        guard let state = drawn else { return }
        let showsClose = !state.tab.isPinned && state.showsTitle && (isHovering || state.isSelected)
        close.visibility = showsClose ? .visible : .collapsed
        status.visibility = state.showsTitle && !showsClose && state.tab.status != nil ? .visible : .collapsed
        button.padding = state.showsTitle
            ? Thickness(left: 12, top: 0, right: showsClose ? 30 : 10, bottom: 0) : Thickness(left: 0, top: 0, right: 0, bottom: 0)
        divider.visibility = state.showsDivider && !isHovering ? .visible : .collapsed
        if state.isSelected {
            plate.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            plate.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 0, bottomLeft: 0)
            plate.background = WindowsTheme.canvas.brush
            plate.borderBrush = WindowChrome.layerStroke.brush
            plate.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 0)
        } else {
            plate.margin = Thickness(left: 2, top: 3, right: 2, bottom: 3)
            plate.cornerRadius = ConversationStyle.corners(6)
            plate.background = isHovering ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
            plate.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        }
    }

    private static func mark(_ kind: WindowTab.Kind) -> UIElement? {
        switch kind {
        case .newTask: SidebarStyle.glyph("\u{E70F}", size: 12, color: WindowsTheme.secondaryText)
        case let .task(harness): HarnessIcon.element(for: harness, size: 14)
        case let .split(isVertical):
            SidebarStyle.glyph(SidebarStyle.splitGlyph(isVertical: isVertical), size: 12, color: WindowsTheme.secondaryText)
        case .personalAgent: SidebarStyle.glyph("\u{E99A}", size: 12, color: WindowsTheme.secondaryText)
        }
    }
}
