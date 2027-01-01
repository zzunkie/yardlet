import Foundation
import UWP
import WinUI

@MainActor
final class RailCard {
    struct Heading: Equatable {
        var rollup: String?
        var meter: Double?
        var isFolded: Bool
    }

    let kind: SessionRailCardKind
    let view = Border()
    let ticks = RailTicks()
    var onToggle: (_ all: Bool) -> Void = { _ in }
    var fillMenu: (MenuFlyout) -> Void = { _ in }
    var isRaised = false {
        didSet { view.background = isRaised ? WindowsTheme.raisedCardFill.brush : SidebarStyle.clear }
    }

    private let stack = StackPanel()
    private let header = Button()
    private let rollup = ComposerParts.label("", size: 12, weight: 400)
    private let meter = Border()
    private let grip = ComposerParts.glyph("\u{E700}", size: 9, color: WindowsTheme.tertiaryText)
    private let caret = ConversationStyle.caret(isOpen: true)
    private let body = Border()
    private var shown: Heading?
    private(set) var drawn: RailFeed.Reading?

    init(_ kind: SessionRailCardKind) {
        self.kind = kind
        view.background = SidebarStyle.clear
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(8)
        stack.margin = Thickness(left: -1, top: -1, right: -1, bottom: -1)
        view.child = stack
        try? AutomationProperties.setName(view, kind.title)

        let line = Grid()
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto,
                                    SidebarStyle.auto])
        line.children.append(ComposerParts.label(kind.title, size: 12, color: WindowsTheme.text, weight: 600))
        rollup.horizontalAlignment = .right
        meter.width = 28
        meter.verticalAlignment = .center
        grip.visibility = .collapsed
        for (index, element) in ([rollup, meter, grip, caret] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(element, Int32(index + 1))
            line.children.append(element)
        }
        SidebarStyle.gap(8, before: [rollup, meter, grip, caret])
        header.content = line
        ComposerParts.styleFlat(header, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear, radius: 8)
        SidebarStyle.least(34, of: header)
        header.padding = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        header.horizontalAlignment = .stretch
        header.horizontalContentAlignment = .stretch
        try? AutomationProperties.setName(header, kind.title)
        try? AutomationProperties.setHelpText(header, L10n.string("Alt+click folds or opens every card"))
        header.click.addHandler { [weak self] _, _ in self?.onToggle(ComposerKeys.isAltDown) }
        let menu = MenuFlyout()
        menu.opening.addHandler { [weak self] sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            self?.fillMenu(menu)
            DesignMenus.dress(menu, of: .rail)
        }
        header.contextFlyout = menu
        stack.children.append(header)
        body.padding = Thickness(left: 12, top: 0, right: 12, bottom: 12)
        stack.children.append(body)
    }

    func offer(_ drag: TaskDrag, start: @escaping @MainActor () -> TaskDrag.Start?) {
        try? ToolTipService.setToolTip(grip, L10n.format("Reorder %@", kind.title))
        header.pointerEntered.addHandler { [weak self] _, _ in self?.grip.visibility = .visible }
        header.pointerExited.addHandler { [weak self] _, _ in self?.grip.visibility = .collapsed }
        drag.offer(on: view, handle: .init(button: header) { [weak self] in self?.view }, start: start)
    }

    func show(_ heading: Heading) {
        guard heading != shown else { return }
        shown = heading
        caret.glyph = heading.isFolded ? ConversationStyle.Glyph.chevronRight : ConversationStyle.Glyph.chevronDown
        rollup.text = heading.isFolded ? heading.rollup ?? "" : ""
        meter.child = heading.isFolded ? heading.meter.map { RailMeter.element($0) } : nil
        meter.visibility = meter.child == nil ? .collapsed : .visible
        body.visibility = heading.isFolded ? .collapsed : .visible
        let state = heading.isFolded ? [L10n.string("Collapsed"), heading.rollup].compactMap { $0 }.joined(separator: ", ")
            : L10n.string("Expanded")
        try? AutomationProperties.setItemStatus(header, state)
        if heading.isFolded { put(nil, drawing: nil) }
    }

    func put(_ element: UIElement?, drawing reading: RailFeed.Reading?) {
        body.child = element
        drawn = reading
        if element == nil { ticks.clear() }
    }

    func forget() { drawn = nil }

    func heldKeyboard() -> KeptKeyboard? { KeptKeyboard(in: body) }

    func restore(_ held: KeptKeyboard?) { held?.restore(in: body, or: header) }
}

@MainActor
final class RailTicks {
    private(set) var everySecond: [() -> Void] = []
    private(set) var everyHalfMinute: [() -> Void] = []

    func clear() {
        everySecond = []
        everyHalfMinute = []
    }

    func add(eachSecond: Bool, _ update: @escaping () -> Void) {
        if eachSecond { everySecond.append(update) } else { everyHalfMinute.append(update) }
    }
}

@MainActor
enum RailMeter {
    static func element(_ fraction: Double, tint: ThemeColor = WindowsTheme.secondaryText, height: Double = 4,
                        least: Double = 2) -> UIElement {
        let filled = min(max(fraction, 0), 1)
        let track = Border()
        track.height = height
        track.cornerRadius = ConversationStyle.corners(height / 2)
        track.background = WindowsTheme.selectedFill.brush
        let line = Grid()
        SidebarStyle.columns(line, [GridLength(value: filled, gridUnitType: .star),
                                    GridLength(value: 1 - filled, gridUnitType: .star)])
        let bar = Border()
        bar.minWidth = least
        bar.cornerRadius = ConversationStyle.corners(height / 2)
        bar.background = tint.brush
        line.children.append(bar)
        track.child = line
        return track
    }
}
