import Foundation
import UWP
import WinUI

@MainActor
final class CalendarBlock {
    enum Kind: Equatable {
        case event
        case allDay
        case run
        case recurring
    }

    enum Ink: Equatable {
        case quiet
        case plain
        case failed
    }

    struct State: Equatable {
        var kind: Kind
        var title: String
        var time: String?
        var name: String
        var hint: String?
        var tip: String?
        var color: ThemeRGB
        var isSelected = false
        var awaitsAnswer = false
        var isLow = false
        var isPast = false
        var ink = Ink.quiet
        var lines: Int32?
        var isDark: Bool
    }

    let view = Button()
    var onChoose: @MainActor () -> Void = {}
    let kind: Kind
    private let plate = WinUI.Rectangle()
    private let stripes = WinUI.Rectangle()
    private let bar = WinUI.Rectangle()
    private let words: WinUI.Panel
    private let mark: FontIcon
    private let title: TextBlock
    private let time: TextBlock
    private let isDesign: Bool
    private let look: CalendarBlockLook
    private var drawn: State?

    init(kind: Kind, scale: Double = 1, isDesign: Bool = false) {
        self.kind = kind
        self.isDesign = isDesign
        let look = CalendarBlockLook(kind, isDesign: isDesign)
        self.look = look
        let isRun = kind == .run || kind == .recurring
        words = isRun ? Grid() : StackPanel()
        mark = ComposerParts.glyph(kind == .run ? CalendarParts.Glyph.clock : CalendarParts.Glyph.recurring,
                                   size: look.markSize)
        title = ComposerParts.label("", size: look.titleSize, color: isRun ? WindowsTheme.secondaryText : WindowsTheme.text,
                                    weight: look.titleWeight)
        time = ComposerParts.label("", size: look.timeSize, weight: 400)
        if isDesign { ConversationStyle.steadyDigits(time) }
        ComposerParts.styleFlat(view, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear, radius: look.radius)
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.verticalContentAlignment = .stretch
        if kind == .allDay || kind == .recurring { view.height = CalendarDaysGrid.lineHeight * scale }
        layOut(isRun: isRun)
        view.click.addHandler { [weak self] _, _ in self?.onChoose() }
    }

    private func layOut(isRun: Bool) {
        let layers = Grid()
        for shape in [plate, stripes] {
            shape.radiusX = look.radius
            shape.radiusY = look.radius
            shape.isHitTestVisible = false
            layers.children.append(shape)
        }
        bar.width = 3
        if isDesign {
            bar.radiusX = 1.5
            bar.radiusY = 1.5
        }
        bar.horizontalAlignment = .left
        bar.isHitTestVisible = false
        bar.visibility = isRun ? .collapsed : .visible
        layers.children.append(bar)
        stripes.visibility = isRun && !(isDesign && kind == .run) ? .visible : .collapsed
        if let row = words as? Grid {
            row.columnSpacing = look.markGap
            SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
            row.children.append(mark)
            try? Grid.setColumn(title, 1)
        }
        words.children.append(title)
        if kind == .event {
            if !isDesign { title.textWrapping = .wrap }
            words.children.append(time)
        }
        words.verticalAlignment = kind == .allDay || kind == .recurring ? .center : .top
        layers.children.append(words)
        let clip = Border()
        clip.cornerRadius = ConversationStyle.corners(look.radius)
        clip.child = layers
        view.content = clip
    }

    var isInUse: Bool { view.focusState != .unfocused || view.isPressed }

    func forget() {
        onChoose = {}
        drawn = nil
        try? ToolTipService.setToolTip(view, nil)
        view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        view.tabIndex = Int32.max
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        drawn = state
        WholeWords.show(state.title, in: title)
        title.maxLines = state.lines ?? (state.time == nil ? 1 : 2)
        view.opacity = state.isPast ? 0.62 : 1
        time.text = state.time ?? ""
        time.visibility = state.time == nil ? .collapsed : .visible
        words.margin = Thickness(left: look.leading, top: CalendarBlockLook.top(of: state, isDesign: isDesign),
                                 right: look.trailing, bottom: 0)
        if isDesign, kind != .recurring { paintDesign(state) } else { paint(state) }
        try? AutomationProperties.setName(view, state.name)
        try? AutomationProperties.setHelpText(view, state.hint ?? "")
        try? ToolTipService.setToolTip(view, state.tip ?? state.hint)
        let status = [state.awaitsAnswer ? L10n.string("Not replied") : nil, state.isSelected ? L10n.string("Selected") : nil]
        try? AutomationProperties.setItemStatus(view, status.compactMap { $0 }.joined(separator: ", "))
    }

