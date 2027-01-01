import Foundation
import UWP
import WinUI

@MainActor
final class SidePanelFrame {
    let view = Grid()
    var preferences: @MainActor () -> TaskWorkspacePreferences = { TaskWorkspacePreferences() }
    var keep: @MainActor (TaskWorkspacePreferences) -> Void = { _ in }
    var keepsRail: @MainActor () -> Bool = { false }
    var onClose: @MainActor () -> Void = {}
    var onCover: @MainActor (Double) -> Void = { _ in }
    var onEnter: @MainActor () -> Void = {}
    var onDragEnd: @MainActor () -> Void = {}
    var onPlace: @MainActor (SidePanelPlacement?) -> Void = { _ in }
    private(set) var hasKeyboard = false
    private var conversationHasKeyboard = false
    private let element: FrameworkElement
    private let grip: SidePanelGrip
    private let shade = Border()
    private let shadow = CardShadow(cornerRadius: WindowsTheme.panelCornerRadius, fill: WindowsTheme.canvasShade, look: .floating)
    private let slot = Border()
    private let main = ColumnDefinition()
    private var beforeDrag: TaskWorkspacePreferences?
    private var placement: SidePanelPlacement?
    private var coveredWidth: Double = 0
    private var conversationWidth: Double?
    private static let floatingLine = ThemeColor(light: .ink(0.095), dark: .paper(0.18), design: \.edge)
    private static let shadeFill = ThemeColor(light: .ink(0.12), dark: .ink(0.32))

    var isShown: Bool { slot.visibility == .visible }
    var isDragged: Bool { beforeDrag != nil }
    var isSearched: Bool { hasKeyboard || hidesConversation }
    var hidesConversation: Bool { placement?.hidesConversation == true && slot.child != nil }

    var wouldCoverTyping: Bool {
        !isShown && conversationHasKeyboard && view.actualWidth > 0
            && SidePanelPlacement(areaWidth: view.actualWidth, expanded: preferences().isExpanded).hidesConversation
    }

