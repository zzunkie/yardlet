import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class RailFrame {
    struct State: Equatable {
        var taskID: UUID?
        var isOnScreen = false
    }

    let view = Grid()
    var onState: @MainActor () -> Void = {}
    var isPanelOpen: @MainActor () -> Bool = { false }
    var onToggle: @MainActor () -> Void = {}
    var onPlace: @MainActor () -> Void = {}
    private(set) var state = State()

    private enum Place { case hidden, beside, raised }

    private static let shownKey = "Yardlet.sessionRailShown"
    private static let raisedInset: Double = 8
    private let window: SessionRailWindowState
    private let workspaces: TaskWorkspaceStore
    private let pane: RailPane
    private let feed: RailFeed
    private let log: QAEventLog
    private let column = ColumnDefinition()
    private let besideSlot = Border()
    private let raisedLayer = Grid()
    private let raisedSlot = Border()
    private var taskID: UUID?
    private var place = Place.hidden
    private var isPaused = false

    init(conversation: UIElement, pane: RailPane, feed: RailFeed, workspaces: TaskWorkspaceStore, log: QAEventLog) {
        self.pane = pane
        self.feed = feed
        self.log = log
        self.workspaces = workspaces
        window = SessionRailWindowState(defaultShown: UserDefaults.yardlet.object(forKey: Self.shownKey) as? Bool ?? true,
                                        workspaces: workspaces)
        SidebarStyle.columns(view, [SidebarStyle.star])
        column.width = SidebarStyle.pixels(0)
        view.columnDefinitions.append(column)
        view.children.append(conversation)
        try? Grid.setColumn(besideSlot, 1)
        view.children.append(besideSlot)
        makeRaisedLayer()
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, self.place == .raised else { return }
            args.handled = true
            self.dismiss()
        }
    }

    var toggleTitle: String { window.toggleTitle(for: taskID) }
    var isWanted: Bool { taskID.map(window.isShown) ?? false }
    var isOnScreen: Bool { place != .hidden }

    func show(_ id: UUID?) {
        guard id != taskID else { return }
        if let taskID { window.forget(taskID) }
        taskID = id
        if let id { _ = workspaces.state(for: id) }
        fit()
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        followTask()
    }

    func toggle() {
        guard let taskID else { return }
        window.toggle(for: taskID)
        UserDefaults.yardlet.set(window.visibility.defaultShown, forKey: Self.shownKey)
        onToggle()
        fit()
        log.write("session rail: \(place == .hidden ? "hidden" : place == .beside ? "beside" : "raised")")
    }

    func fit() {
        if let taskID, view.actualWidth > 0 {
            window.setFits(SessionRailPlacement.fits(sessionWidth: view.actualWidth, panelOpen: isPanelOpen()), for: taskID)
        }
        let next: Place = taskID.map { window.isInline($0) ? .beside : window.isRaised($0) ? .raised : .hidden } ?? .hidden
        if next != place { put(next) }
        followTask()
        let nextState = State(taskID: taskID, isOnScreen: place != .hidden)
        guard nextState != state else { return }
        state = nextState
        onState()
    }

    private func followTask() {
        feed.follow(place == .hidden || isPaused ? nil : taskID)
    }

    private func dismiss() {
        window.dismissRaised()
        fit()
    }

    private func put(_ next: Place) {
        place = next
        besideSlot.child = nil
        raisedSlot.child = nil
        switch next {
        case .hidden: break
        case .beside: besideSlot.child = pane.view
        case .raised: raisedSlot.child = pane.view
        }
        pane.isRaised = next == .raised
        column.width = SidebarStyle.pixels(next == .beside ? Double(SessionRailPlacement.width) : 0)
        raisedLayer.visibility = next == .raised ? .visible : .collapsed
        onPlace()
    }

    private func makeRaisedLayer() {
        let behind = Border()
        behind.background = SidebarStyle.clear
        behind.tapped.addHandler { [weak self] _, args in
            args?.handled = true
            self?.dismiss()
        }
        raisedLayer.children.append(behind)
        let card = Grid()
        card.width = Double(SessionRailPlacement.width)
        card.horizontalAlignment = .right
        card.margin = Thickness(left: 0, top: Self.raisedInset, right: Self.raisedInset, bottom: Self.raisedInset)
        card.children.append(CardShadow(cornerRadius: WindowsTheme.panelCornerRadius, fill: WindowsTheme.elevated).view)
        raisedSlot.background = WindowsTheme.elevated.brush
        raisedSlot.borderBrush = WindowsTheme.separator.brush
        raisedSlot.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        raisedSlot.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        card.children.append(raisedSlot)
        raisedLayer.children.append(card)
        raisedLayer.visibility = .collapsed
        try? Grid.setColumnSpan(raisedLayer, 2)
        view.children.append(raisedLayer)
    }
}
