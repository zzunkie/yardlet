import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ImageMarkupDialog {
    private static let shownSide = 2400
    private static let largest = CGSize(width: 880, height: 620)
    private static let around = CGSize(width: 120, height: 270)
    private static let narrowest = 380.0

    private let model: ImageMarkupModel
    private let data: Data
    private let root: XamlRoot
    private let log = QAEventLog.shared
    private let dialog = ContentDialog()
    private let content = StackPanel()
    private let colors = StackPanel()
    private let undo = ComposerParts.iconButton("\u{E7A7}", name: L10n.string("Undo"), foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let board = Grid()
    private let picture = Image()
    private let finished = Grid()
    private let live = Grid()
    private var stroke: (line: Polyline, count: Int)?
    private var start: CGPoint?
    private var scale = 1.0
    private var copy: URL?
    private var isSaving = false
    private var isFinished = false

    static func open(_ file: URL, over root: XamlRoot, done: @escaping @MainActor (URL?) -> Void) {
        guard let place = WindowDialogs.take(.markup, over: root) else { return }
        Task {
            defer { WindowDialogs.leave(place) }
            guard let data = await read(file), let size = await PersonalAgentImagePreparation.uprightSize(data) else { return done(nil) }
            let shown = BitmapImage()
            guard let picture = await PersonalAgentImagePreparation.redraw(data, as: .png, side: shownSide),
                  await PackagedImage.read(picture, into: shown) else { return done(nil) }
            let model = ImageMarkupModel(size: CGSize(width: size.width, height: size.height))
            let editor = ImageMarkupDialog(model, of: data, root: root)
            editor.picture.source = shown
            guard let marks = await editor.show(), !marks.isEmpty else { return }
            QAEventLog.shared.write("markup: \(marks.count) marks, \(editor.copy == nil ? "not saved" : "saved")")
            done(editor.copy)
        }
    }

    @concurrent private nonisolated static func read(_ file: URL) async -> Data? { try? Data(contentsOf: file) }

    private init(_ model: ImageMarkupModel, of data: Data, root: XamlRoot) {
        self.model = model
        self.data = data
        self.root = root
        build()
    }

    private func show() async -> [ImageMark]? {
        let changed = root.changed.addHandler { [weak self] _, _ in self?.fit() }
        log.write("markup: \(Int(model.size.width))x\(Int(model.size.height)) shown")
        let result = try? await dialog.showAsync()?.get()
        changed.dispose()
        picture.source = nil
        return result == .primary || isFinished ? model.marks : nil
    }

    private func save(_ args: ContentDialogButtonClickEventArgs?) {
        guard !model.marks.isEmpty, let waiting = try? args?.getDeferral() else { return }
        saveCopy { try? waiting.complete() }
    }

    private func finish() {
        guard !isSaving else { return }
        isFinished = true
        guard !model.marks.isEmpty else { return hide() }
        saveCopy { [weak self] in self?.hide() }
    }

    private func hide() { try? dialog.hide() }

    private func saveCopy(then: @escaping @MainActor () -> Void) {
        let marks = model.marks
        isSaving = true
        dialog.isPrimaryButtonEnabled = false
        content.isHitTestVisible = false
        Task {
            copy = await ImageMarkPainter.saveCopy(of: data, marks: marks)
            isSaving = false
            then()
        }
    }

    private func build() {
        colors.orientation = .horizontal
        undo.click.addHandler { [weak self] _, _ in self?.undoLast() }
        let bar = Grid()
        bar.columnSpacing = 10
        for (index, part) in [tools(), colors, undo as FrameworkElement].enumerated() {
            let column = ColumnDefinition()
            column.width = GridLength(value: 1, gridUnitType: index == 2 ? .star : .auto)
            bar.columnDefinitions.append(column)
            try? Grid.setColumn(part, Int32(index))
            bar.children.append(part)
        }
        undo.horizontalAlignment = .left
        makeBoard()
        content.spacing = 12
        content.children.append(bar)
        content.children.append(board)
        dialog.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, TaskKeys.command(args.key, in: .images) == .markupUndo else { return }
            self.undoLast()
            args.handled = true
        }
        content.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, args.key == .enter else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown { self?.finish() }
        }
        dialog.primaryButtonClick.addHandler { [weak self] _, args in self?.save(args) }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.isSaving == true { args?.cancel = true }
        }
        dialog.title = L10n.string("Mark Up")
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Done")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: root)
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        drawColors()
        fit()
