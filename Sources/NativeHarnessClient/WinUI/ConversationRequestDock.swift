import WinUI

@MainActor
final class ConversationRequestDock {
    let view = Grid()
    private let frame = Border()
    private let look = RequestLook.current
    private let shadow: CardShadow
    private static let step: Double = 8
    private let scroll = ScrollViewer()
    private let slot = StackPanel()
    private let outline = Border()
    private let edges = [Border(), Border()]
    private var edgeCount = 0
    private var front: RequestCard?
    private var previousScrollEnd: Double?
    private var layoutCheckPending = false
    private(set) var hasKeyboard = false
    var onLoseKeyboard: @MainActor () -> Void = {}

    init() {
        shadow = CardShadow(cornerRadius: look.radius, fill: look.fill, look: look.shadow, isSingle: look.isDesign)
        view.visibility = .collapsed
        WindowsTheme.conversationColumn(view, bottom: 8)
        for (index, edge) in edges.enumerated().reversed() {
            edge.height = 40
            edge.verticalAlignment = .top
            edge.cornerRadius = ConversationStyle.corners(12)
            edge.background = WindowsTheme.requestPanelFill.brush
            edge.borderBrush = WindowsTheme.strongSeparator.brush
            edge.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            edge.opacity = 1 - Double(index + 1) * 0.25
            edge.isHitTestVisible = false
            view.children.append(edge)
        }
        scroll.horizontalScrollBarVisibility = .disabled
        scroll.verticalScrollBarVisibility = .auto
        scroll.horizontalContentAlignment = .stretch
        scroll.content = slot
        frame.cornerRadius = ConversationStyle.corners(look.radius)
        let clipped = Grid()
        frame.child = clipped
        clipped.children.append(scroll)
        outline.cornerRadius = ConversationStyle.corners(look.radius)
        outline.borderBrush = WindowsTheme.strongSeparator.brush
        outline.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        outline.isHitTestVisible = false
        outline.visibility = .collapsed
        clipped.children.append(outline)
        view.children.append(shadow.view)
        view.children.append(frame)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.positionEdges() }
        scroll.sizeChanged.addHandler { [weak self] _, _ in self?.scheduleLayoutCheck() }
        slot.sizeChanged.addHandler { [weak self] _, _ in self?.scheduleLayoutCheck() }
        slot.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        slot.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
    }

    func fit(height: Double) {
        view.maxHeight = max(0, height * 0.6 - view.margin.bottom)
    }

    func show(_ card: RequestCard?, count: Int) {
        let nextCount = min(look.edgesBehind, max(0, count - 1))
        if edgeCount != nextCount || front == nil && card != nil {
            edgeCount = nextCount
            positionEdges()
        }
        card?.waitingBehind = max(0, count - 1)
        guard front !== card else { return }
        front = card
        if hasKeyboard { onLoseKeyboard() }
        slot.children.clear()
        previousScrollEnd = nil
        view.visibility = card == nil ? .collapsed : .visible
        if let card {
            card.place(in: slot)
            scheduleLayoutCheck()
        }
    }

    private func positionEdges() {
        for (index, edge) in edges.enumerated() {
            let depth = index + 1
            edge.visibility = depth <= edgeCount ? .visible : .collapsed
            let inset = view.actualWidth * 0.015 * Double(depth)
            edge.margin = Thickness(left: inset, top: Double(max(0, edgeCount - depth)) * Self.step,
                                    right: inset, bottom: 0)
        }
        frame.margin = Thickness(left: 0, top: Double(edgeCount) * Self.step, right: 0, bottom: 0)
        shadow.view.margin = frame.margin
    }

    private func scheduleLayoutCheck() {
        guard front != nil, !layoutCheckPending else { return }
        layoutCheckPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.layoutCheckPending = false }
            guard self.front != nil else { return }
            try? self.scroll.updateLayout()
            guard self.scroll.viewportHeight > 0, self.slot.actualHeight > 0 else { return }
            let end = self.scroll.scrollableHeight
            self.outline.visibility = end > 0 ? .visible : .collapsed
            guard end != self.previousScrollEnd else { return }
            let readsPlan = self.front?.planPreview?.isWhole == true
            let followedEnd = !readsPlan && (self.previousScrollEnd.map { self.scroll.verticalOffset >= $0 - 1 } ?? true)
            self.previousScrollEnd = end
            if followedEnd { _ = try? self.scroll.changeView(nil, end, nil, true) }
        }
    }
}
