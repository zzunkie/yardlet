import Foundation
import UWP
import WinUI

@MainActor
enum RailInfoFace {
    static let size = Double(DesignTypeMetrics.body)
    static let valueSize = Double(DesignTypeMetrics.caption)
    static let inset = Double(DesignMetrics.infoInset)
    static let gap = Double(DesignRailInfoMetrics.iconGap)
    static let least = Double(DesignMetrics.infoLine)
    private static let outside = Double(DesignSpaceMetrics.s4)

    static var iconRoom: Double { TextScale.shared.value.room(Double(DesignRailInfoMetrics.icon), holding: size) }
    static var leading: Double { inset + iconRoom + gap }
    static var wordsRoom: Double {
        Double(SessionRailPlacement.width) - RailInfoCard.around.left - RailInfoCard.around.right - 2
            - 2 * Double(DesignFloatingCardMetrics.paddingX) - leading - inset
    }

    static func line(_ mark: FrameworkElement?, _ title: FrameworkElement, _ trailing: [FrameworkElement] = []) -> Grid {
        let line = Grid()
        line.minHeight = least
        line.columnSpacing = gap
        SidebarStyle.columns(line, [SidebarStyle.pixels(iconRoom), SidebarStyle.star] + trailing.map { _ in SidebarStyle.auto })
        if let mark {
            mark.horizontalAlignment = .center
            line.children.append(mark)
        }
        for (index, part) in ([title] + trailing).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(index + 1))
            line.children.append(part)
        }
        return line
    }

    static func still(_ line: FrameworkElement) -> FrameworkElement {
        line.margin = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        return line
    }

    static func button(_ line: UIElement, name: String, help: String? = nil,
                       action: (@MainActor () -> Void)? = nil) -> Button {
        let button = Button()
        button.content = line
        ComposerParts.styleFlat(button, radius: Double(DesignRadiusMetrics.row))
        SidebarStyle.least(least, of: button)
        button.minWidth = 0
        button.margin = Thickness(left: outside, top: 0, right: outside, bottom: 0)
        button.padding = Thickness(left: inset - outside, top: 0, right: inset - outside, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        try? AutomationProperties.setName(button, name)
        if let action { button.click.addHandler { _, _ in action() } }
        if let help { HoverHint.show(help, on: button) }
        return button
    }

    static func icon(_ glyph: String) -> FontIcon {
        ComposerParts.glyph(glyph, size: Double(DesignRailInfoMetrics.glyph))
    }

    static func logo(_ harness: HarnessKind) -> FrameworkElement? {
        HarnessIcon.element(for: harness, size: TextScale.shared.value.room(17, holding: size))
    }

    static func title(_ words: String, color: ThemeColor = WindowsTheme.text, isStrong: Bool = false,
                      offersWhole: Bool = false) -> Grid {
        MiddleLabel(words, size: size, color: color, weight: isStrong ? 600 : 400, offersWhole: offersWhole).view
    }

    static func value(_ words: String, color: ThemeColor = WindowsTheme.secondaryText) -> TextBlock {
        ConversationStyle.steady(ComposerParts.label(words, size: valueSize, color: color, weight: 400))
    }

    static func heading(_ words: String) -> TextBlock {
        let label = ComposerParts.label(words, size: valueSize, weight: 500)
        label.margin = Thickness(left: inset, top: 3, right: inset, bottom: 5)
        try? AutomationProperties.setHeadingLevel(label, .level3)
        return label
    }

    static func detail(_ title: String, _ value: String) -> FrameworkElement {
        let name = Self.title(title, offersWhole: true), words = Self.value(value)
        let width = HomeRows.width(ComposerParts.label(title, size: size, weight: 400)) + gap + HomeRows.width(words)
        guard width > wordsRoom else { return still(line(nil, name, [words])) }
        words.textWrapping = .wrap
        words.maxLines = 2
        let lines = RailCards.stack([name, words], spacing: 1)
        lines.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        return still(line(nil, lines))
    }

    static func within(_ element: UIElement?) -> FrameworkElement {
        let room = Border()
        room.padding = Thickness(left: inset, top: 6, right: inset, bottom: 6)
        room.child = element
        return room
    }

    static func beside(_ element: UIElement) -> UIElement {
        let room = Border()
        room.padding = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        room.child = element
        return room
    }

    static func list(_ rows: [UIElement]) -> StackPanel { RailCards.stack(rows, spacing: 0) }
}
