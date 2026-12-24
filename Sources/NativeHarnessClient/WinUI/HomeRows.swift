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
    static let markWidth: Double = 14
    static let markSpacing: Double = 7
    static let detailInset = markWidth + markSpacing

    static func button(vertical: Double = 0) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: padding, top: vertical, right: padding, bottom: vertical)
        button.minHeight = 32
        return button
    }

    static func mark(_ content: FrameworkElement?) -> Grid {
        let mark = Grid()
        mark.width = markWidth
        mark.height = markWidth
        mark.verticalAlignment = .center
        if let content { mark.children.append(content) }
        return mark
    }

    static func smallGlyph(_ code: String, color: ThemeColor = WindowsTheme.secondaryText) -> FontIcon {
        let icon = ComposerParts.glyph(code, size: 10.5, color: color)
        icon.horizontalAlignment = .center
        return icon
    }

    static func chevron(replies: Bool, isAnswering: Bool) -> FontIcon {
        ComposerParts.glyph(replies ? Glyph.reply : Glyph.chevron, size: 10,
                            color: isAnswering ? WindowsTheme.accent : WindowsTheme.tertiaryText)
    }

    static func withDismiss(_ row: Button, chevron: FrameworkElement, label: String,
                            action: @escaping @MainActor () -> Void) -> (view: FrameworkElement, dismiss: Button) {
        let container = Grid()
        container.children.append(row)
        let dismiss = Button()
        ComposerParts.styleFlat(dismiss, radius: 4)
        dismiss.width = 20
        dismiss.height = 20
        dismiss.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        dismiss.horizontalAlignment = .right
        dismiss.verticalAlignment = .center
        dismiss.margin = Thickness(left: 0, top: 0, right: 6, bottom: 0)
        dismiss.content = ComposerParts.glyph(Glyph.dismiss, size: 9)
        dismiss.opacity = 0
        dismiss.isHitTestVisible = false
        try? AutomationProperties.setName(dismiss, label)
        try? ToolTipService.setToolTip(dismiss, label)
        dismiss.click.addHandler { _, _ in action() }
        container.children.append(dismiss)
        let show: @MainActor () -> Void = {
            let isShown = dismiss.isHitTestVisible || dismiss.focusState != .unfocused
            dismiss.opacity = isShown ? 1 : 0
            chevron.opacity = isShown ? 0 : 1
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

    static func line(leading: [FrameworkElement], title: TextBlock, place: TextBlock?, trailing: FrameworkElement) -> Grid {
        func width(_ element: UIElement) -> Double {
            try? element.measure(.init(width: .infinity, height: .infinity))
            return Double(element.desiredSize.width)
        }
        let line = Grid()
        line.columnSpacing = markSpacing
        let titleWidth = width(title) + 1
        let placeWidth = place.map(width) ?? 0
        var others = width(trailing)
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
        add(trailing, SidebarStyle.auto)
        guard let place else { return line }
        let needed = others + markSpacing * Double(columns - 1) + titleWidth + placeWidth
        line.sizeChanged.addHandler { _, change in
            guard let width = change.map({ Double($0.newSize.width) }), width > 0 else { return }
            place.visibility = needed <= width ? .visible : .collapsed
        }
        return line
    }
}
