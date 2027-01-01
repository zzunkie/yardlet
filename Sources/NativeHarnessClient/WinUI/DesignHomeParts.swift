import Foundation
import UWP
import WinUI

@MainActor
enum DesignHomeParts {
    static let rowInset = 12.0
    static let iconSize = 14.0
    private static let titleSize = Double(DesignTypeMetrics.control)
    private static let smallSize = Double(DesignTypeMetrics.caption)

    static func sides(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> Thickness {
        Thickness(left: left, top: top, right: right, bottom: bottom)
    }

    static func flat(height: Double, leading: Double = rowInset, trailing: Double = rowInset, radius: Double,
                     isFilled: Bool = false) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: isFilled ? WindowsTheme.hoverFill.brush : nil, radius: radius)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = sides(leading, 0, trailing, 0)
        button.minHeight = height
        return button
    }

    static func icon(_ harness: HarnessKind) -> [FrameworkElement] {
        guard let icon = HarnessIcon.element(for: harness, size: iconSize) else { return [] }
        icon.verticalAlignment = .center
        return [icon]
    }

    static func chevron(isOpen: Bool) -> FontIcon {
        ComposerParts.glyph(isOpen ? ComposerParts.Glyph.chevronDown : HomeRows.Glyph.chevron, size: 9)
    }

    static func small(_ words: String) -> TextBlock { ComposerParts.label(words, size: smallSize, weight: 400) }

    static func title(_ words: String, weight: UInt16 = 600) -> TextBlock {
        ComposerParts.label(words, size: titleSize, color: WindowsTheme.text, weight: weight)
    }

    static func line(_ leading: [FrameworkElement], title: TextBlock, detail: TextBlock? = nil, after: FrameworkElement? = nil,
                     trailing: FrameworkElement? = nil, spacing: Double = 9) -> Grid {
        let line = Grid()
        line.columnSpacing = spacing
        var column = 0
        func add(_ part: FrameworkElement?, _ width: GridLength, atMost widest: Double? = nil) {
            let definition = ColumnDefinition()
            definition.width = width
            if let widest { definition.maxWidth = widest }
            line.columnDefinitions.append(definition)
            if let part {
                try? Grid.setColumn(part, Int32(column))
                line.children.append(part)
            }
            column += 1
        }
        for part in leading { add(part, SidebarStyle.auto) }
        add(title, GridLength(value: 1_000_000, gridUnitType: .star), atMost: HomeRows.width(title) + 1)
        if let detail { add(detail, GridLength(value: 1_000, gridUnitType: .star), atMost: HomeRows.width(detail) + 1) }
        if let after { add(after, SidebarStyle.auto) }
        add(nil, SidebarStyle.star)
        if let trailing { add(trailing, SidebarStyle.auto) }
        return line
    }

    static func menu(open: @escaping @MainActor () -> Void, markRead: (@MainActor () -> Void)?) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .home)
        menu.items.append(ComposerParts.menuItem(L10n.string("Open task"), action: open))
        if let markRead { menu.items.append(ComposerParts.menuItem(L10n.string("Mark as read"), action: markRead)) }
        return menu
    }

    static func action(_ title: String, of task: String, isPrimary: Bool = false,
                       action: @escaping @MainActor () -> Void) -> Button {
        let button = DesignParts.button(title, as: isPrimary ? .primary : .plain) { PressOnce.act(action) }
        try? AutomationProperties.setName(button, "\(title), \(task)")
        return button
    }

    static func quiet(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = DesignParts.button(title, as: .quiet, size: .mini, action: action)
        button.minHeight = 26
        button.padding = DesignParts.sides(8, 1)
        return button
    }
}

@MainActor
final class DesignHomeCardFrame {
    let view = Grid()
    private let words: FrameworkElement
    private let actions: StackPanel
    private var width = 0.0
    private var place: DesignHomeCardPlace?
    private var room = (width: 0.0, height: 0.0)