    private func paint(_ state: State) {
        let color = state.color, isDark = state.isDark
        func share(_ light: Double, _ dark: Double) -> SolidColorBrush { CalendarParts.brush(color, isDark ? dark : light) }
        bar.fill = CalendarParts.brush(color, state.isPast ? 0.5 : 1)
        var dashes: [Double] = []
        switch kind {
        case .run, .recurring:
            let words = state.ink == .failed ? SidebarStyle.red
                : state.ink == .plain ? WindowsTheme.text : WindowsTheme.secondaryText
            mark.foreground = words.brush
            title.foreground = words.brush
            let ink = ThemeRGB(red: isDark ? 255 : 0, green: isDark ? 255 : 0, blue: isDark ? 255 : 0)
            plate.fill = WindowsTheme.subtleFill.brush
            plate.stroke = WindowsTheme.separator.brush
            plate.strokeThickness = 1
            stripes.fill = CalendarParts.stripes(ink, kind == .run ? 0.055 : 0.05, spacing: 7)
        case .event where state.awaitsAnswer:
            plate.fill = state.isSelected ? share(0.22, 0.30) : share(0.08, 0.14)
            plate.stroke = CalendarParts.brush(color, 1)
            plate.strokeThickness = state.isSelected ? 2 : 1.25
            if !state.isSelected { dashes = [3.2, 1.6] }
            stripes.fill = CalendarParts.stripes(color, isDark ? 0.24 : 0.16, spacing: 8)
        case .event:
            plate.fill = state.isSelected ? share(0.32, 0.40) : state.isPast ? share(0.10, 0.14) : share(0.17, 0.26)
            plate.stroke = CalendarParts.brush(color, state.isSelected ? 0.65 : state.isPast ? 0.18 : 0.30)
            plate.strokeThickness = 0.5
        case .allDay:
            plate.fill = state.isSelected ? share(0.32, 0.40) : share(0.18, 0.26)
            plate.stroke = state.awaitsAnswer ? CalendarParts.brush(color, 1) : ComposerParts.clear
            plate.strokeThickness = state.awaitsAnswer ? 1 : 0
            if state.awaitsAnswer { dashes = [4, 2] }
        }
        let dash = DoubleCollection()
        for length in dashes { dash.append(length) }
        plate.strokeDashArray = dash
        if kind == .event {
            stripes.visibility = state.awaitsAnswer ? .visible : .collapsed
            bar.visibility = state.awaitsAnswer ? .collapsed : .visible
        }
    }

    private func paintDesign(_ state: State) {
        guard kind != .run else {
            plate.fill = WindowsTheme.well.brush
            plate.stroke = WindowsTheme.separator.brush
            plate.strokeThickness = 1
            return
        }
        let inset: Double = kind == .allDay ? 4 : state.time == nil ? 3 : 6
        bar.margin = Thickness(left: 4, top: inset, right: 0, bottom: inset)
        bar.fill = CalendarParts.brush(state.color, 1)
        plate.fill = (state.isSelected ? WindowsTheme.raised : WindowsTheme.userBubbleFill).brush
        let line: Double = state.isSelected && state.awaitsAnswer ? 2 : state.isSelected || state.awaitsAnswer ? 1 : 0
        plate.stroke = state.awaitsAnswer ? WindowsTheme.secondaryText.brush
            : state.isSelected ? WindowsTheme.edge.brush : ComposerParts.clear
        plate.strokeThickness = line
        let dash = DoubleCollection()
        if state.awaitsAnswer { for length in [4, 2] { dash.append(Double(length) / line) } }
        plate.strokeDashArray = dash
    }
}
