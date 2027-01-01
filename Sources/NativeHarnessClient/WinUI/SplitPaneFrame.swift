import Foundation
import UWP
import WinUI

@MainActor
final class SplitPaneFrame {
    enum Content { case task, guest, empty }

    struct Drawing: Equatable {
        var isFocused = false
        var isMaximized = false
        var content = Content.empty
    }

    let id: UUID
    let view = Grid()
    let header: TaskHeader
    var onFocus: @MainActor (_ givesKeyboard: Bool) -> Void = { _ in }
    var onClose: @MainActor () -> Void = {}
    var onToggleMaximized: @MainActor () -> Void = {}
    weak var surface: TaskSurfacePane?
    weak var guest: PaneGuest?
    private let bar = Grid()
    private let empty = StackPanel()
    private let heading = Border()
    private let slot = Border()
    private let wash = Border()
    private let maximizeTool: DesignTool?
    private let maximize: Button
    private let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close pane"), size: 9,
                                                 foreground: WindowsTheme.secondaryText, fill: nil,
                                                 radius: SplitPaneFrame.closeSize / 2, side: SplitPaneFrame.closeSize)
    private let barRow = RowDefinition()
    private var drawing: Drawing?
    private var placed: UIElement?
    private var shownHeading: FrameworkElement?
    private var headingButtons: @MainActor () -> [FrameworkElement] = { [] }
    private static let washFill = ThemeColor(light: .ink(0.018), dark: .paper(0.015))
    private static let closeSize: Double = 18
    private static let inset: Double = 8

    var titleEdge: SplitTitleRow.Edge? {
        didSet {
            guard titleEdge != oldValue else { return }
            fitBar()
            header.isBelowTabs = titleEdge == nil
            header.isCompact = titleEdge == nil
            bar.margin = Thickness(left: titleEdge?.leading ?? 0, top: 0, right: titleEdge?.trailing ?? 0, bottom: 0)
        }
    }

    init(id: UUID, header: TaskHeader) {
        self.id = id
        self.header = header
        let title = Self.maximizeTitle(false)
        maximizeTool = NewDesign.shows(.titleBar) ? DesignTool(.round, "\u{E740}", name: title, action: {}) : nil
        maximize = maximizeTool?.button ?? ComposerParts.iconButton(
            "\u{E740}", name: title, size: 12, foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
        header.isBelowTabs = true
        header.isCompact = true
        header.view.padding = Thickness(left: 0, top: 0, right: Self.inset, bottom: 0)
        fitBar()
        TextScale.shared.follow(self) { [weak self] in self?.fitBar() }
        view.rowDefinitions.append(barRow)
        view.rowDefinitions.append(RowDefinition())
        slot.background = SidebarStyle.clear
        makeBar()
        try? Grid.setRow(slot, 1)
        view.children.append(slot)
        wash.background = Self.washFill.brush
        wash.isHitTestVisible = false
        try? Grid.setRowSpan(wash, 2)
        view.children.append(wash)
        try? AutomationProperties.setName(view, L10n.string("Pane"))
        view.pointerPressed.addHandler { [weak self] _, _ in self?.focusIfNeeded(givesKeyboard: true) }
        view.gettingFocus.addHandler { [weak self] _, args in
            guard let args, args.focusState == .pointer || (args.focusState == .keyboard && args.direction != .none) else { return }
            self?.focusIfNeeded(givesKeyboard: false)
        }
    }

    private func fitBar() {
        barRow.height = SidebarStyle.pixels(titleEdge == nil ? TaskHeader.heightBelowTabs : WindowChrome.titleBarHeight)
    }

    static func maximizeTitle(_ isMaximized: Bool) -> String {
        L10n.string(isMaximized ? "Restore split view" : "Maximize pane")
    }

    private func describeKeys() {
        let title = Self.maximizeTitle(drawing?.isMaximized == true)
        try? ToolTipService.setToolTip(maximize, WindowsShortcut.maximizePane.named(title))
        try? ToolTipService.setToolTip(close, WindowsShortcut.closePane.named(L10n.string("Close pane")))
    }

    func offer(_ drag: TaskDrag, start: @escaping @MainActor () -> TaskDrag.Start?) {
        drag.offer(on: bar, handle: .init(button: header.dragHandle) { [weak self] in self?.bar }, start: start)
    }

    func show(_ next: Drawing) {
        guard next != drawing else { return }
        let before = drawing
        drawing = next
        wash.visibility = next.isFocused ? .collapsed : .visible
        header.isFaded = !next.isFocused
        for part in [empty, heading] as [FrameworkElement] { part.opacity = next.isFocused ? 1 : TaskHeader.fadedOpacity }
        empty.visibility = next.content == .empty ? .visible : .collapsed
        if before?.isMaximized != next.isMaximized {
            let title = Self.maximizeTitle(next.isMaximized)
            let glyph = next.isMaximized ? "\u{E73F}" : "\u{E740}"
            if let maximizeTool {
                (maximize.content as? FontIcon)?.glyph = glyph
                maximizeTool.isOn = next.isMaximized
            } else {
                maximize.content = ComposerParts.glyph(glyph, size: 12)
            }
            try? AutomationProperties.setName(maximize, title)
            describeKeys()
        }
        try? AutomationProperties.setItemStatus(view, next.isFocused ? L10n.string("Selected") : "")
    }

    var titleInteractive: [FrameworkElement] {
        guard titleEdge != nil else { return [] }
        return (shownHeading == nil ? header.interactive : headingButtons()) + [maximize, close]
    }

    func holds(_ element: UIElement?) -> Bool { placed === element }

    func place(_ element: UIElement?) {
        guard !holds(element) else { return }
        placed = element
        slot.child = element
    }

    func showHeading(_ element: FrameworkElement?, buttons: @escaping @MainActor () -> [FrameworkElement] = { [] }) {
        headingButtons = buttons
        guard shownHeading !== element else { return }
        shownHeading = element
        heading.child = element
    }

    func release() {
        guest?.leave()
        placed = nil
        slot.child = nil
        surface = nil
        header.show(nil)
    }

    private func focusIfNeeded(givesKeyboard: Bool) {
        guard drawing?.isFocused == false else { return }
        onFocus(givesKeyboard)
    }

    private func makeBar() {
        SidebarStyle.columns(bar, [SidebarStyle.star, SidebarStyle.auto])
        bar.background = SidebarStyle.clear
        empty.orientation = .horizontal
        empty.spacing = 6
        empty.margin = Thickness(left: Self.inset, top: 0, right: 0, bottom: 0)
        empty.children.append(ComposerParts.label(L10n.string("New task"), size: 12, color: WindowsTheme.text, weight: 500))
        empty.children.append(ComposerParts.label(L10n.string("Or choose a task in the sidebar"), size: 12))
        bar.children.append(empty)
        bar.children.append(header.view)
        bar.children.append(heading)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 4
        buttons.verticalAlignment = .center
        buttons.margin = Thickness(left: 0, top: 0, right: Self.inset, bottom: 0)
        WindowsShortcutPreferences.follow { [weak self] in
            self?.describeKeys()
            return self != nil
        }
        maximize.click.addHandler { [weak self] _, _ in self?.onToggleMaximized() }
        close.click.addHandler { [weak self] _, _ in self?.onClose() }
        buttons.children.append(maximizeTool?.view ?? maximize)
        buttons.children.append(close)
        try? Grid.setColumn(buttons, 1)
        bar.children.append(buttons)
        view.children.append(bar)
    }
}
