import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
final class WindowChrome {
    static let titleBarHeight: Double = 48

    let surface = Grid()
    let body = Border()
    private let band = Border()
    private let passthrough: () -> [FrameworkElement]
    private var pointerSource: InputNonClientPointerSource?
    private var window: Window?
    private var shownPassthrough: [[Int32]] = []
    private var shownInset: Double = -1

    init(header: FrameworkElement, passthrough: @escaping () -> [FrameworkElement]) {
        self.passthrough = passthrough
        for height in [GridLength(value: Self.titleBarHeight, gridUnitType: .pixel), GridLength(value: 1, gridUnitType: .star)] {
            let row = RowDefinition()
            row.height = height
            surface.rowDefinitions.append(row)
        }
        band.child = header
        surface.children.append(band)
        try? Grid.setRow(body, 1)
        surface.children.append(body)
    }

    func frame(_ window: Window, title: String, subtitle: TextBlock? = nil, sidebar: FrameworkElement, content: Grid) {
        self.window = window
        window.title = title
        window.extendsContentIntoTitleBar = true
        window.systemBackdrop = MicaBackdrop()
        window.appWindow.titleBar.preferredHeightOption = .tall
        sidebar.margin = Thickness(left: 0, top: Self.titleBarHeight, right: 0, bottom: 0)
        let root = Grid()
        root.children.append(content)
        let bar = Self.titleBar(title, subtitle: subtitle)
        root.children.append(bar)
        window.content = root
        try? window.setTitleBar(bar)
        pointerSource = try? InputNonClientPointerSource.getForWindowId(window.appWindow.id)
        root.layoutUpdated.addHandler { [weak self] _, _ in self?.placeRegions() }
        WindowsTheme.follow(root)
        QAEventLog.shared.write("window chrome: mica, title bar \(title)")
    }

    static func styleContent(_ content: Border) {
        content.background = layerFill.brush
        content.borderBrush = layerStroke.brush
        content.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        content.cornerRadius = CornerRadius(topLeft: 0, topRight: 0, bottomRight: 0, bottomLeft: 0)
    }

    private func placeRegions() {
        guard let window else { return }
        let scale = band.xamlRoot.map { Double($0.rasterizationScale) } ?? 1
        let inset = Double(window.appWindow.titleBar.rightInset) / max(scale, 1)
        if inset != shownInset {
            shownInset = inset
            band.padding = Thickness(left: 0, top: 0, right: inset, bottom: 0)
        }
        let rects = passthrough().compactMap { Self.bounds(of: $0, scale: scale) }
        let edges = rects.map { [$0.x, $0.y, $0.width, $0.height] }
        guard edges != shownPassthrough, let pointerSource else { return }
        shownPassthrough = edges
        try? pointerSource.setRegionRects(.passthrough, rects)
    }

    private static func bounds(of element: FrameworkElement, scale: Double) -> RectInt32? {
        guard element.visibility == .visible, element.actualWidth > 0, element.actualHeight > 0,
              let transform = try? element.transformToVisual(nil),
              let rect = try? transform.transformBounds(Rect(x: 0, y: 0, width: Float(element.actualWidth),
                                                              height: Float(element.actualHeight)))
        else { return nil }
        return RectInt32(x: Int32((Double(rect.x) * scale).rounded(.down)), y: Int32((Double(rect.y) * scale).rounded(.down)),
                         width: Int32((Double(rect.width) * scale).rounded(.up)),
                         height: Int32((Double(rect.height) * scale).rounded(.up)))
    }

    private static let layerStroke = ThemeColor(light: .ink(0.06), dark: .ink(0.10))
    private static let layerFill = ThemeColor(light: .paper(0.5), dark: UWP.Color(a: 0x4C, r: 0x3A, g: 0x3A, b: 0x3A))

    private static func titleBar(_ title: String, subtitle: TextBlock?) -> Grid {
        let bar = Grid()
        bar.height = titleBarHeight
        bar.verticalAlignment = .top
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        row.columnSpacing = 12
        row.margin = Thickness(left: 16, top: 0, right: 0, bottom: 0)
        row.width = WindowsTheme.sidebarWidth - 28
        row.horizontalAlignment = .left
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
        text.textWrapping = .noWrap
        text.textTrimming = .characterEllipsis
        text.maxWidth = subtitle == nil ? WindowsTheme.sidebarWidth - 56 : 120
        try? Grid.setColumn(text, 1)
        row.children.append(text)
        if let subtitle {
            subtitle.fontSize = 12
            subtitle.verticalAlignment = .center
            subtitle.foreground = WindowsTheme.secondaryText.brush
            subtitle.textWrapping = .noWrap
            subtitle.textTrimming = .characterEllipsis
            try? Grid.setColumn(subtitle, 2)
            row.children.append(subtitle)
        }
        bar.children.append(row)
        return bar
    }
}
