import Foundation
import UWP
import WindowsFoundation
import WinUI

@MainActor
enum CalendarParts {
    enum Glyph {
        static let calendar = "\u{E787}"
        static let clock = ComposerParts.Glyph.clock
        static let recurring = "\u{E81C}"
        static let people = "\u{E716}"
        static let video = "\u{E714}"
        static let place = "\u{E707}"
        static let notes = "\u{E8E4}"
        static let previous = "\u{E76B}"
        static let next = "\u{E76C}"
        static let checked = "\u{E73D}"
        static let check = "\u{E73E}"
        static let unchecked = "\u{E739}"
        static let past = "\u{E73E}"
        static let outside = "\u{E8A7}"
    }

    static var sideWidth: Double { min(280 * TextScale.shared.value.ratio(13), 420).rounded() }
    static let quietCheck = ThemeColor(light: .gray(1), dark: .gray(1))
    static let nowLine = ThemeColor(light: .rgb(1.00, 0.23, 0.19), dark: .rgb(1.00, 0.27, 0.23))

    static func color(_ hex: String?) -> ThemeRGB {
        hex.flatMap { ThemeRGB("#" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) }
            ?? ThemeTone(WindowsTheme.accent.color).rgb
    }

    static func colors(of center: CalendarCenter) -> [CalendarKey: ThemeRGB] {
        var colors: [CalendarKey: ThemeRGB] = [:]
        for calendars in center.accountCalendars.values {
            for calendar in calendars { colors[calendar.id] = color(calendar.color) }
        }
        return colors
    }

    private struct Paint: Hashable {
        var color: ThemeRGB
        var alpha: Double
        var spacing: Double?
    }

    private static var solid: [Paint: SolidColorBrush] = [:]
    private static var striped: [Paint: LinearGradientBrush] = [:]

    static func brush(_ color: ThemeRGB, _ alpha: Double) -> SolidColorBrush {
        let paint = Paint(color: color, alpha: alpha)
        if let brush = solid[paint] { return brush }
        let brush = SolidColorBrush(tint(color, alpha))
        solid[paint] = brush
        return brush
    }

    static func stripes(_ color: ThemeRGB, _ alpha: Double, spacing: Double) -> LinearGradientBrush {
        let paint = Paint(color: color, alpha: alpha, spacing: spacing)
        if let brush = striped[paint] { return brush }
        let brush = LinearGradientBrush()
        brush.mappingMode = .absolute
        brush.spreadMethod = .repeat
        brush.startPoint = WindowsFoundation.Point(x: 0, y: 0)
        brush.endPoint = WindowsFoundation.Point(x: Float(spacing / 2), y: Float(spacing / 2))
        let bare = 1 - 2.0.squareRoot() / spacing
        for (offset, alpha) in [(0, 0), (bare, 0), (bare, alpha), (1, alpha)] {
            let stop = GradientStop()
            stop.color = tint(color, alpha)
            stop.offset = offset
            brush.gradientStops.append(stop)
        }
        striped[paint] = brush
        return brush
    }

    private static func tint(_ color: ThemeRGB, _ alpha: Double) -> UWP.Color {
        func part(_ shift: Int) -> Double { Double(color.value >> shift & 0xFF) / 255 }
        return .rgba(part(16), part(8), part(0), alpha)
    }

    static func rowButton(name: String, leading: Double = 0, isSelected: Bool = false, status: String? = nil,
                          action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button, isSelected: isSelected)
        button.minHeight = CalendarLook.current.listRow
        button.padding = Thickness(left: leading, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        try? AutomationProperties.setName(button, name)
        if let status { try? AutomationProperties.setItemStatus(button, status) }
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func toolButton(_ glyph: String, name: String, size: Double? = nil, isDesign: Bool,
                           action: @escaping @MainActor () -> Void) -> Button {
        guard isDesign else { return MailParts.iconButton(glyph, name: name, size: size ?? 13, action: action) }
        let side = Double(DesignIconButtonMetrics.size)
        let button = ComposerParts.iconButton(glyph, name: name, size: size ?? 12, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: side / 2, side: side)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func dress(_ button: Button, height: CGFloat, weight: UInt16 = 600) {
        let least = Double(height), isSmall = height < DesignMetrics.button
        let side = Double(isSmall ? DesignButtonMetrics.smallSide : DesignButtonMetrics.side)
        button.fontSize = Double(DesignTypeMetrics.control)
        button.fontWeight = UWP.FontWeight(weight: weight)
        button.minHeight = (least * TextScale.shared.value.ratio(button.fontSize)).rounded()
        button.cornerRadius = ConversationStyle.corners(button.minHeight / 2)
        button.padding = Thickness(left: side, top: 0, right: side, bottom: 0)
        button.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
    }

    static func card(_ content: FrameworkElement) -> Border {
        let card = Border(), padding = Double(DesignCalendarMetrics.detailPadding)
        card.background = WindowsTheme.userBubbleFill.brush
        card.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        card.padding = Thickness(left: padding, top: padding, right: padding, bottom: padding)
        card.child = content
        return card
    }

    static func line(_ glyph: String, _ words: String, limit: Int32 = 0, selectable: Bool = true,
                     isLink: Bool = false) -> Grid {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.sign(16, size: 12), SidebarStyle.star])
        let mark = ComposerParts.glyph(glyph, size: 12)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        row.children.append(mark)
        let text = ConversationStyle.prose(words, size: 13, selectable: selectable)
        text.maxLines = limit
        if limit > 0 { text.textTrimming = .characterEllipsis }
        if isLink {
            text.fontWeight = UWP.FontWeight(weight: 500)
            text.textDecorations = .underline
        }
        try? Grid.setColumn(text, 1)
        row.children.append(text)
        return row
    }

    static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }
}
