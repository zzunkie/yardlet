import Foundation
import UWP
import WindowsFoundation
import WinUI

@MainActor
final class TaskDrag {
    enum Place: Equatable {
        case window(WindowDropTarget)
        case nest(under: UUID?, row: UUID, TaskNesting.Drop)
        case project(Project)
        case newProject
        case split(UUID)
        case combine(UUID)
        case railCard(SessionRailCardKind)
        case mail(WindowsMailDrop)
    }

    struct Spot: Equatable {
        enum Shape: Equatable {
            case area(radius: Double)
            case row
            case line
            case refused(radius: Double)
        }

        let place: Place
        let frame: CGRect
        let shape: Shape
    }

    struct Start {
        let subject: WindowDragSubject?
        let preview: WindowDragPreview
        var inside: Inside?
    }

    struct Inside {
        let spot: @MainActor (CGPoint, UIElement) -> Spot?
        let drop: @MainActor (Place) -> Void
        var scroll: (@MainActor (CGPoint, UIElement, Double) -> Bool)?
        var ended: @MainActor () -> Void = {}
    }

    struct Handle {
        let button: ButtonBase
        let holder: @MainActor () -> UIElement?
    }

    struct Targets {
        var geometry: @MainActor () -> WindowDropGeometry = { WindowDropGeometry() }
        var sidebar: @MainActor (_ task: UUID, _ point: CGPoint) -> Spot? = { _, _ in nil }
        var carried: @MainActor (_ task: UUID?) -> Void = { _ in }
        var scroll: @MainActor (_ point: CGPoint, _ seconds: Double) -> Bool = { _, _ in false }
        var drop: @MainActor (WindowDragSubject, Place, WindowDropGeometry) -> Void = { _, _, _ in }
        var showsSidebar: @MainActor () -> Bool = { true }
        var holds: @MainActor (_ task: UUID) -> Bool = { _ in true }
    }

    struct MainWindowDoor {
        let drag: TaskDrag
        let handle: UInt64
        let takesDrops: @MainActor () -> Bool
    }

    private struct Made {
        weak var drag: TaskDrag?
    }

    private static var made: [Made] = []

    static func inWindow(of element: UIElement) -> TaskDrag? {
        guard let window = TaskKeys.window(of: element) else { return nil }
        return made.lazy.compactMap(\.drag).first { TaskKeys.window(of: $0.root) == window }
    }

    private enum Sight {
        case own
        case other(TaskDrag, CGPoint)
        case nothing
    }

    struct PanelStrip {
        let tabs: @MainActor (UIElement) -> WindowDropGeometry.Strip?
        let move: @MainActor (_ tab: String, _ before: String?) -> Void
        let close: @MainActor (_ tab: String) -> Void
    }

    var targets = Targets()
    private var panelStrips: [UUID: PanelStrip] = [:]
    var onStart: @MainActor () -> Void = {}
    var mainWindows: @MainActor () -> [MainWindowDoor] = { [] }
    private(set) var isDragging = false
    private var sight = Sight.own
    private weak var visitor: TaskDrag?
    let root: Grid
    let log: QAEventLog
    private let layer: TaskDragLayer
    private var press: (start: Start, at: CGPoint, source: UIElement, offer: Int)?
    private var isCapturing = false
    private var offered = 0
    private var spot: Spot?
    private var held: (start: Start, at: CGPoint)?
    private var scrolling: Task<Void, Never>?
    private var inside: Inside?
    private var onStopped: @MainActor () -> Void = {}
    private static let slop: Double = 6
    private static let apart = 0
    private static let scrollPause = 0.016
#if DEBUG
    private var offers: [(view: FrameworkElement, start: @MainActor () -> Start?)] = []
    private var aim: (window: MainWindowDoor, point: CGPoint)?
    private let checkFile = QABackground.isOn ? ProcessInfo.processInfo.environment["YARDLET_DRAG_QA"] : nil
#endif

