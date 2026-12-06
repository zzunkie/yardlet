import Foundation
import UWP
import WinAppSDK
import WinUI

@MainActor
enum WindowChrome {
    static let titleBarHeight: Double = 48

    static func frame(_ window: Window, title: String, subtitle: TextBlock? = nil, content: FrameworkElement) {
        window.title = title
        window.extendsContentIntoTitleBar = true
        window.systemBackdrop = MicaBackdrop()
        window.appWindow.titleBar.preferredHeightOption = .tall
        let root = Grid()
        let barRow = RowDefinition()
        barRow.height = GridLength(value: titleBarHeight, gridUnitType: .pixel)
        let contentRow = RowDefinition()
        contentRow.height = GridLength(value: 1, gridUnitType: .star)
        root.rowDefinitions.append(barRow)
        root.rowDefinitions.append(contentRow)
        let bar = titleBar(title, subtitle: subtitle)
        root.children.append(bar)
        try? Grid.setRow(content, 1)
        root.children.append(content)
        window.content = root
        try? window.setTitleBar(bar)
        WindowsTheme.follow(root)
        QAEventLog.shared.write("window chrome: mica, title bar \(title)")
    }

    static func styleContent(_ content: Border) {
        content.background = layerFill.brush
        content.borderBrush = layerStroke.brush
        content.borderThickness = Thickness(left: 1, top: 1, right: 0, bottom: 0)
        content.cornerRadius = CornerRadius(topLeft: 8, topRight: 0, bottomRight: 0, bottomLeft: 0)
    }

    private static let layerStroke = ThemeColor(light: .ink(0.06), dark: .ink(0.10))
    private static let layerFill = ThemeColor(light: .paper(0.5), dark: UWP.Color(a: 0x4C, r: 0x3A, g: 0x3A, b: 0x3A))

    private static func titleBar(_ title: String, subtitle: TextBlock?) -> Grid {
        let bar = Grid()
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 12
        row.margin = Thickness(left: 16, top: 0, right: 0, bottom: 0)
        row.verticalAlignment = .center
        if let mark = PackagedImage.bitmap(named: "yardlet", subdirectory: "AppMark") {
            let icon = ImageIcon()
            icon.source = mark
            icon.width = 16
            icon.height = 16
            icon.verticalAlignment = .center
            row.children.append(icon)
        }
        let text = TextBlock()
        text.text = title
        text.fontSize = 12
        text.verticalAlignment = .center
        text.foreground = WindowsTheme.text.brush
        row.children.append(text)
        if let subtitle {
            subtitle.fontSize = 12
            subtitle.verticalAlignment = .center
            subtitle.foreground = WindowsTheme.secondaryText.brush
            row.children.append(subtitle)
        }
        bar.children.append(row)
        return bar
    }
}
