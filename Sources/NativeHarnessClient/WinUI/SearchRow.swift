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
        return row
    }
}
