import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ImageViewer {
    struct Item {
        let name: String
        var file: URL?
        var pixelsPerPoint: Double?
        let load: @MainActor () async -> Data?

        init(name: String, file: URL? = nil, pixelsPerPoint: Double? = nil, load: @escaping @MainActor () async -> Data?) {
            self.name = name
            self.file = file
            self.pixelsPerPoint = pixelsPerPoint
            self.load = load
        }

        init(_ picture: ConversationPicture) {
            self.init(name: picture.name, file: picture.file) { await picture.originalData() }
        }
    }

    private static let headerHeight = 52.0
    private static let footerHeight = 60.0
    private static let dialogPadding = 24.0
    private static let scrollBar = 16.0
    private static let ink = SolidColorBrush(UWP.Color(a: 255, r: 255, g: 255, b: 255))
    private static let clear = SolidColorBrush(UWP.Color(a: 0, r: 255, g: 255, b: 255))
    private static func shade(_ opacity: Double) -> SolidColorBrush {
        SolidColorBrush(UWP.Color(a: UInt8(opacity * 255), r: 255, g: 255, b: 255))
    }

    private let items: [Item]
    private let root: XamlRoot
    private var index: Int
    private let dialog = ContentDialog()
    private let frame = Grid()
    private let scroller = ScrollViewer()
    private let image = Image()
    private let ring = ProgressRing()
    private let note = ConversationStyle.prose("", size: 13, selectable: false)
    private let title = MiddleLabel(weight: 600)
    private let count = ConversationStyle.text("", size: 12, selectable: false, wraps: false)
    private var copyButton = Button()
    private var saveButton = Button()
    private var markUpButton: Button?
    private let revealItem = TaskActions.item(L10n.string("Show in File Explorer")) {}
    private var previousButton: Button?
    private var nextButton: Button?
    private var outButton: Button?
    private var plusButton: Button?
    private var percentButton = Button()
    private let percent = ConversationStyle.text("", size: 12, selectable: false, wraps: false)
    private let zoomBar = Border()
    private var data: Data?
    private var isSaving = false
    private var size: CGSize?
    private var screenPixels: ImagePixelSize?
    private var zoom: ImageZoom?
    private var asked: Asked?
    private var fitsWindow = true
    private var loading: Task<Void, Never>?
    private var drag: (x: Double, y: Double)?
    private var markUp: (@MainActor () -> Void)?
    private var marksUp = false
    private static var shown: [ImageViewer] = []

    static func close(over root: XamlRoot) {
        for viewer in shown where viewer.root == root { try? viewer.dialog.hide() }
    }

    static func open(_ items: [Item], at index: Int = 0, over root: XamlRoot?, markUp: (@MainActor () -> Void)? = nil) {
        guard let root, items.indices.contains(index), let place = WindowDialogs.take(.picture, over: root) else { return }
        let viewer = ImageViewer(items, index: index, root: root, markUp: markUp)
        shown.append(viewer)
        Task {
            await viewer.show()
            shown.removeAll { $0 === viewer }
            WindowDialogs.leave(place)
            if viewer.marksUp { markUp?() }
        }
    }

    private init(_ items: [Item], index: Int, root: XamlRoot, markUp: (@MainActor () -> Void)?) {
        self.markUp = markUp
        self.items = items
        self.index = index
        self.root = root
        build()
    }

    private func show() async {
        resize()
        let changed = root.changed.addHandler { [weak self] _, _ in self?.resize() }
        load()
        titleBar?.preferredTheme = .dark
        _ = try? await dialog.showAsync()?.get()
        titleBar?.preferredTheme = WindowsTheme.isDark ? .dark : .light
        changed.dispose()
        loading?.cancel()
        image.source = nil
        QAEventLog.shared.write("image preview: closed")
    }

    private func build() {
        let rows = [GridLength(value: Self.headerHeight, gridUnitType: .pixel), GridLength(value: 1, gridUnitType: .star),
                    GridLength(value: Self.footerHeight, gridUnitType: .pixel)]
        for height in rows {
            let row = RowDefinition()
            row.height = height
            frame.rowDefinitions.append(row)
        }
        let margin = -Self.dialogPadding
        frame.margin = Thickness(left: margin, top: margin, right: margin, bottom: margin)
        for (row, element) in [header(), canvas(), footer()].enumerated() {
            try? Grid.setRow(element, Int32(row))
            frame.children.append(element)
        }
        frame.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, self?.take(TaskKeys.command(args.key, in: .images)) == true else { return }
            args.handled = true
        }
        WindowsShortcutPreferences.follow { [weak self] in
            self?.nameKeys()
            return self != nil
        }
        dialog.content = frame
        dialog.xamlRoot = root
        dialog.requestedTheme = .dark
        dialog.fullSizeDesired = true
        dialog.background = SolidColorBrush(UWP.Color(a: 230, r: 0, g: 0, b: 0))
        dialog.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        dialog.cornerRadius = ConversationStyle.corners(0)
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        _ = dialog.resources?.insert("ContentDialogTopOverlay", Self.clear)
        try? AutomationProperties.setName(dialog, L10n.string("Image preview"))
        dialog.begins { [weak self] in _ = try? self?.scroller.focus(.pointer) }
    }

    private func header() -> Grid {
        title.foreground = Self.ink
        title.view.maxWidth = 480
        ConversationStyle.steadyDigits(count)
        count.foreground = Self.shade(0.6)
        let words = ConversationStyle.row([title.view, count], spacing: 8)
        words.horizontalAlignment = .center
        words.verticalAlignment = .center
        copyButton = Self.button(ConversationStyle.Glyph.copy, L10n.string("Copy Image")) {
            [weak self] in self?.copy()
        }
        saveButton = Self.button("\u{E74E}", L10n.string("Save Image…")) { [weak self] in self?.save() }
        let close = Self.button(ConversationStyle.Glyph.cancel, L10n.string("Close image preview") + " (Esc)") { [weak self] in
            try? self?.dialog.hide()
        }
        try? AutomationProperties.setAutomationId(close, "CloseButton")
        var buttons = [copyButton, saveButton, close]
        if markUp != nil {
            let pencil = Self.button("\u{E76D}", L10n.string("Mark Up")) { [weak self] in self?.startMarkup() }
            markUpButton = pencil
            buttons.insert(pencil, at: 0)
        }
        let actions = ConversationStyle.row(buttons, spacing: 6)
        actions.horizontalAlignment = .right
        actions.verticalAlignment = .center
        actions.margin = Thickness(left: 0, top: 0, right: 14, bottom: 0)
        let header = Grid()
        header.children.append(words)
        header.children.append(actions)
        return header
    }

    private func canvas() -> Grid {
        image.stretch = .uniform
        image.contextFlyout = menu()
        image.doubleTapped.addHandler { [weak self] _, args in
            guard let self, let zoom = self.zoom else { return }
            let point = (try? args?.getPosition(self.scroller)).map { CGPoint(x: Double($0.x), y: Double($0.y)) }
            self.step(zoom.stepOfDoubleClick(fitsWindow: self.fitsWindow), around: point)
        }
        image.tapped.addHandler { _, args in args?.handled = true }
        followDrag()
        scroller.background = Self.clear
        scroller.zoomMode = .enabled
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .auto
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalContentAlignment = .center
        scroller.verticalContentAlignment = .center
        image.horizontalAlignment = .center
        image.verticalAlignment = .center
        scroller.isTabStop = true
        scroller.content = image
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.report() }
        scroller.tapped.addHandler { [weak self] _, args in
            guard let self, !self.isOnScrollBar(try? args?.getPosition(self.scroller)) else { return }
            try? self.dialog.hide()
        }
        ring.width = 16
        ring.height = 16
        note.foreground = Self.shade(0.7)
        note.horizontalAlignment = .center
        note.verticalAlignment = .center
        note.isHitTestVisible = false
        let canvas = Grid()
        let arrow = items.count > 1 ? 64.0 : 24.0
        for width in [GridLength(value: arrow, gridUnitType: .pixel), GridLength(value: 1, gridUnitType: .star),
                      GridLength(value: arrow, gridUnitType: .pixel)] {
            let column = ColumnDefinition()
            column.width = width
            canvas.columnDefinitions.append(column)
        }
        var parts: [(FrameworkElement, Int32)] = [(scroller, 1), (ring, 1), (note, 1)]
        if items.count > 1 {
            let previous = Self.button(ConversationStyle.Glyph.chevronLeft, L10n.string("Previous image"), side: 36) { [weak self] in
                self?.turn(by: -1)
            }
            let next = Self.button(ConversationStyle.Glyph.chevronRight, L10n.string("Next image"), side: 36) { [weak self] in
                self?.turn(by: 1)
            }
            for button in [previous, next] {
                button.horizontalAlignment = .center
                button.verticalAlignment = .center
            }
            previousButton = previous
            nextButton = next
            parts += [(previous, 0), (next, 2)]
        }
        for (part, column) in parts {
            try? Grid.setColumn(part, column)
            canvas.children.append(part)
        }
        return canvas
    }

    private func isOnScrollBar(_ point: Point?) -> Bool {
        guard let point else { return false }
        return scroller.scrollableHeight > 0 && Double(point.x) > scroller.actualWidth - Self.scrollBar
            || scroller.scrollableWidth > 0 && Double(point.y) > scroller.actualHeight - Self.scrollBar
    }

    private func footer() -> Border {
        let out = Self.button("\u{E738}", L10n.string("Zoom Out"), isFilled: false) { [weak self] in self?.step(.out) }
        let plus = Self.button("\u{E710}", L10n.string("Zoom In"), isFilled: false) { [weak self] in self?.step(.in) }
        outButton = out
        plusButton = plus
        percent.foreground = Self.ink
        percent.fontWeight = UWP.FontWeight(weight: 500)
        percent.minWidth = 48
        ConversationStyle.steadyDigits(percent)
        percent.textAlignment = .center
        percentButton = ConversationStyle.plainButton(percent, name: L10n.string("Actual Size")) { [weak self] in
            guard let self else { return }
            self.step(self.fitsWindow ? .actualSize : .fit)
        }
        percentButton.verticalAlignment = .center
        percentButton.minHeight = 28
        zoomBar.background = Self.shade(0.12)
        zoomBar.cornerRadius = ConversationStyle.corners(16)
        zoomBar.padding = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        zoomBar.horizontalAlignment = .center
        zoomBar.verticalAlignment = .center
        zoomBar.child = ConversationStyle.row([out, percentButton, plus], spacing: 2)
        return zoomBar
    }

    private static func button(_ glyph: String, _ name: String, side: Double = 30, isFilled: Bool = true,
                               action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = ConversationStyle.icon(glyph, size: 13, brush: ink)
        button.width = side
        button.height = side
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        button.cornerRadius = ConversationStyle.corners(side / 2)
        button.borderThickness = button.padding
        let fill = isFilled ? 0.12 : 0
        for (state, opacity) in [("", fill), ("PointerOver", 0.24), ("Pressed", 0.3), ("Disabled", fill)] {
            _ = button.resources?.insert("ButtonBackground" + state, shade(opacity))
        }
        button.background = shade(fill)
        describe(button, name)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private static func describe(_ button: Button, _ name: String) {
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
    }

    private func nameKeys() {
        let named: [(Button?, WindowsShortcut, String)] = [
            (copyButton, .imageCopy, "Copy Image"), (previousButton, .imagePrevious, "Previous image"),
            (nextButton, .imageNext, "Next image"), (outButton, .imageZoomOut, "Zoom Out"), (plusButton, .imageZoomIn, "Zoom In")
        ]
        for case let (button?, shortcut, title) in named { Self.describe(button, shortcut.named(L10n.string(title))) }
        update()
    }

    private static func enable(_ button: Button?, _ isEnabled: Bool) {
        button?.isEnabled = isEnabled
        button?.opacity = isEnabled ? 1 : 0.35
    }

    private func menu() -> MenuFlyout {
        let menu = MenuFlyout()
        if markUp != nil {
            menu.items.append(TaskActions.item(L10n.string("Mark Up")) { [weak self] in self?.startMarkup() })
            menu.items.append(MenuFlyoutSeparator())
        }
        menu.items.append(TaskActions.item(L10n.string("Copy Image")) { [weak self] in self?.copy() })
        menu.items.append(TaskActions.item(L10n.string("Save Image…")) { [weak self] in self?.save() })
        revealItem.click.addHandler { [weak self] _, _ in
            guard let self, let file = self.items[self.index].file else { return }
            WindowsFileExplorer.reveal(file)
        }
        menu.items.append(revealItem)
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Actual Size")) { [weak self] in self?.step(.actualSize) })
        menu.items.append(TaskActions.item(L10n.string("Zoom to Fit")) { [weak self] in self?.step(.fit) })
        return menu
    }

    private func startMarkup() {
        marksUp = true
        try? dialog.hide()
    }

    private var titleBar: AppWindowTitleBar? {
        guard let id = root.contentIslandEnvironment?.appWindowId,
              let bar = (try? AppWindow.getFromWindowId(id))?.titleBar, bar.extendsContentIntoTitleBar else { return nil }
        return bar
    }

    private func resize() {
        frame.width = Double(root.size.width)
        frame.height = Double(root.size.height)
        let titleHeight = titleBar.map { Double($0.height) / DisplayScale.atLeastOne(Double(root.rasterizationScale)) } ?? 0
        frame.padding = Thickness(left: 0, top: titleHeight, right: 0, bottom: 0)
        guard let screenPixels, size != size(of: screenPixels) else { return }
        size = size(of: screenPixels)
        fit()
    }

    private func size(of pixels: ImagePixelSize, scale: Double? = nil) -> CGSize {
        let scale = scale ?? DisplayScale.atLeastOne(Double(root.rasterizationScale))
        return CGSize(width: Double(pixels.width) / scale, height: Double(pixels.height) / scale)
    }

    private func turn(by step: Int) {
        guard items.indices.contains(index + step) else { return }
        index += step
        load()
    }

    private func load() {
        let item = items[index]
        title.show(item.name)
        count.text = "\(index + 1) / \(items.count)"
        count.visibility = items.count > 1 ? .visible : .collapsed
        revealItem.visibility = item.file == nil ? .collapsed : .visible
        try? AutomationProperties.setName(count, L10n.format("Image %lld of %lld", index + 1, items.count))
        Self.enable(previousButton, index > 0)
        Self.enable(nextButton, index < items.count - 1)
        data = nil
        size = nil
        screenPixels = nil
        zoom = nil
        asked = nil
        fitsWindow = true
        image.source = nil
        image.visibility = .collapsed
        WholeWords.show("", in: note)
        ring.visibility = .visible
        ring.isActive = true
        update()
        loading?.cancel()
        loading = Task { [weak self] in await self?.read(item) }
    }

    private func read(_ item: Item) async {
        let data = await item.load()
        let drawing = if let data { await DrawingPictures.picture(of: data) } else { nil as MermaidDiagram? }
        guard !Task.isCancelled else { return }
        let picture = drawing?.png ?? data
        let bitmap = BitmapImage()
        bitmap.autoPlay = UWP.UISettings().animationsEnabled
        let pixels = picture.flatMap { ImagePixelSize(head: $0) }
        if let pixels { bitmap.decodePixelWidth = Int32(ImageZoom.decodedWidth(of: pixels)) }
        let isRead = if let picture { await PackagedImage.read(picture, into: bitmap) } else { false }
        guard !Task.isCancelled else { return }
        ring.visibility = .collapsed
        ring.isActive = false
        let shown = pixels ?? ImagePixelSize(width: Int(bitmap.pixelWidth), height: Int(bitmap.pixelHeight))
        guard isRead, let data, shown.width > 0, shown.height > 0 else {
            WholeWords.show(L10n.string("The image could not be opened."), in: note)
            QAEventLog.shared.write("image preview: \(QAEventLog.masked(item.name)) not opened")
            return
        }
        let scale = drawing.map { Double(shown.width) / Double($0.size.width) } ?? item.pixelsPerPoint
        self.data = data
        size = size(of: shown, scale: scale)
        screenPixels = scale == nil ? shown : nil
        image.source = bitmap
        image.visibility = .visible
        try? AutomationProperties.setName(image, item.name)
        fit()
        QAEventLog.shared.write("image preview: \(QAEventLog.masked(item.name)), \(shown.width)x\(shown.height)")
    }

    private struct Asked {
        let zoom: Double
        let place: CGPoint?
        let from: Float
    }

    private var drawnZoom: Double { Double(scroller.zoomFactor) * (zoom?.fit ?? 1) }
    private var shownZoom: Double { underWay?.zoom ?? drawnZoom }
    private var underWay: Asked? {
        asked.flatMap { $0.from == scroller.zoomFactor && abs(drawnZoom - $0.zoom) > 0.0001 ? $0 : nil }
    }

    private func ask(for new: Double, in zoom: ImageZoom, at place: CGPoint? = nil) {
        let new = min(max(new, zoom.smallest), zoom.largest)
        let isAsked = try? scroller.changeView(place.map { Double($0.x) }, place.map { Double($0.y) }, Float(new / zoom.fit), true)
        if isAsked == true {
            asked = Asked(zoom: new, place: place, from: scroller.zoomFactor)
        } else if abs((asked?.zoom ?? 0) - new) > 0.0001 {
            asked = nil
        }
    }

    private func fit() {
        guard let size, scroller.actualWidth > 0, scroller.actualHeight > 0 else { return }
        let shown = shownZoom
        let zoom = ImageZoom(picture: size, viewport: CGSize(width: scroller.actualWidth, height: scroller.actualHeight))
        self.zoom = zoom
        image.width = Double(size.width) * zoom.fit
        image.height = Double(size.height) * zoom.fit
        scroller.minZoomFactor = Float(zoom.smallest / zoom.fit)
        scroller.maxZoomFactor = Float(zoom.largest / zoom.fit)
        ask(for: fitsWindow ? zoom.fit : shown, in: zoom)
        update()
    }

    private func step(_ step: ImageZoom.Step, around point: CGPoint? = nil) {
        guard let zoom else { return }
        let old = shownZoom, new = zoom.next(step, from: old)
        let start = underWay?.place ?? CGPoint(x: scroller.horizontalOffset, y: scroller.verticalOffset)
        let place = zoom.offset(from: start, zoom: old, to: new, around: point)
        fitsWindow = zoom.isFit(new)
        ask(for: new, in: zoom, at: place)
        update()
    }

    private func report() {
        guard let zoom else { return }
        if underWay == nil { asked = nil }
        fitsWindow = zoom.isFit(shownZoom)
        update()
    }

    private func update() {
        let has = data != nil
        Self.enable(copyButton, has)
        Self.enable(saveButton, has)
        Self.enable(markUpButton, has)
        zoomBar.opacity = has ? 1 : 0.35
        zoomBar.isHitTestVisible = has
        percent.text = shownZoom.formatted(.percent.precision(.fractionLength(0)))
        let name = fitsWindow ? L10n.string("Actual Size") : WindowsShortcut.imageFit.named(L10n.string("Zoom to Fit"))
        try? AutomationProperties.setName(percentButton, "\(name), \(percent.text)")
        try? ToolTipService.setToolTip(percentButton, name)
    }

    private func copy() {
        guard let data else { return }
        Task { [weak self] in
            let isCopied = await ImageActions.copy(data)
            guard let button = self?.copyButton, let icon = button.content as? FontIcon else { return }
            icon.glyph = isCopied ? ConversationStyle.Glyph.check : "\u{E7BA}"
            try? AutomationProperties.setItemStatus(button, L10n.string(isCopied ? "Copied" : "Copy failed"))
            try? await Task.sleep(for: .seconds(1.5))
            icon.glyph = ConversationStyle.Glyph.copy
            try? AutomationProperties.setItemStatus(button, "")
        }
    }

    private func save() {
        guard let data, !isSaving else { return }
        isSaving = true
        let index = index, name = items[index].name, source = items[index].file
        Task {
            let problem = await ImageActions.save(data, name: name, source: source, over: root)
            isSaving = false
            if problem != nil || index == self.index { WholeWords.show(problem?.localizedDescription ?? "", in: note) }
        }
    }

    private func take(_ command: WindowsShortcut?) -> Bool {
        switch command {
        case .imagePrevious? where items.count > 1: turn(by: -1)
        case .imageNext? where items.count > 1: turn(by: 1)
        case .imageCopy?: copy()
        case .imageZoomIn?: step(.in)
        case .imageZoomOut?: step(.out)
        case .imageFit?: step(.fit)
        default: return false
        }
        return true
    }

    private func followDrag() {
        image.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.scroller), point.properties.isLeftButtonPressed else { return }
            self.drag = (Double(point.position.x) + self.scroller.horizontalOffset, Double(point.position.y) + self.scroller.verticalOffset)
            _ = try? (sender as? UIElement)?.capturePointer(args.pointer)
        }
        image.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let drag = self.drag, let args, let point = try? args.getCurrentPoint(self.scroller) else { return }
            _ = try? self.scroller.changeView(max(0, drag.x - Double(point.position.x)), max(0, drag.y - Double(point.position.y)), nil, true)
        }
        image.pointerReleased.addHandler { [weak self] sender, args in
            self?.drag = nil
            try? (sender as? UIElement)?.releasePointerCapture(args?.pointer)
        }
        image.pointerCaptureLost.addHandler { [weak self] _, _ in self?.drag = nil }
    }
}
