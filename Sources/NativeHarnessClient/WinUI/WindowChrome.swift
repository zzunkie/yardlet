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
    let footer = Border()
    private let layer = Border()
    private let band = Border()
    private let bandLine = Grid()
    private let title = Border()
    private let area = Border()
    private let header: FrameworkElement
    private var tabs: FrameworkElement?
    private let passthrough: () -> [FrameworkElement]
    private var pointerSource: InputNonClientPointerSource?
    private var window: Window?
    private var root: Grid?
    private var shownPassthrough: [[Int32]] = []
    private var layout = TitleBarLayout()
    private lazy var padding = TitleBarPaddingApplier(
        set: { [band] layout in
            try XamlSetters.setPadding(Thickness(left: layout.leading, top: 0, right: layout.trailing, bottom: 0), on: band)
        },
        log: { QAEventLog.shared.write($0) })
    private var ignoredInset: Int32?
    private var isPlacing = false
    private var isClosed = false
    private var brand: Grid?
    private var sidebarButton: FrameworkElement?
    private var scaled: ScaledWindowRoot?
    private var zoom = 1.0
    private static let brandLeading: Double = 16
    private static let brandTrailing: Double = 12
    private static let sidebarButtonWidth: Double = 30

    init(header: FrameworkElement, leading: FrameworkElement? = nil, passthrough: @escaping () -> [FrameworkElement]) {
        self.passthrough = passthrough
        self.header = header
        for height in [GridLength(value: Self.titleBarHeight, gridUnitType: .pixel), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            surface.rowDefinitions.append(row)
        }
        layer.background = Self.layerFill.brush
        try? Grid.setRowSpan(layer, 4)
        surface.children.append(layer)
        SidebarStyle.columns(bandLine, [SidebarStyle.auto, SidebarStyle.star])
        if let leading { bandLine.children.append(leading) }
        try? Grid.setColumn(title, 1)
        bandLine.children.append(title)
        title.child = header
        band.child = bandLine
        surface.children.append(band)
        for (row, slot) in [(1, area), (2, body), (3, footer)] {
            try? Grid.setRow(slot, Int32(row))
            surface.children.append(slot)
        }
    }

    func show(tabs: FrameworkElement?) {
        guard tabs !== self.tabs else { return }
        self.tabs = tabs
        title.child = nil
        area.child = nil
        title.child = tabs ?? header
        area.child = tabs == nil ? nil : header
        try? Grid.setRow(layer, tabs == nil ? 0 : 1)
        try? Grid.setRowSpan(layer, tabs == nil ? 4 : 3)
    }

    func frame(_ window: Window, title: String, subtitle: TextBlock? = nil, sidebar: FrameworkElement,
               sidebarButton: FrameworkElement, content: Grid, keys: TaskKeys?) {
        self.window = window
        window.title = title
        window.extendsContentIntoTitleBar = true
        window.systemBackdrop = MicaBackdrop()
        window.appWindow.titleBar.preferredHeightOption = .tall
        sidebar.margin = Thickness(left: 0, top: Self.titleBarHeight, right: 0, bottom: 0)
        let root = Grid()
        self.root = root
        keys?.install(on: root)
        root.children.append(content)
        let (bar, brand) = Self.titleBar(title, subtitle: subtitle)
        self.brand = brand
        brand.width = Self.brandWidth(sidebar.width)
        root.children.append(bar)
        self.sidebarButton = sidebarButton
        sidebarButton.horizontalAlignment = .left
        sidebarButton.verticalAlignment = .top
        placeSidebarButton(sidebarWidth: sidebar.width, isShown: true)
        root.children.append(sidebarButton)
        let scaled = ScaledWindowRoot(root: root) { [weak self] in self?.follow(zoom: $0) }
        self.scaled = scaled
        window.content = scaled.view
        try? window.setTitleBar(bar)
        pointerSource = try? InputNonClientPointerSource.getForWindowId(window.appWindow.id)
        window.closed.addHandler { [weak self] _, _ in self?.isClosed = true }
        root.layoutUpdated.addHandler { [weak self] _, _ in self?.placeRegions() }
        root.loaded.addHandler { [weak self] sender, _ in
            (sender as? UIElement)?.xamlRoot?.changed.addHandler { [weak self] _, _ in self?.placeRegions() }
        }
        WindowsTheme.follow(root)
        followTheme(of: root)
        QAEventLog.shared.write("window chrome: mica, title bar \(title)")
    }

    private func follow(zoom: Double) {
        self.zoom = zoom
        window?.appWindow.titleBar.preferredHeightOption = zoom < 0.92 ? .standard : .tall
        placeRegions()
    }

    private func followTheme(of root: Grid) {
        drawButtons(dark: root.actualTheme == .dark)
        root.actualThemeChanged.addHandler { [weak self] sender, _ in
            guard let sender, sender.isLoaded else { return }
            self?.drawButtons(dark: sender.actualTheme == .dark)
        }
    }

    private func drawButtons(dark: Bool) {
        guard let window else { return }
        window.appWindow.titleBar.preferredTheme = dark ? .dark : .light
    }

    func follow(sidebarWidth: Double, isShown: Bool) {
        brand?.width = Self.brandWidth(isShown ? sidebarWidth : DesktopSidebarWidth.standard)
        placeSidebarButton(sidebarWidth: sidebarWidth, isShown: isShown)
        layout.take(leading: isShown ? 0 : DesktopSidebarWidth.standard - Self.brandTrailing)
        applyLayout()
    }

    private func applyLayout() {
        guard !isClosed else { return }
        padding.apply(layout)
    }

    private func placeSidebarButton(sidebarWidth: Double, isShown: Bool) {
        guard let sidebarButton else { return }
        let width = Self.usable(sidebarWidth) - Self.sidebarButtonWidth - 8
        sidebarButton.margin = Thickness(left: max(0, width), top: (Self.titleBarHeight - Self.sidebarButtonWidth) / 2,
                                         right: 0, bottom: 0)
        sidebarButton.visibility = isShown ? .visible : .collapsed
    }

    private static func usable(_ sidebarWidth: Double) -> Double {
        sidebarWidth.isFinite && sidebarWidth > 0 ? sidebarWidth : DesktopSidebarWidth.standard
    }

    private static func brandWidth(_ sidebarWidth: Double) -> Double {
        max(0, usable(sidebarWidth) - brandLeading - brandTrailing - sidebarButtonWidth)
    }

    static func styleContent(_ content: Border) {
        content.background = SidebarStyle.clear
        content.borderBrush = layerStroke.brush
        content.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        content.cornerRadius = CornerRadius(topLeft: 0, topRight: 0, bottomRight: 0, bottomLeft: 0)
    }

    private func placeRegions() {
        guard !isPlacing, !isClosed, let window, let xamlRoot = band.xamlRoot else { return }
        isPlacing = true
        defer { isPlacing = false }
        let rawScale = Double(xamlRoot.rasterizationScale)
        let rightInset = window.appWindow.titleBar.rightInset
        if layout.take(rightInset: rightInset, scale: rawScale, zoom: zoom) {
            ignoredInset = nil
        } else if rightInset != ignoredInset {
            ignoredInset = rightInset
            QAEventLog.shared.write("title bar: kept \(layout.trailing) for right inset \(rightInset) at scale \(rawScale)")
        }
        applyLayout()
        guard let scale = DisplayScale.usable(rawScale) else { return }
        let rects = (passthrough() + [sidebarButton].compactMap(\.self)).compactMap { Self.bounds(of: $0, scale: scale) }
        let edges = rects.map { [$0.x, $0.y, $0.width, $0.height] }
        guard edges != shownPassthrough, let pointerSource else { return }
        shownPassthrough = edges
        if rects.isEmpty {
            try? pointerSource.clearRegionRects(.passthrough)
        } else {
            try? pointerSource.setRegionRects(.passthrough, rects)
        }
    }

    private static func bounds(of element: FrameworkElement, scale: Double) -> RectInt32? {
        guard element.visibility == .visible, element.actualWidth > 0, element.actualHeight > 0,
              let transform = try? element.transformToVisual(nil),
              let rect = try? transform.transformBounds(Rect(x: 0, y: 0, width: Float(element.actualWidth),
                                                              height: Float(element.actualHeight)))
        else { return nil }
        let leftEdge = (Double(rect.x) * scale).rounded(.down), topEdge = (Double(rect.y) * scale).rounded(.down)
        let rightEdge = ((Double(rect.x) + Double(rect.width)) * scale).rounded(.up)
        let bottomEdge = ((Double(rect.y) + Double(rect.height)) * scale).rounded(.up)
        guard let left = DisplayScale.pixel(leftEdge), let top = DisplayScale.pixel(topEdge),
              let width = DisplayScale.pixel(rightEdge - leftEdge), let height = DisplayScale.pixel(bottomEdge - topEdge)
        else { return nil }
        return RectInt32(x: left, y: top, width: width, height: height)
    }

    static let layerStroke = ThemeColor(light: .ink(0.06), dark: .ink(0.10))
    static let layerFill = ThemeColor(light: .paper(0.5), dark: UWP.Color(a: 0x4C, r: 0x3A, g: 0x3A, b: 0x3A))

    private static func titleBar(_ title: String, subtitle: TextBlock?) -> (bar: Grid, brand: Grid) {
        let bar = Grid()
        bar.height = titleBarHeight
        bar.verticalAlignment = .top
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        row.columnSpacing = 12
        row.margin = Thickness(left: brandLeading, top: 0, right: 0, bottom: 0)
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
        text.foreground = WindowsTheme.text.brush
        text.textWrapping = .noWrap
        text.textTrimming = .characterEllipsis
        let lines = StackPanel()
        lines.verticalAlignment = .center
        lines.children.append(text)
        if let subtitle {
            text.fontWeight = UWP.FontWeight(weight: 500)
            subtitle.fontSize = 11
            subtitle.foreground = WindowsTheme.secondaryText.brush
            subtitle.textWrapping = .noWrap
            subtitle.textTrimming = .characterEllipsis
            lines.children.append(subtitle)
        }
        try? Grid.setColumn(lines, 1)
        row.children.append(lines)
        bar.children.append(row)
        return (bar, row)
    }
}
