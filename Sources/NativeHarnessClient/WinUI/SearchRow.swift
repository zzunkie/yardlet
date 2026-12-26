import Foundation
import UWP
import WinUI

@MainActor
enum SearchRow {
    static func style(_ field: TextBox, words: String, height: Double = 30, cornerRadius: Double = 8,
                      fill: ThemeColor = WindowsTheme.input) -> Grid {
        field.placeholderText = words
        try? AutomationProperties.setName(field, words)
        field.fontSize = SidebarStyle.titleFontSize
        field.minHeight = height
        field.padding = Thickness(left: 30, top: height < 30 ? 4 : 6, right: 8, bottom: height < 30 ? 4 : 5)
        SidebarStyle.styleSearch(field, cornerRadius: cornerRadius, fill: fill)
        let row = Grid(), magnifier = SidebarStyle.glyph("\u{E721}", size: 12, color: WindowsTheme.secondaryText)
        magnifier.width = 30
        magnifier.horizontalAlignment = .left
        magnifier.verticalAlignment = .center
        magnifier.isHitTestVisible = false
        row.children.append(field)
        row.children.append(magnifier)
        offerClear(of: field, in: row)
        return row
    }

    static func offerClear(of field: TextBox, in row: Grid) {
        let clear = ComposerParts.iconButton("\u{E894}", name: L10n.string("Clear search"), size: 11,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        clear.width = 24
        clear.height = 24
        clear.margin = Thickness(left: 0, top: 0, right: 3, bottom: 0)
        clear.horizontalAlignment = .right
        clear.visibility = .collapsed
        clear.click.addHandler { sender, _ in
            guard let row = (sender as? Button)?.parent as? Grid,
                  let field = row.children.compactMap({ $0 as? TextBox }).first else { return }
            field.text = ""
            _ = try? field.focus(.programmatic)
        }
        row.children.append(clear)
        field.textChanged.addHandler { sender, _ in
            let field = sender as? TextBox
            showClear(beside: field, isTyping: field?.focusState != .unfocused)
        }
        field.gotFocus.addHandler { sender, _ in showClear(beside: sender as? TextBox, isTyping: true) }
        field.lostFocus.addHandler { sender, _ in showClear(beside: sender as? TextBox, isTyping: false) }
    }

    private static func showClear(beside field: TextBox?, isTyping: Bool) {
        guard let field, let row = field.parent as? Grid,
              let clear = row.children.compactMap({ $0 as? Button }).first else { return }
        let isOffered = !field.text.isEmpty && !isTyping
        clear.visibility = isOffered ? .visible : .collapsed
        field.padding.right = isOffered ? 28 : 8
    }

    static func plain(_ field: TextBox, words: String) -> Border {
        field.placeholderText = words
        try? AutomationProperties.setName(field, words)
        field.fontSize = SidebarStyle.titleFontSize
        ComposerParts.styleBare(field)
        field.minHeight = SidePanelParts.toolbarHeight
        field.padding = Thickness(left: 36, top: 11, right: 12, bottom: 10)
        let row = Grid(), magnifier = ConversationStyle.icon("\u{E721}", size: 14)
        magnifier.margin = Thickness(left: 12, top: 0, right: 0, bottom: 0)
        magnifier.horizontalAlignment = .left
        magnifier.isHitTestVisible = false
        row.children.append(field)
        row.children.append(magnifier)
        let frame = Border()
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        frame.child = row
        return frame
    }
}
