import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class BrowserAgentHold {
    let view = Grid()
    var takeControl: @MainActor () -> Void = {}
    private let edge = Grid()
    private let aura = Grid()
    private let frame = Border()
    private let settings = UWP.UISettings()
    private var isBreathing = false
    private var followsWindow = false
    private let pill = Border()
    private let raised = Grid()
    private let shadow = CardShadow(cornerRadius: BrowserAgentHold.pillHeight / 2, fill: WindowsTheme.elevated, look: .pill)
    private let words = ComposerParts.label(L10n.string("The agent is using this tab"), color: WindowsTheme.text)
    private static var pillHeight: Double { TextScale.shared.value.height(34, holding: 12, around: 10) }
    private static let breath: Int64 = 44_000_000
    private var answering: Task<Void, Never>?
    private var take: Button?

    init() {
        view.background = SidebarStyle.clear
        view.visibility = .collapsed
        edge.isHitTestVisible = false
        for part in BrowserAgentGlow.lines() { aura.children.append(part) }
        for part in [aura, frame] as [FrameworkElement] { edge.children.append(part) }
        view.children.append(edge)
        let mark = Border()
        let side = TextScale.shared.value.room(24, holding: 12)
        mark.width = side
        mark.height = side
        mark.cornerRadius = ComposerParts.corners(side / 2)
        mark.background = WindowsTheme.selectedFill.brush
        mark.child = ComposerParts.glyph("\u{E945}", size: 12, color: WindowsTheme.accent)
        let take = ConversationStyle.prominentButton(L10n.string("Take control")) { [weak self] in self?.takeControl() }
        self.take = take
        take.cornerRadius = ComposerParts.corners(12)
        take.verticalAlignment = .center
        try? ToolTipService.setToolTip(take, L10n.string("Use this page yourself. The agent is told you are using it."))
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 8
        row.verticalAlignment = .center
        for part in [mark, words, take] as [UIElement] { row.children.append(part) }
        pill.child = row
        pill.height = Self.pillHeight
        pill.padding = Thickness(left: 4, top: 0, right: 5, bottom: 0)
        pill.cornerRadius = ComposerParts.corners(Self.pillHeight / 2)
        pill.background = WindowsTheme.elevated.brush
        raised.margin = Thickness(left: 12, top: 0, right: 12, bottom: 16)
        raised.horizontalAlignment = .center
        raised.verticalAlignment = .bottom
        raised.scaleTransition = Vector3Transition()
        for part in [shadow.view, pill] as [FrameworkElement] { raised.children.append(part) }
        try? AutomationProperties.setName(view, L10n.string("The agent is using this tab"))
        view.children.append(raised)
        draw(isAnswering: false)
        view.pointerPressed.addHandler { [weak self] _, _ in self?.answer() }
        view.pointerWheelChanged.addHandler { _, args in args?.handled = true }
        view.sizeChanged.addHandler { [weak self] _, args in
            self?.fit(Double(args?.newSize.width ?? 0))
        }
        view.loaded.addHandler { [weak self] _, _ in self?.breathe() }
        view.onLeavingPage { [weak self] in self?.breathe() }
    }

    private func followWindow() {
        guard !followsWindow, let root = view.xamlRoot else { return }
        followsWindow = true
        WindowsSight.shared.follow(self) { [weak self] in self?.breathe() }
        root.changed.addHandler { [weak self] _, _ in self?.breathe() }
    }

    private func breathe() {
        let isHeld = view.visibility == .visible && view.isLoaded
        if isHeld { followWindow() }
        let moves = isHeld && view.xamlRoot?.isHostVisible == true && !WindowsSight.shared.isAway
            && settings.animationsEnabled
        guard moves != isBreathing, let visual = try? ElementCompositionPreview.getElementVisual(aura) else { return }
        isBreathing = moves
        guard moves, let breathing = try? visual.compositor?.createScalarKeyFrameAnimation() else {
            try? visual.stopAnimation("Opacity")
            visual.opacity = 1
            return
        }
        for (place, opacity) in [(0, 1), (0.5, 0.6), (1, 1)] as [(Float, Float)] { try? breathing.insertKeyFrame(place, opacity) }
        breathing.duration = TimeSpan(duration: Self.breath)
        breathing.iterationBehavior = .forever
        try? visual.startAnimation("Opacity", breathing)
    }

    private func fit(_ width: Double) {
        words.visibility = .visible
        if HomeRows.width(raised) > width { words.visibility = .collapsed }
    }

    func show(_ isHeld: Bool) {
        guard isHeld != (view.visibility == .visible) else { return }
        view.visibility = isHeld ? .visible : .collapsed
        if !isHeld { settle() }
        breathe()
    }

    func allowTaking(_ isAllowed: Bool) {
        if let take { ConnectorSetupParts.enable(take, isAllowed) }
    }

    func answer() {
        answering?.cancel()
        draw(isAnswering: true)
        answering = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    private func settle() {
        answering?.cancel()
        answering = nil
        draw(isAnswering: false)
    }

    private func draw(isAnswering: Bool) {
        let accent = WindowsTheme.accent.brush
        frame.borderBrush = accent
        edge.opacity = isAnswering ? 1 : 0.7
        let line: Double = isAnswering ? 4 : 2
        frame.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        pill.borderBrush = accent
        let ring: Double = isAnswering ? 2 : 1
        pill.borderThickness = Thickness(left: ring, top: ring, right: ring, bottom: ring)
        let scale: Float = isAnswering && settings.animationsEnabled ? 1.04 : 1
        raised.centerPoint = Vector3(x: Float(raised.actualWidth / 2), y: Float(raised.actualHeight / 2), z: 0)
        raised.scale = Vector3(x: scale, y: scale, z: 1)
    }
}

@MainActor
final class BrowserAgentSign {
    let view: FrameworkElement
    private let word: TextBlock
    private var tab: BrowserTab?
    private var observer: UUID?
    private var fading: Task<Void, Never>?
    private static let wordedWidth: Double = 420

    init() {
        let help = L10n.string("The agent is using this browser")
        word = ComposerParts.label(L10n.string("Agent"), size: 11.5, color: WindowsTheme.accentText, weight: 600)
        let mark = ComposerParts.glyph("\u{E945}", size: 11, color: WindowsTheme.accent)
        for part in [word, mark] as [FrameworkElement] { part.verticalAlignment = .center }
        try? AutomationProperties.setName(mark, help)
        let row = ConversationStyle.row([mark, word], spacing: 4)
        row.background = SidebarStyle.clear
        row.verticalAlignment = .center
        row.visibility = .collapsed
        try? ToolTipService.setToolTip(row, help)
        view = row
    }

    func show(_ isUsed: Bool) {
        guard isUsed != (view.visibility == .visible) else { return }
        view.visibility = isUsed ? .visible : .collapsed
    }

    func fit(_ width: Double) {
        let shown: Visibility = width < Self.wordedWidth ? .collapsed : .visible
        if word.visibility != shown { word.visibility = shown }
    }

    func follow(_ tab: BrowserTab?) {
        if let observer { self.tab?.removeAgentObserver(observer) }
        fading?.cancel()
        fading = nil
        self.tab = tab
        observer = tab?.addAgentObserver { [weak self] in self?.draw() }
        draw()
    }

    private func draw() {
        let left = tab?.agentDrivingRemaining()
        show(left != nil)
        guard let left, fading == nil else { return }
        fading = Task { [weak self] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled, let self else { return }
            self.fading = nil
            self.draw()
        }
    }
}

@MainActor
private enum BrowserAgentGlow {
    private static let length: Double = 20
    private static let strength = 0.4
    private static var brushes: [EdgeFade.Edge: LinearGradientBrush] = [:]

    static func lines() -> [Border] {
        [EdgeFade.Edge.top, .bottom, .left, .right].map { edge in
            let line = Border()
            switch edge {
            case .top, .bottom:
                line.height = length
                line.verticalAlignment = edge == .top ? .top : .bottom
            case .left, .right:
                line.width = length
                line.horizontalAlignment = edge == .left ? .left : .right
            }
            line.background = brush(edge)
            return line
        }
    }

    private static func brush(_ edge: EdgeFade.Edge) -> LinearGradientBrush {
        if let brush = brushes[edge] { return brush }
        let brush = EdgeFade.gradient(from: edge)
        brushes[edge] = brush
        WindowsTheme.accent.onApply = { repaint() }
        repaint()
        return brush
    }

    private static func repaint() {
        let color = WindowsTheme.accent.color
        for brush in brushes.values {
            brush.gradientStops.getAt(0)?.color = UWP.Color(a: UInt8(strength * 255), r: color.r, g: color.g, b: color.b)
            brush.gradientStops.getAt(1)?.color = UWP.Color(a: 0, r: color.r, g: color.g, b: color.b)
        }
    }
}

@MainActor
final class BrowserAgentPointer {
    let view = Grid()
    private let arrow = Polygon()
    private let ring = Ellipse()
    private let ringPlace = Border()
    private let badge = Border()
    private let words = ComposerParts.label("", size: 11, color: ConversationStyle.prominentForeground, weight: 600)
    private let settings = UWP.UISettings()
    private var spot: (x: Double, y: Double)?
    private var hiding: Task<Void, Never>?
    private static let lingers = Duration.milliseconds(1_600)
    private static let moveSeconds = 0.32
    private static let arrowSize = (width: 16.0, height: 22.0)
    private static let ringSize: Double = 36
    private static let edge: Double = 8

    init() {
        view.isHitTestVisible = false
        view.visibility = .collapsed
        let corners = PointCollection()
        for (x, y) in [(1, 1), (1, 18), (5.5, 14), (8.5, 20.5), (11.5, 19.2), (8.6, 12.8), (14.5, 12.8)] as [(Float, Float)] {
            corners.append(WindowsFoundation.Point(x: x, y: y))
        }
        arrow.points = corners
        arrow.width = Self.arrowSize.width
        arrow.height = Self.arrowSize.height
        arrow.stroke = ComposerParts.white.brush
        arrow.strokeThickness = 1.5
        arrow.strokeLineJoin = .round
        ring.strokeThickness = 2
        ringPlace.width = Self.ringSize
        ringPlace.height = Self.ringSize
        ringPlace.visibility = .collapsed
        ringPlace.child = ring
        badge.child = words
        badge.padding = Thickness(left: 10, top: 2, right: 10, bottom: 3)
        badge.cornerRadius = CornerRadius(topLeft: 9, topRight: 9, bottomRight: 9, bottomLeft: 9)
        for part in [ringPlace, arrow, badge] as [FrameworkElement] {
            part.horizontalAlignment = .left
            part.verticalAlignment = .top
            view.children.append(part)
        }
        for part in [arrow, badge] as [FrameworkElement] {
            let moves = Vector3Transition()
            moves.duration = TimeSpan(duration: Int64(Self.moveSeconds * 10_000_000))
            part.translationTransition = moves
        }
    }

    func show(_ action: BrowserAgentCue.Action, at point: (x: Double, y: Double)?) {
        hiding?.cancel()
        view.visibility = .visible
        try? view.updateLayout()
        let width = view.actualWidth, height = view.actualHeight, before = spot
        if let point { spot = (min(max(0, point.x), max(0, width)), min(max(0, point.y), max(0, height))) }
        words.text = BrowserPanelText.agentCue(action)
        arrow.fill = WindowsTheme.accent.brush
        ring.stroke = WindowsTheme.accent.brush
        badge.background = WindowsTheme.accent.brush
        arrow.visibility = spot == nil ? .collapsed : .visible
        try? badge.measure(WindowsFoundation.Size(width: 400, height: 100))
        let size = (width: Double(badge.desiredSize.width), height: Double(badge.desiredSize.height))
        var place = (x: (width - size.width) / 2, y: 12.0)
        if let spot {
            move(arrow, to: (spot.x - 1, spot.y - 1))
            place = (spot.x + Self.arrowSize.width - 2, spot.y + Self.arrowSize.height - 4)
            if place.x + size.width > width - Self.edge { place.x = spot.x - size.width - 4 }
            if place.y + size.height > height - Self.edge { place.y = spot.y - size.height - 4 }
            if action == .click, point != nil {
                let moved = before.map { $0 != spot } ?? false
                pulse(at: spot, delay: moved && settings.animationsEnabled ? Self.moveSeconds : 0)
            }
        }
        move(badge, to: (max(Self.edge, min(place.x, width - size.width - Self.edge)),
                         max(Self.edge, min(place.y, height - size.height - Self.edge))))
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.lingers)
            guard !Task.isCancelled else { return }
            self?.view.visibility = .collapsed
        }
    }

    func hide() {
        yield()
        spot = nil
    }

    func yield() {
        hiding?.cancel()
        hiding = nil
        view.visibility = .collapsed
        ringPlace.visibility = .collapsed
    }

    private func pulse(at spot: (x: Double, y: Double), delay: Double) {
        guard let visual = try? ElementCompositionPreview.getElementVisual(ring), let compositor = visual.compositor else { return }
        let whole = delay + 0.5, half = Self.ringSize / 2, moves = settings.animationsEnabled
        move(ringPlace, to: (spot.x - half, spot.y - half))
        visual.centerPoint = Vector3(x: Float(half), y: Float(half), z: 0)
        func animate(_ property: String, before: Float, from first: Float, to last: Float) {
            guard let change = try? compositor.createScalarKeyFrameAnimation() else { return }
            if delay > 0 {
                try? change.insertKeyFrame(0, before)
                try? change.insertKeyFrame(Float(delay / whole), before)
            }
            try? change.insertKeyFrame(Float(delay / whole) + (delay > 0 ? 0.001 : 0), first)
            try? change.insertKeyFrame(1, last)
            change.duration = TimeSpan(duration: Int64(whole * 10_000_000))
            try? visual.startAnimation(property, change)
        }
        ringPlace.visibility = .visible
        animate("Opacity", before: 0, from: 0.9, to: 0)
        for property in ["Scale.X", "Scale.Y"] { animate(property, before: 0.3, from: moves ? 0.3 : 1, to: moves ? 1.4 : 1) }
    }

    private func move(_ part: UIElement, to place: (x: Double, y: Double)) {
        part.translation = WindowsFoundation.Vector3(x: Float(place.x), y: Float(place.y), z: 0)
    }
}
