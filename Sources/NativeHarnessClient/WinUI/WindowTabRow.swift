import Foundation
import UWP
import WinUI

@MainActor
final class WindowTabRow {
    struct Drawing: Equatable {
        var tabs: [WindowTab] = []
        var selection: WindowItem?
        var canReopenClosed = false
        var looks: [WindowItem: AgentAvatar.Look] = [:]

        var shownTab: WindowTab? { tabs.first { $0.id == selection } }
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
        var splitMenu: (@MainActor () -> MenuFlyout)?
    }

    private struct Drag {
        let item: WindowItem
        let start: Double
        let order: [WindowItem]
        var isMoving = false
    }

    private static let addWidth: Double = 32
    private static let dragRoom: Double = 56
    private static let dragSlop: Double = 6
    private static let liftRoom: Double = 12

    let view = Grid()
    var actions = Actions()
    var taskDrag: TaskDrag?
    private let scroller = ScrollViewer()
    private let row = StackPanel()
    private let headLine = WindowTabShape.line()
    private let tailLine = WindowTabShape.line()
    private let look = TitleBarLook.shown
    private let track = Border()
    private let add = WindowTabRow.addButton()
    private var ends: [Border] = []
    private var elements: [WindowItem: WindowTabElement] = [:]
    private var placed: [WindowItem] = []
    private var drawing = Drawing()
    private var drag: Drag?

