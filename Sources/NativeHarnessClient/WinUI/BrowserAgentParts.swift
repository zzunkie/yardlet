import Foundation
import UWP
import WindowsFoundation
import WinUI

@MainActor
final class BrowserAgentHold {
    let view = Grid()
    var takeControl: @MainActor () -> Void = {}
    private let edge = Border()
    private let pill = Border()
    private let words = ConversationStyle.text(L10n.string("The agent is using this tab"), size: ConversationStyle.calloutSize,
                                               semibold: true)
    private var answering: Task<Void, Never>?

    init() {
        view.background = SidebarStyle.clear
        view.visibility = .collapsed
        edge.isHitTestVisible = false
        view.children.append(edge)
        let mark = Border()
        mark.width = 24
        mark.height = 24
        mark.cornerRadius = CornerRadius(topLeft: 12, topRight: 12, bottomRight: 12, bottomLeft: 12)
        mark.background = WindowsTheme.selectedFill.brush
        mark.child = ComposerParts.glyph("\u{E945}", size: 12, color: WindowsTheme.accent)
        words.verticalAlignment = .center
        words.textWrapping = .noWrap
        let take = ConversationStyle.prominentButton(L10n.string("Take control")) { [weak self] in self?.takeControl() }
        try? ToolTipService.setToolTip(take, L10n.string("Use this page yourself. The agent is told you are using it."))
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 8
        for part in [mark, words, take] as [UIElement] { row.children.append(part) }
        pill.child = row
        pill.padding = Thickness(left: 5, top: 5, right: 7, bottom: 5)
        pill.margin = Thickness(left: 12, top: 0, right: 12, bottom: 16)
        pill.cornerRadius = CornerRadius(topLeft: 19, topRight: 19, bottomRight: 19, bottomLeft: 19)
        pill.background = WindowsTheme.elevated.brush
        pill.horizontalAlignment = .center
        pill.verticalAlignment = .bottom
        try? AutomationProperties.setName(view, L10n.string("The agent is using this tab"))
        view.children.append(pill)
        draw(isAnswering: false)
        view.pointerPressed.addHandler { [weak self] _, args in
            args?.handled = true
            self?.answer()
        }
        view.pointerWheelChanged.addHandler { _, args in args?.handled = true }
        view.sizeChanged.addHandler { [weak self] _, args in
            self?.words.visibility = Double(args?.newSize.width ?? 0) < 330 ? .collapsed : .visible
        }
    }

    func show(_ isHeld: Bool) {
        guard isHeld != (view.visibility == .visible) else { return }
        view.visibility = isHeld ? .visible : .collapsed
        if !isHeld { settle() }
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
        edge.borderBrush = accent
        edge.opacity = isAnswering ? 1 : 0.7
        let line: Double = isAnswering ? 4 : 2
        edge.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        pill.borderBrush = accent
        let ring: Double = isAnswering ? 2 : 1
        pill.borderThickness = Thickness(left: ring, top: ring, right: ring, bottom: ring)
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
final class BrowserAgentPointer {
    let view = Grid()
    private let dot = Ellipse()
    private let badge = Border()
    private let words = ComposerParts.label("", size: 11, color: ConversationStyle.prominentForeground, weight: 600)
    private var spot: (x: Double, y: Double)?
    private var hiding: Task<Void, Never>?
    private static let lingers = Duration.milliseconds(1_600)
    private static let size: Double = 16

    init() {
        view.isHitTestVisible = false
        view.visibility = .collapsed
        dot.width = Self.size
        dot.height = Self.size
        dot.strokeThickness = 2
        badge.child = words
        badge.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
        badge.cornerRadius = CornerRadius(topLeft: 9, topRight: 9, bottomRight: 9, bottomLeft: 9)
        for part in [dot, badge] as [FrameworkElement] {
            part.horizontalAlignment = .left
            part.verticalAlignment = .top
            let moves = Vector3Transition()
            moves.duration = TimeSpan(duration: 3_200_000)
            part.translationTransition = moves
            view.children.append(part)
        }
    }

    func show(_ action: BrowserAgentCue.Action, at point: (x: Double, y: Double)?) {
        hiding?.cancel()
        let width = view.actualWidth, height = view.actualHeight
        if let point { spot = (min(max(0, point.x), max(0, width)), min(max(0, point.y), max(0, height))) }
        words.text = BrowserPanelText.agentCue(action)
        dot.fill = WindowsTheme.accent.brush
        dot.stroke = ConversationStyle.prominentForeground.brush
        badge.background = WindowsTheme.accent.brush
        dot.visibility = spot == nil ? .collapsed : .visible
        view.visibility = .visible
        try? badge.measure(WindowsFoundation.Size(width: 400, height: 100))
        let size = (width: Double(badge.desiredSize.width), height: Double(badge.desiredSize.height))
        if let spot {
            move(dot, to: (spot.x - Self.size / 2, spot.y - Self.size / 2))
            let left = spot.x + Self.size, top = spot.y + Self.size
            move(badge, to: (left + size.width <= width ? left : max(0, spot.x - Self.size - size.width),
                             top + size.height <= height ? top : max(0, spot.y - Self.size - size.height)))
        } else {
            move(badge, to: (12, 12))
        }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.lingers)
            guard !Task.isCancelled else { return }
            self?.view.visibility = .collapsed
        }
    }

    func hide() {
        hiding?.cancel()
        hiding = nil
        spot = nil
        view.visibility = .collapsed
    }

    func yield() {
        hiding?.cancel()
        hiding = nil
        view.visibility = .collapsed
    }

    private func move(_ part: UIElement, to place: (x: Double, y: Double)) {
        part.translation = WindowsFoundation.Vector3(x: Float(place.x), y: Float(place.y), z: 0)
    }
}