    init(root: Grid, log: QAEventLog) {
        self.root = root
        self.log = log
        layer = TaskDragLayer(root: root)
        Self.made.removeAll { $0.drag == nil }
        Self.made.append(Made(drag: self))
        root.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, self.isDragging, let args, args.key == .escape else { return }
            args.handled = true
            self.stop()
        }
        root.pointerMoved.addHandler { [weak self] _, args in self?.movedApart(args) }
        root.pointerReleased.addHandler { [weak self] _, args in
            guard let self, self.isDragging, self.press != nil else { return }
            self.released(args)
        }
        root.pointerCaptureLost.addHandler { [weak self] _, args in
            guard let self, self.isDragging else { return }
            self.lost(args)
        }
#if DEBUG
        followCheck()
#endif
    }

    func add(_ strip: PanelStrip, of owner: UUID) {
        panelStrips[owner] = strip
    }

    private var geometry: WindowDropGeometry {
        var geometry = targets.geometry()
        geometry.panelStrips = panelStrips.compactMapValues { $0.tabs(root) }
        return geometry
    }

    func offer(on element: FrameworkElement, within item: UIElement? = nil, handle: Handle? = nil,
               start: @escaping @MainActor () -> Start?) {
        offered += 1
        let offer = offered
        if let handle {
            let holder = handle.holder
            handle.button.pointerMoved.addHandler { [weak self] sender, args in
                guard let self, self.press?.offer != offer, Self.isPressed(sender as? ButtonBase) else { return }
                self.pressed(holder(), args, offer, start)
            }
        }
        element.pointerPressed.addHandler { [weak self] sender, args in
            self?.pressed(sender as? UIElement, args, offer, start)
        }
        element.pointerReleased.addHandler { [weak self] _, args in self?.released(args) }
        element.pointerCaptureLost.addHandler { [weak self] _, args in self?.lost(args) }
        for part in [element, item].compactMap(\.self) {
            part.pointerMoved.addHandler { [weak self] _, args in self?.moved(args, offer) }
        }
        record(element, start)
    }

    func record(_ view: FrameworkElement, _ start: @escaping @MainActor () -> Start?) {
#if DEBUG
        if checkFile != nil { offers.append((view, start)) }
#endif
    }

    func place(of args: PointerRoutedEventArgs) -> CGPoint? {
        (try? args.getCurrentPoint(root)).map { Self.place($0.position) }
    }

    func begin(_ start: Start, at point: CGPoint, stopped: @escaping @MainActor () -> Void = {}) {
        isDragging = true
        inside = start.inside
        onStopped = stopped
        log.write("task drag: \(QAEventLog.masked(start.preview.title))")
        onStart()
        if case let .listedTask(task) = start.subject { targets.carried(task) }
        move(start, to: point)
    }

    func move(_ start: Start, to point: CGPoint) {
        guard isDragging else { return }
        if case let .listedTask(task) = start.subject, !targets.holds(task) { return stop() }
        show(start, at: point)
        if start.inside?.scroll == nil { guard case .listedTask = start.subject else { return } }
        held = (start, point)
        guard scrolling == nil, scroll(at: point, Self.scrollPause) else { return }
        log.write("task drag: the sidebar scrolls")
        scrolling = Task { [weak self] in
            var before = ContinuousClock.now, isScrolling = true
            while isScrolling {
                try? await Task.sleep(for: .seconds(Self.scrollPause))
                guard !Task.isCancelled, let self, self.isDragging, let held = self.held else { return }
                self.show(held.start, at: held.at)
                let now = ContinuousClock.now
                isScrolling = self.scroll(at: held.at, min((now - before) / .seconds(1), 0.05))
                before = now
            }
            self?.scrolling = nil
        }
    }

    private func show(_ start: Start, at point: CGPoint) {
        let before = other
        look(from: point, start)
        let next: Spot?
        switch sight {
        case .own:
            next = start.inside.map { $0.spot(point, root) } ?? start.subject.flatMap { spot(for: $0, at: point, in: geometry) }
        case let .other(drag, there): next = start.subject.flatMap { drag.spot(for: $0, at: there, in: drag.geometry) }
        case .nothing: next = nil
        }
        if next?.place != spot?.place || other !== before {
            log.write("task drag over: \(Self.words(next?.place))\(other == nil ? "" : Self.elsewhere)")
        }
        spot = next
        guard case let .other(drag, there) = sight else { return layer.show(start.preview, at: point, over: next) }
        layer.hide()
        drag.layer.show(start.preview, at: there, over: next)
    }

    private static let elsewhere = ", in another window"

    private var other: TaskDrag? {
        if case let .other(drag, _) = sight { drag } else { nil }
    }

    private func look(from point: CGPoint, _ start: Start) {
        let next = seen(from: point, start)
        if case let .other(drag, _) = next, drag === other { return sight = next }
        leaveOther()
        sight = next
        guard let other, let task = start.subject?.task else { return }
        other.visitor = self
        other.targets.carried(task)
    }

    private func leaveOther() {
        let left = other
        sight = .own
        guard let left else { return }
        left.visitor = nil
        left.layer.hide()
        left.targets.carried(nil)
    }

    private func seen(from point: CGPoint, _ start: Start) -> Sight {
        guard case .listedTask = start.subject else { return .own }
#if DEBUG
        if let aim { return aim.window.takesDrops() ? .other(aim.window.drag, aim.point) : .nothing }
#endif
        guard !QABackground.isOn else { return .own }
        let windows = mainWindows()
        guard windows.count > 1, let own = windows.first(where: { $0.drag === self }),
              let space = PointerPlace.space(of: root) else { return .own }
        let others = windows.filter { $0.drag !== self }.compactMap { window in
            PointerPlace.space(of: window.drag.root).map { WindowsDropWindows.Window(handle: window.handle, space: $0) }
        }
        switch WindowsSight.dropPlace(at: space.onScreen(point), own: own.handle, others: others) {
        case .own: return .own
        case .nothing: return .nothing
        case let .other(handle, there):
            guard let window = windows.first(where: { $0.handle == handle }), window.takesDrops() else { return .nothing }
            return .other(window.drag, there)
        }
    }

    private func scroll(at point: CGPoint, _ seconds: Double) -> Bool {
        if let scroll = inside?.scroll { return scroll(point, root, seconds) }
        return switch sight {
        case .own: targets.scroll(point, seconds)
        case let .other(drag, there): drag.targets.showsSidebar() && drag.targets.scroll(there, seconds)
        case .nothing: false
        }
    }

    func close() {
        visitor?.stop()
        stop()
    }

    @discardableResult
    func end(_ start: Start) -> Bool {
        guard isDragging else { return true }
        let place = spot?.place, other = other
        cancel()
        guard let place else {
            log.write("task drag: dropped nowhere")
            return false
        }
        take(start, on: place, of: other)
        return true
    }

    private func take(_ start: Start, on place: Place, of other: TaskDrag?) {
        log.write("task drag: dropped on \(Self.words(place))\(other == nil ? "" : Self.elsewhere)")
        if let other, let subject = start.subject { return other.targets.drop(subject, place, other.geometry) }
        if let inside = start.inside { return inside.drop(place) }
        guard let subject = start.subject else { return }
        let geometry = geometry
        if case let .panelTab(owner, tab) = subject {
            if case let .window(.panelTabs(_, index)) = place {
                panelStrips[owner]?.move(tab, geometry.panelStrips[owner]?.id(before: index) as? String)
                return
            }
            panelStrips[owner]?.close(tab)
        }
        targets.drop(subject, place, geometry)
    }

    func cancel() {
        let source = press?.source, wasDragging = isDragging, inside = inside
        self.inside = nil
        press = nil
        isDragging = false
        onStopped = {}
        spot = nil
        held = nil
        scrolling?.cancel()
        scrolling = nil
        leaveOther()
        layer.hide()
        guard wasDragging else { return }
        inside?.ended()
        targets.carried(nil)
        try? source?.releasePointerCaptures()
    }

    func stop() {
        let stopped = onStopped
        cancel()
        stopped()
    }

    private static func hasPointer(_ element: UIElement) -> Bool { (element.pointerCaptures?.size ?? 0) > 0 }

    private static func isPressed(_ button: ButtonBase?) -> Bool { button.map { $0.isPressed || hasPointer($0) } ?? false }

    static func titleStrip(_ header: FrameworkElement, in root: UIElement) -> WindowDropGeometry.Strip? {
        frame(of: header, in: root).map { .init(frame: $0, tabs: []) }
    }

    static func frame(of element: FrameworkElement, in root: UIElement) -> CGRect? {
        guard element.actualWidth > 0, element.actualHeight > 0,
              let corner = try? element.transformToVisual(root)?.transformPoint(Point(x: 0, y: 0)) else { return nil }
        return CGRect(x: Double(corner.x), y: Double(corner.y), width: element.actualWidth, height: element.actualHeight)
    }

    private func pressed(_ source: UIElement?, _ args: PointerRoutedEventArgs?, _ offer: Int, _ start: @MainActor () -> Start?) {
        press = nil
        guard !isDragging, let source, let args, args.pointer?.pointerDeviceType != .touch, !TaskKeys.isControlDown,
              let point = try? args.getCurrentPoint(root), point.properties.isLeftButtonPressed, let start = start() else { return }
        press = (start, Self.place(point.position), source, offer)
    }

    private func moved(_ args: PointerRoutedEventArgs?, _ offer: Int) {
        guard let press, press.offer == offer, let args, let point = try? args.getCurrentPoint(root) else { return }
        guard point.properties.isLeftButtonPressed else { return cancel() }
        let place = Self.place(point.position)
        if !isDragging {
            guard hypot(place.x - press.at.x, place.y - press.at.y) > Self.slop else { return }
            guard capture(on: press.source, args) else {
                self.press = nil
                return
            }
            begin(press.start, at: place)
        } else {
            move(press.start, to: place)
        }
        args.handled = true
    }

    private func movedApart(_ args: PointerRoutedEventArgs?) {
        guard isDragging, let press, let args, let point = try? args.getCurrentPoint(root) else { return }
        guard point.properties.isLeftButtonPressed else { return cancel() }
        if !Self.hasPointer(press.source) { _ = takeOver(args) }
        move(press.start, to: Self.place(point.position))
        args.handled = true
    }

    private func lost(_ args: PointerRoutedEventArgs?) {
        guard !isCapturing, let press else { return }
        guard isDragging else { return self.press = nil }
        guard !Self.hasPointer(press.source), press.offer == Self.apart || !takeOver(args) else { return }
        cancel()
    }

    private func takeOver(_ args: PointerRoutedEventArgs?) -> Bool {
        guard let press, let args, (try? args.getCurrentPoint(root))?.properties.isLeftButtonPressed == true,
              capture(on: root, args) else { return false }
        self.press = (press.start, press.at, root, Self.apart)
        return true
    }

    private func capture(on element: UIElement, _ args: PointerRoutedEventArgs) -> Bool {
        isCapturing = true
        defer { isCapturing = false }
        return (try? element.capturePointer(args.pointer)) == true
    }

    private func released(_ args: PointerRoutedEventArgs?) {
        guard let press, isDragging else {
            self.press = nil
            return
        }
        if let args, let point = try? args.getCurrentPoint(root) {
            move(press.start, to: Self.place(point.position))
        }
        args?.handled = true
        end(press.start)
    }

    private func spot(for subject: WindowDragSubject, at point: CGPoint, in geometry: WindowDropGeometry) -> Spot? {
        if case let .listedTask(task) = subject, targets.showsSidebar(), let spot = targets.sidebar(task, point) { return spot }
        guard let target = geometry.target(for: subject, at: point) else { return nil }
        switch target {
        case let .windowTabs(index):
            return geometry.windowTabs.map { strip in
                strip.tabs.isEmpty
                    ? Spot(place: .window(target), frame: strip.frame.insetBy(dx: 4, dy: 4), shape: .area(radius: 6))
                    : Spot(place: .window(target), frame: Self.line(before: index, in: strip), shape: .line)
            }
        case let .pane(id, edge):
            guard let pane = geometry.panes.first(where: { $0.paneID == id }) else { return nil }
            return Spot(place: .window(target), frame: Self.half(of: pane.frame, at: edge).insetBy(dx: 4, dy: 4),
                        shape: .area(radius: 6))
        case let .swapPane(id):
            guard let pane = geometry.panes.first(where: { $0.paneID == id }) else { return nil }
            return Spot(place: .window(target), frame: pane.frame.insetBy(dx: 4, dy: 4), shape: .area(radius: 6))
        case let .panelTabs(owner, index):
            return geometry.panelStrips[owner].map {
                Spot(place: .window(target), frame: Self.line(before: index, in: $0), shape: .line)
            }
        }
    }

    static func line(before index: Int, in strip: WindowDropGeometry.Strip) -> CGRect {
        let next = strip.tabs.indices.contains(index) ? strip.tabs[index] : nil
        let x = next?.minX ?? strip.tabs.last?.maxX ?? strip.frame.minX
        return CGRect(x: x - 1.25, y: (strip.tabs.first ?? strip.frame).midY - 11, width: 2.5, height: 22)
    }

    static func half(of frame: CGRect, at edge: SplitDirection) -> CGRect {
        let width = frame.width / 2, height = frame.height / 2
        return switch edge {
        case .left: CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
        case .right: CGRect(x: frame.midX, y: frame.minY, width: width, height: frame.height)
        case .up: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
        case .down: CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: height)
        }
    }

    private static func place(_ point: Point) -> CGPoint { CGPoint(x: Double(point.x), y: Double(point.y)) }

    private static func words(_ place: Place?) -> String {
        switch place {
        case let .window(.windowTabs(index)): "tab \(index)"
        case let .window(.pane(_, edge)): "a pane's \(edge.rawValue) half"
        case .window(.swapPane): "a pane's middle"
        case let .window(.panelTabs(_, index)): "the side panel's tab \(index)"
        case let .nest(parent, _, drop): parent == nil ? "the top level (\(drop))" : "a row (\(drop))"
        case let .project(project): "project \(QAEventLog.masked(project.name))"
        case .newProject: "a new project"
        case .split: "a split view's row"
        case .combine: "a task's row"
        case let .railCard(kind): "the card \(kind.rawValue)"
        case let .mail(drop): drop.logWords
        case nil: "nothing"
        }
    }
}