    init(_ button: Button, words: FrameworkElement, actions: [Button]) {
        self.words = words
        self.actions = ConversationStyle.row(actions, spacing: Double(DesignSpaceMetrics.s8))
        button.content = words
        button.padding = DesignHomeParts.sides(Double(DesignHomeMetrics.cardLeading), Double(DesignHomeMetrics.cardPaddingY),
                                               Double(DesignHomeMetrics.cardTrailing), Double(DesignHomeMetrics.cardPaddingY))
        self.actions.horizontalAlignment = .right
        view.children.append(button)
        view.children.append(self.actions)
        room.width = HomeRows.width(self.actions)
        room.height = Double(self.actions.desiredSize.height)
        view.sizeChanged.addHandler { [weak self] _, args in
            guard let self, let size = args?.newSize else { return }
            self.width = Double(size.width)
            self.fit()
        }
        self.actions.sizeChanged.addHandler { [weak self] _, args in
            guard let self, let size = args?.newSize else { return }
            self.room = (Double(size.width), Double(size.height))
            self.fit()
        }
        set(.beside)
    }

    private func fit() {
        guard width > 0 else { return }
        let inner = width - Double(DesignHomeMetrics.cardLeading) - Double(DesignHomeMetrics.cardTrailing)
        set(.fitting(width: inner, actions: room.width,
                     scale: TextScale.shared.value.ratio(Double(DesignTypeMetrics.body))))
    }

    private func set(_ next: DesignHomeCardPlace) {
        let isBeside = next == .beside
        let margin = DesignHomeParts.sides(0, 0, isBeside ? room.width + DesignHomeCardPlace.spacing : 0,
                                           isBeside ? 0 : room.height + DesignHomeCardPlace.rowSpacing)
        if words.margin.right != margin.right || words.margin.bottom != margin.bottom { words.margin = margin }
        guard next != place else { return }
        place = next
        actions.verticalAlignment = isBeside ? .center : .bottom
        actions.margin = DesignHomeParts.sides(0, isBeside ? Double(DesignHomeMetrics.cardPaddingY) : 0,
                                               Double(DesignHomeMetrics.cardTrailing), Double(DesignHomeMetrics.cardPaddingY))
    }
}

@MainActor
final class DesignHomeRowList<Row: Equatable> {
    struct Drawn {
        var row: Row
        var view: FrameworkElement
        var lines: [[HomeRowFocus.Row]]
        var frame: DesignHomeCardFrame?
    }

    let view = StackPanel()
    private var order: [String] = []
    private var drawn: [String: Drawn] = [:]
    private var isForgotten = false

    init(spacing: Double) { view.spacing = spacing }

    var lines: [[HomeRowFocus.Row]] { order.flatMap { drawn[$0]?.lines ?? [] } }

    func forget() { isForgotten = true }

    func show(_ rows: [Row], key: (Row) -> String, make: (Row) -> Drawn) {
        let before = order.compactMap { drawn[$0]?.view }
        var kept: [String: Drawn] = [:]
        var next: [String] = []
        for row in rows {
            let key = key(row)
            guard kept[key] == nil else { continue }
            if !isForgotten, let old = drawn[key], old.row == row { kept[key] = old } else { kept[key] = make(row) }
            next.append(key)
        }
        isForgotten = false
        order = next
        drawn = kept
        view.keepChildren(next.compactMap { kept[$0]?.view }, shown: before)
        view.visibility = next.isEmpty ? .collapsed : .visible
    }
}

@MainActor
final class DesignHomeDateLine {
    let view = TextBlock()
    private var words = 0.0
    private var room = 0.0

    init() {
        view.textWrapping = .noWrap
        view.textTrimming = .characterEllipsis
        view.fontWeight = UWP.FontWeight(weight: 700)
        try? AutomationProperties.setHeadingLevel(view, .level1)
    }

    func show(_ parts: [HomeDay.Part], spoken: String) {
        view.inlines.clear()
        for part in parts {
            let run = Run()
            run.text = part.text
            run.foreground = (part.isWeekday ? WindowsTheme.secondaryText : WindowsTheme.text).brush
            view.inlines.append(run)
        }
        try? AutomationProperties.setName(view, spoken)
        measure()
    }

    func measure() {
        view.fontSize = Double(DesignHomeMetrics.date)
        words = HomeRows.width(view)
        try? view.invalidateMeasure()
        fit(room)
    }

    func fit(_ room: Double) {
        self.room = room
        let size = DesignHomeDateSize.fitting(words: words, in: room)
        if view.fontSize != size { view.fontSize = size }
    }
}