    init() {
        SidebarStyle.columns(view, [SidebarStyle.pixels(look.tabLead), SidebarStyle.auto, SidebarStyle.star])
        if !look.isDesign { drawLead() }
        let strip = StackPanel()
        strip.orientation = .horizontal
        row.orientation = .horizontal
        ends = [headLine, tailLine].map { Self.end(look.isDesign ? nil : $0, width: look.tabInset) }
        strip.children.append(ends[0])
        strip.children.append(row)
        strip.children.append(ends[1])
        if look.isDesign {
            track.background = DesignPartColors.track.brush
            strip.verticalAlignment = .center
            track.child = strip
            scroller.content = track
        } else {
            scroller.content = strip
        }
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.verticalScrollMode = .disabled
        scroller.verticalScrollBarVisibility = .disabled
        scroller.verticalAlignment = look.isDesign ? .center : .bottom
        try? Grid.setColumn(scroller, 1)
        view.children.append(scroller)
        if !look.isDesign {
            let rest = WindowTabShape.line()
            try? Grid.setColumn(rest, 2)
            view.children.append(rest)
        }
        add.horizontalAlignment = .left
        add.verticalAlignment = look.isDesign ? .center : .bottom
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            try? ToolTipService.setToolTip(self.add, WindowsShortcut.newTab.named(L10n.string("New Tab")))
            for element in self.elements.values { element.describeClose() }
            return true
        }
        add.click.addHandler { [weak self] _, _ in self?.actions.newTab() }
        try? Grid.setColumn(add, 2)
        view.children.append(add)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.bringShownIntoView() }
        try? AutomationProperties.setName(row, L10n.string("Tabs"))
        fitHeight()
        TextScale.shared.follow(self) { [weak self] in self?.fitHeight() }
    }

    private func drawLead() {
        let lead = Border()
        lead.width = 1
        lead.height = 16
        lead.horizontalAlignment = .right
        lead.verticalAlignment = .center
        lead.background = WindowsTheme.separator.brush
        view.children.append(lead)
        view.children.append(WindowTabShape.line())
    }

    private static func addButton() -> Button {
        let name = L10n.string("New Tab"), glyph = "\u{E710}"
        guard !TitleBarLook.shown.isDesign else { return DesignParts.iconButton(glyph, name: name) {} }
        return ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
    }

    private func fitHeight() {
        let height = WindowTabShape.shownHeight
        view.height = TitleBarRow(tabHeight: height).height
        scroller.height = height + 2 * look.trackInset
        if look.isDesign { track.cornerRadius = ConversationStyle.corners(height / 2 + look.trackInset) }
        for end in ends { end.height = height }
        add.margin = Thickness(left: 4, top: 0, right: 0,
                               bottom: look.isDesign ? 0 : (height - ComposerParts.buttonSize) / 2)
        for element in elements.values { element.show(height: height) }
    }

    private static func end(_ line: Border?, width: Double) -> Border {
        let end = Border()
        end.width = width
        end.child = line
        return end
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
        guard drag == nil, next.selection != before else { return }
        try? view.updateLayout()
        bringShownIntoView()
    }

    private func bringShownIntoView() {
        guard drag == nil, let shown = drawing.selection.flatMap({ elements[$0] }) else { return }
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
        let room = max(0, width - look.tabLead - 2 * look.tabInset - Self.addWidth - Self.dragRoom)
        let widths = WindowTabWidths.widths(count: drawing.tabs.count(where: { !$0.isPinned }), room: room - pinned)
        var total: Double = 0
        let shown = drawing.tabs.firstIndex { $0.id == drawing.selection }
        for (index, tab) in drawing.tabs.enumerated() {
            let isSelected = index == shown
            let width = tab.isPinned ? WindowTabWidths.pinned : isSelected ? widths.shown : widths.other
            let showsDivider = index > 0 && !isSelected && shown != index - 1
            elements[tab.id]?.show(tab, look: drawing.looks[tab.id], isSelected: isSelected, width: width,
                                   showsDivider: showsDivider, isAfterShown: shown == index - 1,
                                   isBeforeShown: shown == index + 1)
            total += width
        }
        headLine.margin = Thickness(left: 0, top: 0, right: shown == 0 ? WindowTabShape.footRadius : 0, bottom: 0)
        let endsShown = shown == drawing.tabs.count - 1
        tailLine.margin = Thickness(left: endsShown ? WindowTabShape.footRadius : 0, top: 0, right: 0, bottom: 0)
        scroller.width = min(total, room) + 2 * look.tabInset
    }

    private func make(_ item: WindowItem) -> WindowTabElement {
        let element = WindowTabElement { [weak self] in self?.actions.splitMenu?() }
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
                self.drag = Drag(item: item, start: Double(point.position.x), order: self.drawing.tabs.map(\.id))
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
            if let held = self.drag, held.item == item {
                self.drag = nil
                self.fade(item, isOut: false)
                if !self.drop(item) {
                    self.drag = held
                    self.putBack()
                }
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
            self.putBack()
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
            if taskDrag.isDragging {
                taskDrag.cancel()
                fade(item, isOut: false)
            }
            return false
        }
        if taskDrag.isDragging {
            taskDrag.move(start, to: point)
        } else {
            taskDrag.begin(start, at: point) { [weak self] in self?.putBack() }
            fade(item, isOut: true)
        }
        return true
    }

    private func fade(_ item: WindowItem, isOut: Bool) { elements[item]?.view.opacity = isOut ? 0.45 : 1 }

    func takeEscape(of root: UIElement) {
        root.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, self.drag?.isMoving == true, let args, args.key == .escape else { return }
            args.handled = true
            self.putBack()
        }
    }

    private func putBack() {
        guard let drag else { return }
        self.drag = nil
        fade(drag.item, isOut: false)
        taskDrag?.cancel()
        let now = drawing.tabs.map(\.id)
        guard drag.isMoving, now != drag.order, now.contains(drag.item) else { return }
        QAEventLog.shared.write("tab drag: put back")
        actions.move(drag.item, Self.next(after: drag.item, in: drag.order, among: now))
    }

    static func next(after item: WindowItem, in order: [WindowItem], among now: [WindowItem]) -> WindowItem? {
        guard let index = order.firstIndex(of: item) else { return nil }
        return order[(index + 1)...].first(where: now.contains)
    }

    private func drop(_ item: WindowItem) -> Bool {
        if let taskDrag, taskDrag.isDragging, let start = lift(of: item) { return taskDrag.end(start) }
        actions.select(item)
        return true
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
        DesignMenus.dress(menu, of: .titleBar)
    }
}

@MainActor
private final class WindowTabElement {
    private struct State: Equatable {
        var tab: WindowTab
        var look: AgentAvatar.Look?
        var isSelected: Bool
        var showsTitle: Bool
        var showsDivider: Bool
        var isAfterShown: Bool
        var isBeforeShown: Bool
    }

