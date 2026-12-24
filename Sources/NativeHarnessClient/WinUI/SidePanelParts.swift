import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum SidePanelParts {
    static let toolbarHeight: Double = 40

    static func headerButton(_ glyph: String, _ name: String) -> Button {
        ComposerParts.iconButton(glyph, name: L10n.string(name), size: 12, foreground: WindowsTheme.secondaryText, fill: nil,
                                 radius: 6)
    }

    static func backRow() -> (view: Border, button: Button) {
        let name = L10n.string("Back to conversation"), button = Button()
        ComposerParts.styleFlat(button)
        button.height = 26
        button.padding = Thickness(left: 6, top: 0, right: 8, bottom: 0)
        button.horizontalAlignment = .left
        button.content = ConversationStyle.row([
            ComposerParts.glyph("\u{E76B}", size: 10, color: WindowsTheme.secondaryText),
            ComposerParts.label(name, size: ConversationStyle.calloutSize, color: WindowsTheme.secondaryText)
        ])
        try? AutomationProperties.setName(button, name)
        let row = Border()
        row.padding = Thickness(left: 6, top: 5, right: 6, bottom: 5)
        row.borderBrush = WindowsTheme.separator.brush
        row.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        row.visibility = .collapsed
        row.child = button
        return (row, button)
    }

    static func segment(_ title: String, isOn: Bool, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: isOn ? WindowsTheme.selectedFill.brush : nil)
        button.height = ComposerParts.controlHeight
        button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        button.verticalAlignment = .center
        button.content = ComposerParts.label(title, size: 12, color: isOn ? WindowsTheme.text : WindowsTheme.secondaryText)
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func row(_ content: UIElement, name: String, isSelected: Bool,
                    action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        styleRow(button, isSelected: isSelected)
        button.content = content
        try? AutomationProperties.setName(button, name)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func styleRow(_ button: Button, isSelected: Bool) {
        ComposerParts.styleFlat(button, rest: isSelected ? WindowsTheme.selectedFill.brush : nil)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 8, top: 4, right: 8, bottom: 4)
        button.minHeight = 28
    }

    static func offerMenu(on element: UIElement, _ menu: @escaping @MainActor () -> MenuFlyout?) {
        element.contextRequested.addHandler { sender, args in
            guard let place = sender as? FrameworkElement, let args, let menu = menu() else { return }
            args.handled = true
            let options = FlyoutShowOptions()
            var point = WindowsFoundation.Point(x: 0, y: 0)
            if (try? args.tryGetPosition(place, &point)) == true { options.position = point }
            try? menu.showAt(place, options)
        }
    }

    static func counts(added: Int, removed: Int) -> StackPanel {
        let plus = ConversationStyle.text("+\(added)", size: ConversationStyle.captionSize, selectable: false, wraps: false)
        plus.foreground = ConversationStyle.green.solid.brush
        let minus = ConversationStyle.text("\u{2212}\(removed)", size: ConversationStyle.captionSize, selectable: false,
                                           wraps: false)
        minus.foreground = ConversationStyle.red.solid.brush
        let row = ConversationStyle.row([plus, minus], spacing: 4)
        row.verticalAlignment = .center
        return row
    }

    static func path(_ path: String) -> Grid {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star])
        grid.columnSpacing = 6
        grid.verticalAlignment = .center
        let file = ComposerParts.label(String(parts.last ?? Substring(path)), size: 12, color: WindowsTheme.text, weight: 400)
        grid.children.append(file)
        if parts.count > 1 {
            let folder = ComposerParts.label(parts.dropLast().joined(separator: "/"), size: 12,
                                             color: WindowsTheme.tertiaryText, weight: 400)
            try? Grid.setColumn(folder, 1)
            grid.children.append(folder)
        }
        try? ToolTipService.setToolTip(grid, path)
        return grid
    }

    static func statusBadge(_ file: DiffFile) -> Border {
        let letter: String
        let tint: ThemeColor
        if file.oldPath == nil {
            letter = "A"; tint = ConversationStyle.green.solid
        } else if file.newPath == nil {
            letter = "D"; tint = ConversationStyle.red.solid
        } else if file.oldPath != file.newPath {
            letter = "R"; tint = WindowsTheme.accent
        } else {
            letter = "M"; tint = ConversationStyle.orange.solid
        }
        let text = TextBlock()
        text.text = letter
        text.fontSize = 10
        text.fontWeight = UWP.FontWeight(weight: 600)
        text.foreground = tint.brush
        text.horizontalAlignment = .center
        text.verticalAlignment = .center
        let badge = Border()
        badge.width = 16
        badge.height = 16
        badge.cornerRadius = ConversationStyle.corners(4)
        badge.borderBrush = tint.brush
        badge.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        badge.verticalAlignment = .center
        badge.child = text
        try? AutomationProperties.setName(badge, file.status)
        try? ToolTipService.setToolTip(badge, file.status)
        return badge
    }

    static func code(_ string: String, tone: ConversationStyle.Tone) -> TextBlock {
        let block = ConversationStyle.text(string.withoutTrailingReturn, size: ConversationStyle.smallCodeSize, tone: tone,
                                           selectable: false, wraps: false)
        block.textTrimming = .none
        block.fontFamily = ConversationStyle.codeFont()
        block.verticalAlignment = .center
        return block
    }

    static func notice(_ text: String) -> TextBlock {
        let block = ConversationStyle.text(text, size: ConversationStyle.captionSize, tone: .secondary)
        block.margin = Thickness(left: 10, top: 8, right: 10, bottom: 8)
        return block
    }

    static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }

    static func emptyState(title: String, detail: String?, glyph: String?) -> StackPanel {
        let stack = StackPanel()
        stack.spacing = 9
        stack.maxWidth = 420
        stack.margin = Thickness(left: 30, top: 0, right: 30, bottom: 0)
        stack.horizontalAlignment = .center
        stack.verticalAlignment = .center
        if let glyph {
            let mark = ConversationStyle.icon(glyph, size: 20, brush: WindowsTheme.tertiaryText.brush)
            mark.horizontalAlignment = .center
            stack.children.append(mark)
        }
        let heading = ConversationStyle.text(title, size: ConversationStyle.calloutSize,
                                             tone: glyph == nil ? .secondary : .primary, semibold: glyph != nil)
        heading.textAlignment = .center
        stack.children.append(heading)
        if let detail, !detail.isEmpty {
            let line = ConversationStyle.text(detail, size: ConversationStyle.captionSize, tone: .secondary)
            line.textAlignment = .center
            stack.children.append(line)
        }
        return stack
    }

    static func loading(_ title: String) -> StackPanel {
        let stack = StackPanel()
        stack.spacing = 8
        stack.horizontalAlignment = .center
        stack.verticalAlignment = .center
        let ring = ConversationStyle.spinner(size: 18)
        ring.horizontalAlignment = .center
        stack.children.append(ring)
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
        words.textAlignment = .center
        stack.children.append(words)
        return stack
    }
}
