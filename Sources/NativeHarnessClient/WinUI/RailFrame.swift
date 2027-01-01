import Foundation
import Observation
import UWP
import WinUI

@MainActor
protocol RailSource: AnyObject {
    func follow(_ id: SessionRecord.ID?)
}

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
    var onLoseKeyboard: @MainActor () -> Void = {}
    private(set) var state = State()

    private enum Place { case hidden, beside, raised }

    private static let shownKey = "Yardlet.sessionRailShown"
    private let window: SessionRailWindowState
    private let workspaces: TaskWorkspaceStore
    private let pane: RailPane
    private let feed: any RailSource
    private let log: QAEventLog
    private let column = ColumnDefinition()
    private let besideSlot = Border()
    private let raised = RaisedRail(holdsCard: NewDesign.shows(.rail))
    private var taskID: UUID?
    private var place = Place.hidden
    private var isPaused = false
    private var switchReads = 0

    init(conversation: UIElement, pane: RailPane, feed: any RailSource, workspaces: TaskWorkspaceStore, log: QAEventLog) {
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
        raised.onDismiss = { [weak self] in self?.dismiss() }
        try? Grid.setColumnSpan(raised.view, 2)
        view.children.append(raised.view)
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

    func isWanted(for id: UUID) -> Bool { window.isShown(id) }

    func show(_ id: UUID?) {
        guard id != taskID else { return }
        if let taskID { window.forget(taskID) }
        taskID = id
        followSwitch()
        fit()
    }

    private func followSwitch() {
        switchReads += 1
        let read = switchReads
        guard let taskID else { return }
        let workspace = workspaces.state(for: taskID)
        withObservationTracking { _ = workspace.showsSessionRail } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.switchReads else { return }
                self.followSwitch()
                self.onToggle()
                self.fit()
            }
        }
    }

    func takeSwitch(of other: RailFrame) {
        window.visibility.defaultShown = other.window.visibility.defaultShown
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        pane.isPaused = paused
        if paused { followTask() } else { fit() }
    }

    func leaveTask() {
        if let taskID { window.forget(taskID) }
        setPaused(true)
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
        let kept = KeptKeyboard(in: pane.view)
        if kept != nil, next == .hidden { onLoseKeyboard() }
        besideSlot.child = nil
        raised.show(nil)
        switch next {
        case .hidden: break
        case .beside: besideSlot.child = pane.view
        case .raised: raised.show(pane.view)
        }
        if next != .hidden { _ = kept?.returns(to: pane.view) }
        pane.isRaised = next == .raised
        column.width = SidebarStyle.pixels(next == .beside ? Double(SessionRailPlacement.width) : 0)
        onPlace()
    }
}