    init(beside element: FrameworkElement) {
        self.element = element
        grip = SidePanelGrip(in: view)
        main.width = SidebarStyle.star
        view.columnDefinitions.append(main)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(element)
        shade.background = Self.shadeFill.brush
        shade.visibility = .collapsed
        try? AutomationProperties.setAccessibilityView(shade, .raw)
        try? Grid.setColumnSpan(shade, 3)
        view.children.append(shade)
        for (column, part) in [(1, grip.view), (2, shadow.view), (2, slot)] as [(Int32, FrameworkElement)] {
            try? Grid.setColumn(part, column)
            view.children.append(part)
            part.visibility = .collapsed
        }
        shade.tapped.addHandler { [weak self] _, args in
            args?.handled = true
            self?.onClose()
        }
        slot.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled, args.key == .escape, self.placement == .sheet else { return }
            args.handled = true
            self.onClose()
        }
        slot.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        slot.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        element.gotFocus.addHandler { [weak self] _, _ in self?.conversationHasKeyboard = true }
        element.lostFocus.addHandler { [weak self] _, _ in self?.conversationHasKeyboard = false }
        element.gettingFocus.addHandler { [weak self] _, args in self?.keepOut(args) }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        grip.width = { [weak self] in self?.slot.width ?? 0 }
        grip.onDrag = { [weak self] in self?.dragged(to: $0) }
        grip.onEnd = { [weak self] in
            self?.beforeDrag = nil
            self?.onDragEnd()
        }
        grip.onStep = { [weak self] in self?.resize(to: $0) }
        grip.onReset = { [weak self] in
            guard let self else { return }
            var standard = self.preferences()
            standard.panelWidthRatio = nil
            standard.panelWidth = TaskWorkspaceSizes.defaultPanelWidth
            self.keep(standard)
            self.fit()
        }
    }

    func clear() {
        slot.child = nil
    }

    func show(_ element: UIElement?) {
        slot.child = element
        slot.visibility = element == nil ? .collapsed : .visible
        fit()
    }

    private func keepOut(_ args: GettingFocusEventArgs?) {
        guard hidesConversation, let args, (try? args.tryCancel()) == true, args.direction != .previous else { return }
        enter()
    }

    private func enter() {
        Task { @MainActor [weak self] in
            guard let self, self.hidesConversation, !self.hasKeyboard else { return }
            self.onEnter()
        }
    }

    private func dragged(to width: Double) {
        let before = beforeDrag ?? preferences()
        guard width >= SidePanelWidth.closingWidth else {
            keep(before)
            grip.cancel()
            return onClose()
        }
        beforeDrag = before
        resize(to: width)
    }

    private func resize(to width: Double) {
        let area = view.actualWidth
        let fitting = SidePanelWidth.clamped(width, areaWidth: area)
        var next = preferences()
        next.panelWidthRatio = SidePanelWidth.ratio(width: fitting, areaWidth: area)
        next.panelWidth = Double(fitting)
        keep(next)
        fit()
    }

    func fit() {
        guard isShown else {
            place(nil)
            element.width = .nan
            if view.actualWidth > 0 { conversationWidth = view.actualWidth }
            return tellCover(0)
        }
        let width = view.actualWidth
        guard width > 0 else { return }
        let room = SidePanelRoom(areaWidth: width, windowHeight: view.actualHeight, preferences: preferences(),
                                 keepsRail: keepsRail())
        slot.width = Double(room.panelWidth)
        shadow.view.width = slot.width
        place(room.placement)
        switch room.placement {
        case .beside, .inPlace:
            element.width = .nan
        case .over:
            element.width = Double(room.conversationWidth)
        case .sheet:
            element.width = min(conversationWidth ?? width, width)
        }
        if room.placement == .beside {
            grip.follow(slot.width, in: Double(SidePanelWidth.minimum)...Double(SidePanelWidth.maximum(areaWidth: width)))
        }
        if room.placement == .beside || room.placement == .over { conversationWidth = Double(room.conversationWidth) }
        tellCover(Double(room.conversationCover))
    }

    private func place(_ next: SidePanelPlacement?) {
        guard next != placement else { return }
        placement = next
        onPlace(next)
        let floats = next?.floats == true
        main.width = next == .inPlace ? SidebarStyle.pixels(0) : SidebarStyle.star
        grip.isEnabled = next == .beside
        grip.view.visibility = next == .beside ? .visible : .collapsed
        shade.visibility = next == .sheet ? .visible : .collapsed
        shadow.view.visibility = floats ? .visible : .collapsed
        element.isHitTestVisible = next != .sheet
        element.horizontalAlignment = floats ? .left : .stretch
        try? Grid.setColumnSpan(element, floats ? 3 : 1)
        let inset = floats ? Double(SidePanelWidth.floatingInset) : 0
        for part in [shadow.view, slot] as [FrameworkElement] {
            part.margin = Thickness(left: 0, top: inset, right: inset, bottom: inset)
        }
        let line: Double = floats ? 1 : 0
        slot.background = floats ? WindowsTheme.canvasShade.brush : nil
        slot.borderBrush = Self.floatingLine.brush
        slot.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        slot.cornerRadius = ConversationStyle.corners(floats ? WindowsTheme.panelCornerRadius : 0)
        if conversationHasKeyboard, hidesConversation { enter() }
    }

    private func tellCover(_ width: Double) {
        guard width != coveredWidth else { return }
        coveredWidth = width
        onCover(width)
    }
}

@MainActor
final class CoveredColumn {
    var width: Double = 0 {
        didSet { if width != oldValue { column.width = SidebarStyle.pixels(width) } }
    }
    private let column = ColumnDefinition()

    init(in grid: Grid, under parts: [FrameworkElement]) {
        SidebarStyle.columns(grid, [SidebarStyle.star])
        column.width = SidebarStyle.pixels(0)
        grid.columnDefinitions.append(column)
        for part in parts { try? Grid.setColumnSpan(part, 2) }
    }
}
