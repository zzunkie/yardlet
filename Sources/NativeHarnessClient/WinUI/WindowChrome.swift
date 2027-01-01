import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
final class WindowChrome {
    private struct LayerPlace: Equatable {
        var leading: Double
        var trailing: Double
        var hasTabs: Bool
    }

    static var titleBarHeight: Double { TitleBarLook.shown.bar }

    let surface = Grid()
    let body = Border()
    let footer = Border()
    private let layer = Border()
    private let titleLayer = Border()
    private let band = Border()
    private let bandLine = Grid()
    private let lines = [WindowTabShape.line(), WindowTabShape.line(), WindowTabShape.line()]
    private let title = Border()
    private let area = Border()
    private let header: FrameworkElement
    private var tabs: FrameworkElement?
    private(set) var isBodyRaised = false
    var onTitleRow: @MainActor () -> Void = {}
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
    private var bar: Grid?
    private var sidebar: FrameworkElement?
    private var onHeight: @MainActor (Double) -> Void = { _ in }
    private let name = TextBlock()
    private var connection: TextBlock?
    private var buttons: SidebarTitleButtons?
    private var place = SidebarTitlePlace()
    private var layerPlace: LayerPlace?
    private var scaled: ScaledWindowRoot?
    private var zoom = 1.0
    private let look = TitleBarLook.shown
    private let plate = SidebarPlateLook.shown

    init(header: FrameworkElement, leading: FrameworkElement? = nil, passthrough: @escaping () -> [FrameworkElement]) {
        self.passthrough = passthrough
        self.header = header
        for height in [GridLength(value: Self.titleBarHeight, gridUnitType: .pixel), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            surface.rowDefinitions.append(row)
        }
        layer.background = plate.isDesign ? SidebarStyle.clear : WindowsTheme.canvas.brush
        try? Grid.setRowSpan(layer, 4)
        surface.children.append(layer)
        titleLayer.borderBrush = Self.layerStroke.brush
        titleLayer.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        titleLayer.visibility = .collapsed
        surface.children.append(titleLayer)
        SidebarStyle.columns(bandLine, [SidebarStyle.auto, SidebarStyle.star])
        if let leading { bandLine.children.append(leading) }
        bandLine.children.append(lines[0])
        try? Grid.setColumn(title, 1)
        bandLine.children.append(title)
        title.child = header
        band.child = bandLine
        surface.children.append(band)
        lines[1].horizontalAlignment = .left
        lines[2].horizontalAlignment = .right
        for line in lines { line.visibility = .collapsed }
        surface.children.append(lines[1])
        surface.children.append(lines[2])
        for (row, slot) in [(1, area), (2, body), (3, footer)] {
            try? Grid.setRow(slot, Int32(row))
            surface.children.append(slot)
        }
        surface.sizeChanged.addHandler { [weak self] _, _ in self?.onTitleRow() }
        TextScale.shared.follow(self) { [weak self] in self?.fitRow() }
    }

    private var row: TitleBarRow { TitleBarRow(tabHeight: tabs == nil ? nil : WindowTabShape.shownHeight) }

    func followHeight(_ change: @escaping @MainActor (Double) -> Void) {
        onHeight = change
        change(row.height)
    }

    private func fitRow() {
        guard !isClosed else { return }
        let height = row.height
        surface.rowDefinitions.getAt(0)?.height = GridLength(value: height, gridUnitType: .pixel)
        bar?.height = height
        placeTools()
        sidebar?.margin = Thickness(left: plate.inset, top: height, right: 0, bottom: plate.inset)
        onHeight(height)
        showName()
        fitWindowButtons()
    }

    private var isOnPlate: Bool { place.isShown && place.isOffered }

    private func placeTools() {
        guard let tools = buttons?.view else { return }
        tools.height = plate.toolsHeight(inRow: row.height, isInside: isOnPlate)
        guard plate.isDesign else { return }
        let inset = plate.inset(isInside: isOnPlate)
        tools.margin = Thickness(left: inset, top: inset, right: 0, bottom: 0)
    }

    private func fitWindowButtons() {
        guard !isClosed, let titleBar = window?.appWindow.titleBar else { return }
        let option: TitleBarHeightOption = row.holdsTallButtons(zoom: zoom) ? .tall : .standard
        if titleBar.preferredHeightOption != option { titleBar.preferredHeightOption = option }
    }

    var titleRow: SplitTitleRow {
        SplitTitleRow(width: surface.actualWidth, leading: layout.leading + look.historyRoom, trailing: layout.trailing)
    }

    func raiseBody(_ isRaised: Bool) {
        guard isRaised != isBodyRaised else { return }
        isBodyRaised = isRaised
        title.visibility = isRaised ? .collapsed : .visible
        try? Grid.setRow(body, isRaised ? 0 : 2)
        try? Grid.setRowSpan(body, isRaised ? 3 : 1)
    }

    func show(tabs: FrameworkElement?) {
        guard tabs !== self.tabs else { return }
        self.tabs = tabs
        title.child = nil
        area.child = nil
        title.child = tabs ?? header
        area.child = tabs == nil ? nil : header
        fitRow()
        placeLayer()
    }

    private func placeLayer() {
        let next = LayerPlace(leading: layout.leading, trailing: layout.trailing, hasTabs: tabs != nil)
        guard next != layerPlace else { return }
        layerPlace = next
        let isParted = next.leading > 0
        let hasLine = next.hasTabs && !look.isDesign
        titleLayer.visibility = isParted && !look.isDesign ? .visible : .collapsed
        titleLayer.margin = Thickness(left: next.leading, top: 0, right: 0, bottom: 0)
        titleLayer.background = next.hasTabs ? SidebarStyle.clear : WindowsTheme.canvas.brush
        lines[1].width = next.leading
        lines[2].width = next.trailing
        for line in lines { line.visibility = hasLine ? .visible : .collapsed }
        let coversTitle = look.isDesign || !next.hasTabs && !isParted
        try? Grid.setRow(layer, coversTitle ? 0 : 1)
        try? Grid.setRowSpan(layer, coversTitle ? 4 : 3)
        onTitleRow()
    }