    let view = Grid()
    var onSelect: @MainActor () -> Void = {}
    var onClose: @MainActor () -> Void = {}
    var isMiddlePressed = false
    private let look = TitleBarLook.shown
    private let plate = Border()
    private let divider = Rectangle()
    private let button = Button()
    private let content = Grid()
    private let mark = Border()
    private let title = SidebarStyle.label("", size: 13)
    private let line = WindowTabShape.line()
    private let status = Border()
    private let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 9,
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 9, side: 18)
    private let makeMenu: @MainActor () -> MenuFlyout?
    private var menuTitle: SplitTitle?
    private var ground: WindowTabGround?
    private var drawn: State?
    private var isHovering = false
    private var closeHint = ""

    init(makeMenu: @escaping @MainActor () -> MenuFlyout?) {
        self.makeMenu = makeMenu
        view.height = WindowTabShape.shownHeight
        view.background = SidebarStyle.clear
        plate.isHitTestVisible = false
        view.children.append(plate)
        if look.isDesign {
            roundPlate()
            plate.borderThickness = DesignParts.even(DesignPanel.Kind.lifted.border)
        } else {
            plate.margin = Thickness(left: 2, top: 3, right: 2, bottom: 3)
            plate.cornerRadius = ConversationStyle.corners(6)
            drawLines()
        }

        SidebarStyle.leastSquare(16, of: mark)
        SidebarStyle.leastSquare(14, of: status)
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        content.columnSpacing = Self.spacing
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

        close.horizontalAlignment = .right
        close.margin = Thickness(left: 0, top: 0, right: look.tabCloseEnd, bottom: 0)
        close.isTabStop = false
        close.click.addHandler { [weak self] _, _ in self?.onClose() }
        view.children.append(close)
        view.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        view.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
    }

    private func drawLines() {
        view.children.append(line)
        divider.width = 1
        divider.height = 12
        divider.horizontalAlignment = .left
        divider.verticalAlignment = .center
        divider.fill = WindowsTheme.strongSeparator.brush
        divider.isHitTestVisible = false
        view.children.append(divider)
    }

    private func roundPlate() { plate.cornerRadius = ConversationStyle.corners(view.height / 2) }

    private func hover(_ isHovering: Bool) {
        self.isHovering = isHovering
        drawPlate()
    }

    func show(_ tab: WindowTab, look: AgentAvatar.Look?, isSelected: Bool, width: Double, showsDivider: Bool,
              isAfterShown: Bool, isBeforeShown: Bool) {
        if view.width != width { view.width = width }
        if isSelected, !self.look.isDesign { showGround(width: width) }
        let state = State(tab: tab, look: look, isSelected: isSelected,
                          showsTitle: !tab.isPinned && (isSelected || width >= WindowTabWidths.titled),
                          showsDivider: showsDivider, isAfterShown: isAfterShown, isBeforeShown: isBeforeShown)
        guard state != drawn else { return }
        let before = drawn
        drawn = state
        if before?.tab.kind != tab.kind || before?.look != look { mark.child = Self.mark(tab.kind, look: look) }
        if before?.tab.title != tab.title {
            title.text = tab.title
            try? AutomationProperties.setName(close, L10n.format("Close tab %@", tab.title))
        }
        if before?.tab.status != tab.status { status.child = tab.status.map(SidebarStatusMark.view) }
        title.fontWeight = UWP.FontWeight(weight: isSelected ? 500 : tab.hasUnreadUpdate ? 600 : 400)
        title.foreground = (isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        let hasMenu = showMenu(state)
        title.visibility = state.showsTitle && !hasMenu ? .visible : .collapsed
        mark.horizontalAlignment = state.showsTitle ? .left : .center
        try? Grid.setColumnSpan(mark, state.showsTitle ? 1 : 3)
        content.columnSpacing = state.showsTitle ? Self.spacing : 0
        var lines = [tab.title]
        if case let .task(harness) = tab.kind { lines.append(harness.displayName) }
        if let status = tab.status { lines.append(status.accessibilityName) }
        try? ToolTipService.setToolTip(view, lines.joined(separator: "\n"))
        let name = [tab.title] + (tab.status.map { [$0.accessibilityName] } ?? [])
        try? AutomationProperties.setName(button, name.joined(separator: ", "))
        try? AutomationProperties.setItemStatus(button, isSelected ? L10n.string("Selected") : "")
        if before?.isSelected != isSelected { describeClose() }
        drawPlate()
    }

    func describeClose() {
        let title = L10n.string("Close tab")
        try? ToolTipService.setToolTip(close, drawn?.isSelected == true ? WindowsShortcut.closeTab.named(title) : title)
    }

    func show(height: Double) {
        view.height = height
        if ground != nil { showGround(width: view.width) }
        if look.isDesign { roundPlate() }
        drawPlate()
    }

    private func showGround(width: Double) {
        let shape = ground ?? WindowTabGround()
        if ground == nil {
            ground = shape
            view.children.insertAt(0, shape.view)
        }
        shape.show(width: width, height: view.height)
    }

    private func showMenu(_ state: State) -> Bool {
        guard state.isSelected, state.showsTitle, case .split = state.tab.kind else {
            menuTitle?.show(nil)
            return false
        }
        if menuTitle == nil, let menu = makeMenu() {
            let made = SplitTitle(menu: menu), scale = TextScale.shared.value
            made.view.margin = Thickness(left: Self.leading + scale.room(16, holding: 12) + Self.spacing - made.view.padding.left,
                                         top: 0, right: scale.room(18, holding: 9) + 6, bottom: 0)
            view.children.append(made.view)
            menuTitle = made
        }
        menuTitle?.show(state.tab.title)
        return menuTitle != nil
    }

    private func drawPlate() {
        guard let state = drawn else { return }
        let closeRoom = TextScale.shared.value.room(18, holding: 9) + 8
        let showsClose = look.showsClose(isPinned: state.tab.isPinned, showsTitle: state.showsTitle,
                                         isSelected: state.isSelected, isHovering: isHovering)
        close.visibility = showsClose ? .visible : .collapsed
        status.visibility = state.showsTitle && !showsClose && state.tab.status != nil ? .visible : .collapsed
        button.padding = state.showsTitle
            ? Thickness(left: Self.leading, top: 0, right: showsClose ? closeRoom : 7, bottom: 0)
            : Thickness(left: 0, top: 0, right: 0, bottom: 0)
        guard !look.isDesign else { return drawDesignPlate(state, showsClose: showsClose) }
        divider.visibility = state.showsDivider && !isHovering ? .visible : .collapsed
        ground?.view.visibility = state.isSelected ? .visible : .collapsed
        plate.background = isHovering && !state.isSelected ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
        line.visibility = state.isSelected ? .collapsed : .visible
        line.margin = Thickness(left: state.isAfterShown ? WindowTabShape.footRadius : 0, top: 0,
                                right: state.isBeforeShown ? WindowTabShape.footRadius : 0, bottom: 0)
    }

    private func drawDesignPlate(_ state: State, showsClose: Bool) {
        plate.background = state.isSelected ? DesignPartColors.lifted.brush
            : isHovering ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
        plate.borderBrush = state.isSelected ? DesignPartColors.plateLine.brush : SidebarStyle.clear
        let hint = showsClose || state.tab.isPinned ? "" : L10n.string("Open this tab's menu to close it")
        if hint != closeHint {
            closeHint = hint
            try? AutomationProperties.setHelpText(button, hint)
        }
    }

    private static let leading: Double = 9
    private static let spacing: Double = 7

    private static func mark(_ kind: WindowTab.Kind, look: AgentAvatar.Look?) -> UIElement? {
        if let look {
            let avatar = AgentAvatar(size: 16)
            avatar.show(look)
            return avatar.view
        }
        return switch kind {
        case .newTask: SidebarStyle.glyph("\u{E70F}", size: 12, color: WindowsTheme.secondaryText)
        case let .task(harness): HarnessIcon.element(for: harness, size: 14)
        case let .split(isVertical):
            SidebarStyle.glyph(SidebarStyle.splitGlyph(isVertical: isVertical), size: 12, color: WindowsTheme.secondaryText)
        case .personalAgent: SidebarStyle.glyph("\u{E99A}", size: 12, color: WindowsTheme.secondaryText)
        case .bot: SidebarStyle.glyph("\u{E8BD}", size: 12, color: WindowsTheme.secondaryText)
        case .mail: SidebarStyle.glyph("\u{E715}", size: 12, color: WindowsTheme.secondaryText)
        case .calendar: SidebarStyle.glyph("\u{E787}", size: 12, color: WindowsTheme.secondaryText)
        case .notes: SidebarStyle.glyph("\u{E8A5}", size: 12, color: WindowsTheme.secondaryText)
        }
    }
}