#if DEBUG
extension TaskDrag {
    private func followCheck() {
        guard let checkFile else { return }
        let lines = {
            (try? String(contentsOfFile: checkFile, encoding: .utf8))?.split(whereSeparator: \.isNewline).map(String.init) ?? []
        }
        var done = lines().count
        Task { [weak self] in
            while let self {
                let all = lines()
                for line in all.dropFirst(done) { await self.act(line) }
                done = max(done, all.count)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func act(_ line: String) async {
        let words = line.split(separator: " "), numbers = words.prefix(4).compactMap { Double($0) }
        guard numbers.count == 4, words.count > 4 else { return log.write("task drag check: no \(line)") }
        let end = words[4], places = words.dropFirst(5).compactMap { Int($0) }, windows = mainWindows()
        func window(_ place: Int) -> MainWindowDoor? { windows.indices.contains(place - 1) ? windows[place - 1] : nil }
        if places.count > 1, window(places[1])?.drag !== self { return }
        let goal = places.first.flatMap(window)
        if !places.isEmpty, goal == nil { return log.write("task drag check: no window \(places[0])") }
        defer { aim = nil }
        func place(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * root.actualWidth, y: y * root.actualHeight) }
        let from = place(numbers[0], numbers[1]), to = place(numbers[2], numbers[3])
        guard let start = offers.last(where: { Self.frame(of: $0.view, in: root)?.contains(from) == true })?.start() else {
            return log.write("task drag check: nothing to drag there")
        }
        begin(start, at: from)
        for step in 1...6 {
            let part = Double(step) / 6
            if let goal, goal.drag !== self {
                let there = goal.drag.root
                aim = (goal, CGPoint(x: numbers[2] * part * there.actualWidth, y: numbers[3] * part * there.actualHeight))
            }
            move(start, to: CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard end != "hold" else {
            try? await Task.sleep(for: .seconds(4))
            return cancel()
        }
        if end == "drop" { self.end(start) } else { cancel() }
    }
}
#endif

@MainActor
final class TaskDragLayer {
    private let root: Grid
    private let view = Grid()
    private let mark = Border()
    private let chip = Border()
    private let content = StackPanel()
    private var shown: WindowDragPreview?
    private var drawnSpot: TaskDrag.Spot?

    init(root: Grid) {
        self.root = root
        view.isHitTestVisible = false
        for part in [mark, chip] {
            part.horizontalAlignment = .left
            part.verticalAlignment = .top
            view.children.append(part)
        }
        chip.minHeight = 28
        chip.maxWidth = 260
        chip.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        chip.cornerRadius = ConversationStyle.corners(7)
        chip.background = WindowsTheme.elevated.brush
        chip.borderBrush = WindowsTheme.separator.brush
        chip.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        content.orientation = .horizontal
        content.spacing = 7
        chip.child = content
        mark.visibility = .collapsed
    }

    func show(_ preview: WindowDragPreview, at point: CGPoint, over spot: TaskDrag.Spot?) {
        if shown == nil {
            try? Grid.setColumnSpan(view, max(1, Int32(root.columnDefinitions.size)))
            try? Grid.setRowSpan(view, max(1, Int32(root.rowDefinitions.size)))
            root.children.append(view)
        }
        if shown != preview { fill(preview) }
        chip.margin = Thickness(left: point.x + 12, top: point.y + 8, right: 0, bottom: 0)
        guard spot != drawnSpot else { return }
        drawnSpot = spot
        guard let spot else { return mark.visibility = .collapsed }
        draw(spot)
    }

    func hide() {
        guard shown != nil else { return }
        shown = nil
        drawnSpot = nil
        mark.visibility = .collapsed
        var index: UInt32 = 0
        if root.children.indexOf(view, &index) { root.children.removeAt(index) }
    }

    private func fill(_ preview: WindowDragPreview) {
        shown = preview
        content.children.clear()
        if let icon = preview.harness.flatMap({ HarnessIcon.element(for: $0, size: 14) }) {
            icon.verticalAlignment = .center
            content.children.append(icon)
        } else if preview.systemName == MailNextDrag.sign {
            content.children.append(SidebarStyle.glyph(MailParts.Glyph.mail, size: 13))
        }
        let title = SidebarStyle.label(preview.title, size: 12.5, color: WindowsTheme.text)
        title.maxWidth = 216
        content.children.append(title)
    }

    private func draw(_ spot: TaskDrag.Spot) {
        mark.visibility = .visible
        mark.margin = Thickness(left: spot.frame.minX, top: spot.frame.minY, right: 0, bottom: 0)
        mark.width = spot.frame.width
        mark.height = spot.frame.height
        let outline: Double, radius: Double
        switch spot.shape {
        case let .area(corners):
            (outline, radius) = (1.5, corners)
            mark.background = WindowsTheme.dropFill.brush
        case .row:
            (outline, radius) = (0, SidebarStyle.rowCornerRadius)
            mark.background = WindowsTheme.selectedFill.brush
        case .line:
            (outline, radius) = (0, 1.25)
            mark.background = WindowsTheme.accent.brush
        case let .refused(corners):
            (outline, radius) = (1.5, corners)
            mark.background = SidebarStyle.clear
        }
        if case .refused = spot.shape {
            mark.borderBrush = WindowsTheme.bad.brush
        } else {
            mark.borderBrush = WindowsTheme.dropBorder.brush
        }
        mark.borderThickness = Thickness(left: outline, top: outline, right: outline, bottom: outline)
        mark.cornerRadius = ConversationStyle.corners(radius)
    }
}
