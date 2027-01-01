import Foundation
import UWP
import WinUI

@MainActor
enum HomeRows {
    enum Glyph {
        static let chevron = "\u{E76C}"
        static let reply = "\u{E97A}"
        static let lightbulb = "\u{E82F}"
        static let dismiss = "\u{E711}"
        static let recurring = "\u{E81C}"
        static let checkmark = "\u{E73E}"
        static let checksFailed = "\u{EA39}"
    }

    static let padding: Double = 10
    static var markWidth: Double { TextScale.shared.value.room(14, holding: 11) }
    static let markSpacing: Double = 7
    static var detailInset: Double { markWidth + markSpacing }

    @MainActor
    enum Words {
        static let green = ThemeColor(light: .rgb(0.105, 0.539, 0.171), dark: .rgb(0.196, 0.843, 0.294), design: \.ok)
        static let orange = ThemeColor(light: .rgb(0.683, 0.399, 0), dark: .rgb(1, 0.62, 0.04), design: \.warn)
        static let red = ThemeColor(light: .rgb(0.868, 0.2, 0.165), dark: .rgb(1, 0.27, 0.23), design: \.bad)
    }

    static func button(vertical: Double = 0, isAnswering: Bool = false) -> Button {
        let button = Button()
        let line: Double = isAnswering ? 1 : 0
        if isAnswering {
            let fill = WindowsTheme.accentSoftFill.brush
            ComposerParts.styleFlat(button, rest: fill, pointerOver: fill, pressed: fill,
                                    border: WindowsTheme.accentSoftBorder.brush, radius: 8)
        } else {
            ComposerParts.styleFlat(button, radius: 8)
        }
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: padding - line, top: max(0, vertical - line), right: padding - line,
                                   bottom: max(0, vertical - line))
        button.minHeight = 32
        return button
    }

    static func tell(_ facts: [String?], of row: Button) {
        let words = facts.compactMap(\.self).filter { !$0.isEmpty }
        try? AutomationProperties.setItemStatus(row, words.joined(separator: ", "))
    }

    static func mark(_ content: FrameworkElement?) -> Grid {
        let mark = Grid()
        SidebarStyle.leastSquare(markWidth, of: mark)
        if let content { mark.children.append(content) }
        return mark
    }

    static func smallGlyph(_ code: String, color: ThemeColor = WindowsTheme.secondaryText) -> FontIcon {
        let icon = ComposerParts.glyph(code, size: 10.5, color: color)
        icon.horizontalAlignment = .center
        return icon
    }

    static func chevron(replies: Bool = false, isAnswering: Bool = false) -> FontIcon {
        let chevron = ComposerParts.glyph(replies ? Glyph.reply : Glyph.chevron, size: 10,
                                          color: isAnswering ? WindowsTheme.accent : WindowsTheme.secondaryText)
        chevron.opacity = isAnswering ? 1 : 0
        return chevron
    }

    static func reveal(_ chevron: FrameworkElement, in row: Button, isAnswering: Bool = false) {
        if !isAnswering { ConversationStyle.revealOnHover(chevron, in: row) }
    }

    static func withDismiss(_ row: Button, chevron: FrameworkElement, isAnswering: Bool = false, label: String,
                            action: @escaping @MainActor () -> Void) -> (view: FrameworkElement, dismiss: Button) {
        let container = Grid()
        container.children.append(row)
        let dismiss = Button()
        ComposerParts.styleFlat(dismiss, radius: 4)
        dismiss.minWidth = 20
        dismiss.minHeight = 20
        dismiss.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        dismiss.horizontalAlignment = .right
        dismiss.verticalAlignment = .center
        dismiss.margin = Thickness(left: 0, top: 0, right: 6, bottom: 0)
        dismiss.content = ComposerParts.glyph(Glyph.dismiss, size: 9)
        dismiss.opacity = 0
        dismiss.isHitTestVisible = false
        try? AutomationProperties.setName(dismiss, label)
        try? ToolTipService.setToolTip(dismiss, label)
        dismiss.click.addHandler { _, _ in PressOnce.act(action) }
        container.children.append(dismiss)
        let show: @MainActor () -> Void = {
            let isShown = dismiss.isHitTestVisible || dismiss.focusState != .unfocused
            dismiss.opacity = isShown ? 1 : 0
            chevron.opacity = !isShown && (isAnswering || row.focusState != .unfocused) ? 1 : 0
        }
        container.pointerEntered.addHandler { _, _ in
            dismiss.isHitTestVisible = true
            show()
        }
        container.pointerExited.addHandler { _, _ in
            dismiss.isHitTestVisible = false
            show()
        }
        container.gotFocus.addHandler { _, _ in show() }
        container.lostFocus.addHandler { _, _ in show() }
        return (container, dismiss)
    }

    static func width(_ element: UIElement) -> Double {
        try? element.measure(.init(width: .infinity, height: .infinity))
        return Double(element.desiredSize.width)
    }

    static func shareRoom(of row: Grid, name: TextBlock, column: Int) {
        let columns = row.columnDefinitions
        guard let columns, column + 1 < Int(columns.size) else { return }
        columns.getAt(UInt32(column))?.width = GridLength(value: 1000, gridUnitType: .star)
        columns.getAt(UInt32(column))?.maxWidth = width(name) + 1
        columns.getAt(UInt32(column + 1))?.width = SidebarStyle.star
    }

    static func line(leading: [FrameworkElement], title: FrameworkElement, place: TextBlock?, trailing: FrameworkElement? = nil,
                     spacing: Double = markSpacing) -> Grid {
        let line = Grid()
        line.columnSpacing = spacing
        let titleWidth = width(title) + 1
        let placeWidth = place.map(width) ?? 0
        var others = trailing.map(width) ?? 0
        var columns = 0
        @discardableResult
        func add(_ element: FrameworkElement?, _ length: GridLength) -> ColumnDefinition {
            let column = ColumnDefinition()
            column.width = length
            line.columnDefinitions.append(column)
            if let element {
                try? Grid.setColumn(element, Int32(columns))
                line.children.append(element)
            }
            columns += 1
            return column
        }
        for element in leading {
            others += width(element)
            add(element, SidebarStyle.auto)
        }
        add(title, GridLength(value: 1000, gridUnitType: .star)).maxWidth = titleWidth
        if let place { add(place, SidebarStyle.auto) }
        add(nil, SidebarStyle.star)
        if let trailing { add(trailing, SidebarStyle.auto) }
        guard let place else { return line }
        let needed = others + spacing * Double(columns - 1) + titleWidth + placeWidth
        line.sizeChanged.addHandler { _, change in
            guard let width = change.map({ Double($0.newSize.width) }), width > 0 else { return }
            place.visibility = needed <= width ? .visible : .collapsed
        }
        return line
    }
}