    func frame(_ window: Window, title: String, subtitle: TextBlock? = nil, sidebar: FrameworkElement,
               buttons: SidebarTitleButtons, content: Grid, keys: TaskKeys?) {
        self.window = window
        window.title = title
        window.extendsContentIntoTitleBar = true
        window.systemBackdrop = WindowsTheme.backdrop()
        self.sidebar = sidebar
        let root = Grid()
        self.root = root
        keys?.titleButtons = buttons.all
        keys?.install(on: root)
        root.children.append(content)
        connection = subtitle
        let (bar, brand) = Self.titleBar(name, subtitle: subtitle)
        self.brand = brand
        self.bar = bar
        root.children.append(bar)
        self.buttons = buttons
        place.namesHost = subtitle != nil
        place.sidebarWidth = sidebar.width
        placeButtons()
        fitRow()
        root.children.append(buttons.view)
        let scaled = ScaledWindowRoot(root: root) { [weak self] in self?.follow(zoom: $0) }
        self.scaled = scaled
        window.content = scaled.view
        try? window.setTitleBar(bar)
        pointerSource = try? InputNonClientPointerSource.getForWindowId(window.appWindow.id)
        let handle = window.appWindow.id.value
        window.closed.addHandler { [weak self] _, _ in
            self?.isClosed = true
            WindowKeyboard.forget(handle)
        }
        root.layoutUpdated.addHandler { [weak self] _, _ in self?.placeRegions() }
        root.loaded.addHandler { [weak self] sender, _ in
            guard let host = (sender as? UIElement)?.xamlRoot else { return }
            host.changed.addHandler { [weak self] _, _ in self?.placeRegions() }
        }
        WindowsTheme.follow(scaled.view)
        followTheme(of: root)
        QAEventLog.shared.write("window chrome: \(window.systemBackdrop == nil ? "opaque" : "mica"), title bar \(title)")
    }

    func rename(_ title: String) {
        guard !isClosed, let window, window.title != title else { return }
        window.title = title
        showName()
    }

    func showName() {
        guard !isClosed, let title = window?.title else { return }
        let hasTwoLines = row.holdsTwoLines(TextScale.shared.value), words = connection?.text ?? ""
        connection?.visibility = hasTwoLines ? .visible : .collapsed
        name.text = hasTwoLines || words.isEmpty ? title : "\(title) · \(words)"
    }

    func returnTitleBar() {
        guard !isClosed, let window, let appWindow = window.appWindow else { return }
        isClosed = true
        try? appWindow.hide()
        try? window.setTitleBar(nil)
        window.extendsContentIntoTitleBar = false
        try? appWindow.titleBar.resetToDefault()
    }

    private func follow(zoom: Double) {
        self.zoom = zoom
        guard !isClosed else { return }
        fitWindowButtons()
        placeRegions()
    }

    private func followTheme(of root: Grid) {
        drawButtons(dark: root.actualTheme == .dark)
        if NewDesign.shows(.colors) {
            WindowsTheme.followColors(self) { [weak self] in self?.drawButtons(dark: WindowsTheme.isDark) }
        }
        root.actualThemeChanged.addHandler { [weak self] sender, _ in
            guard let sender, sender.isLoaded else { return }
            self?.drawButtons(dark: sender.actualTheme == .dark)
        }
        root.loaded.addHandler { [weak self] sender, _ in
            guard let root = sender as? FrameworkElement else { return }
            self?.drawButtons(dark: root.actualTheme == .dark)
        }
    }

    private func drawButtons(dark: Bool) {
        guard !isClosed, let window else { return }
        window.appWindow.titleBar.paintButtons(dark: dark)
    }

    func follow(sidebarWidth: Double, isShown: Bool, isOffered: Bool = true) {
        place.sidebarWidth = sidebarWidth
        place.isShown = isShown
        place.isOffered = isOffered
        placeButtons()
        layout.take(leading: isShown && isOffered ? 0 : place.width)
        applyLayout()
    }

    func offer(newTask: Bool) {
        guard place.offersNewTask != newTask else { return }
        place.offersNewTask = newTask
        placeButtons()
    }

    private func placeButtons() {
        buttons?.show(place)
        let inset = plate.inset(isInside: isOnPlate)
        if plate.isDesign { placeTools() }
        brand?.margin = Thickness(left: place.brandLeading + inset, top: inset, right: 0, bottom: 0)
        brand?.width = place.brandWidth
        if look.isDesign { brand?.visibility = place.brandWidth > 0 ? .visible : .collapsed }
    }

    private func applyLayout() {
        guard !isClosed else { return }
        padding.apply(layout)
        placeLayer()
    }

    static func styleContent(_ content: Border) {
        content.background = SidebarStyle.clear
        content.borderBrush = layerStroke.brush
        content.borderThickness = Thickness(left: SidebarPlateLook.shown.isDesign ? 0 : 1, top: 0, right: 0, bottom: 0)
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
        let rects = (passthrough() + (buttons?.interactive ?? [])).compactMap { Self.bounds(of: $0, scale: scale) }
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

    static let layerStroke = ThemeColor(light: .ink(0.06), dark: .ink(0.10), design: \.line)
    private static func titleBar(_ text: TextBlock, subtitle: TextBlock?) -> (bar: Grid, brand: Grid) {
        let bar = Grid()
        bar.height = titleBarHeight
        bar.verticalAlignment = .top
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        row.columnSpacing = 8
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