#if DEBUG
        drawForCheck()
#endif
    }

#if DEBUG
    private func drawForCheck() {
        guard QABackground.isOn, ProcessInfo.processInfo.environment["YARDLET_MARKUP_QA"] == "1" else { return }
        let paths: [(ImageMarkupModel.Tool, ImageMark.Color, [(Double, Double)])] = [
            (.rectangle, .red, [(0.1, 0.1), (0.4, 0.5)]), (.arrow, .blue, [(0.9, 0.1), (0.5, 0.4)]),
            (.pen, .yellow, (0...20).map { (0.1 + 0.04 * Double($0), 0.8 + 0.08 * sin(Double($0))) })
        ]
        for (tool, color, path) in paths {
            model.tool = tool
            model.color = color
            let points = path.map { CGPoint(x: $0.0 * Double(model.size.width), y: $0.1 * Double(model.size.height)) }
            start = points.first
            points.forEach(drag)
            endDrag()
        }
    }
#endif

    private func makeBoard() {
        picture.stretch = .fill
        board.background = SolidColorBrush(UWP.Color(a: 0, r: 255, g: 255, b: 255))
        board.horizontalAlignment = .center
        try? AutomationProperties.setName(board, L10n.string("Image to mark up"))
        let edge = Border()
        edge.borderBrush = WindowsTheme.separator.brush
        edge.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        for part in [picture, finished, live, edge] as [FrameworkElement] {
            part.isHitTestVisible = false
            board.children.append(part)
        }
        board.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.board), point.properties.isLeftButtonPressed else { return }
            let place = self.place(point.position)
            self.start = place
            _ = try? (sender as? UIElement)?.capturePointer(args.pointer)
            self.drag(to: place)
            args.handled = true
        }
        board.pointerMoved.addHandler { [weak self] _, args in
            guard let self, self.start != nil, let args, let point = try? args.getCurrentPoint(self.board) else { return }
            self.drag(to: self.place(point.position))
        }
        board.pointerReleased.addHandler { [weak self] sender, args in
            try? (sender as? UIElement)?.releasePointerCapture(args?.pointer)
            self?.endDrag()
        }
        board.pointerCaptureLost.addHandler { [weak self] _, _ in self?.endDrag() }
    }

    private func place(_ point: Point) -> CGPoint { CGPoint(x: Double(point.x) / scale, y: Double(point.y) / scale) }

    private func drag(to point: CGPoint) {
        guard let start else { return }
        model.drag(from: start, to: point)
        guard let mark = model.drawing else { return }
        if case let .pen(points) = mark.kind, let stroke {
            for point in points.dropFirst(stroke.count) { stroke.line.points.append(shown(point)) }
            self.stroke?.count = points.count
            return
        }
        live.children.clear()
        let line = draw(mark, in: live)
        if case let .pen(points) = mark.kind { stroke = (line, points.count) }
    }

    private func endDrag() {
        guard start != nil else { return }
        start = nil
        stroke = nil
        model.endDrag()
        redraw()
    }

    private func undoLast() {
        guard !isSaving else { return }
        model.undo()
        redraw()
    }

    private func redraw() {
        live.children.clear()
        finished.children.clear()
        for mark in model.marks { draw(mark, in: finished) }
        undo.isEnabled = !model.marks.isEmpty
        undo.opacity = undo.isEnabled ? 1 : 0.4
        try? AutomationProperties.setItemStatus(board, "\(model.marks.count)")
    }

    private func fit() {
        let width = Double(model.size.width), height = Double(model.size.height)
        let room = CGSize(width: min(Self.largest.width, max(Self.narrowest, Double(root.size.width) - Self.around.width)),
                          height: min(Self.largest.height, max(120, Double(root.size.height) - Self.around.height)))
        scale = min(1, room.width / width, room.height / height)
        board.width = width * scale
        board.height = height * scale
        content.width = max(Self.narrowest, width * scale)
        redraw()
    }

    @discardableResult
    private func draw(_ mark: ImageMark, in layer: Grid) -> Polyline {
        let outline = mark.outline, brush = Self.brush(mark.color)
        let line = Polyline()
        line.horizontalAlignment = .left
        line.verticalAlignment = .top
        line.stroke = brush
        line.strokeThickness = mark.lineWidth * scale
        line.strokeStartLineCap = .round
        line.strokeEndLineCap = .round
        line.strokeLineJoin = .round
        for point in outline.isClosed ? outline.line + outline.line.prefix(1) : outline.line { line.points.append(shown(point)) }
        layer.children.append(line)
        guard !outline.head.isEmpty else { return line }
        let head = Polygon()
        head.horizontalAlignment = .left
        head.verticalAlignment = .top
        head.fill = brush
        for point in outline.head { head.points.append(shown(point)) }
        layer.children.append(head)
        return line
    }

    private func shown(_ point: CGPoint) -> Point { Point(x: Float(point.x * scale), y: Float(point.y * scale)) }

    private static func brush(_ color: ImageMark.Color) -> SolidColorBrush {
        let (red, green, blue) = color.components
        func part(_ value: CGFloat) -> UInt8 { UInt8((value * 255).rounded()) }
        return SolidColorBrush(UWP.Color(a: 255, r: part(red), g: part(green), b: part(blue)))
    }

    private func tools() -> FrameworkElement {
        ChoiceSegments.make(
            named: L10n.string("Tool"), options: ImageMarkupModel.Tool.allCases.map { ($0.rawValue, $0.name) },
            glyphs: ImageMarkupModel.Tool.allCases.map(Self.glyph), selected: model.tool.rawValue
        ) { [weak self] value in
            if let tool = ImageMarkupModel.Tool(rawValue: value) { self?.model.tool = tool }
        }
    }

    private static func glyph(_ tool: ImageMarkupModel.Tool) -> String {
        switch tool {
        case .arrow: "\u{F0AF}"
        case .rectangle: "\u{E739}"
        case .pen: "\u{EDC6}"
        }
    }

    private func drawColors(focus name: String? = nil) {
        colors.children.clear()
        for color in ImageMark.Color.allCases {
            let button = swatch(color)
            colors.children.append(button)
            if color.name == name { _ = try? button.focus(.programmatic) }
        }
    }

    private func swatch(_ color: ImageMark.Color) -> Button {
        let isChosen = color == model.color
        let dot = Ellipse()
        dot.width = 16
        dot.height = 16
        dot.fill = Self.brush(color)
        dot.stroke = (isChosen ? WindowsTheme.text : WindowsTheme.separator).brush
        dot.strokeThickness = isChosen ? 2 : 1
        let button = Button()
        ComposerParts.styleFlat(button, radius: 6)
        button.width = 26
        button.height = 26
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.verticalAlignment = .center
        button.content = dot
        try? AutomationProperties.setName(button, color.name)
        try? AutomationProperties.setItemStatus(button, isChosen ? L10n.string("Selected") : "")
        try? ToolTipService.setToolTip(button, color.name)
        button.click.addHandler { [weak self] _, _ in
            self?.model.color = color
            self?.drawColors(focus: color.name)
        }
        return button
    }
}
