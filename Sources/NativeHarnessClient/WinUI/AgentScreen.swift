import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class AgentScreen {
    struct Doors {
        var accounts: @MainActor () -> Void
        var openWeb: @MainActor (URL) -> Bool
        var windowHandle: @MainActor () -> UInt64
    }

    private enum Place { case hidden, beside, raised }

    static let conversationWidth: Double = 500

    let view = Grid()
    let heading = Border()
    private let agents: PersonalAgentsWindowState
    private let doors: Doors
    private let log: QAEventLog
    private let files: AgentFiles
    private let front = Grid()
    private let column = ColumnDefinition()
    private let beside = Border()
    private let raised = RaisedRail()
    private lazy var pane = AgentPane(agents, files: files, doors: .init(
        accounts: doors.accounts, openWeb: doors.openWeb, toggleDetails: { [weak self] in self?.toggleDetails() },
        windowHandle: doors.windowHandle), log: log)
    private lazy var details = AgentDetailsPane(agents, files: files, doors: .init(
        close: { [weak self] in self?.dismiss() }, openWeb: doors.openWeb), log: log)
    private var activity: AgentActivityPane?
    private var showing: PersonalAgentIdentity?
    private var isShown = false { didSet { activity?.isPaused = isUnseen } }
    private var isHidden = false { didSet { activity?.isPaused = isUnseen } }
    private var isUnseen: Bool { isHidden || !isShown }
    private var hasAgent = false
    private var hasKeyboard = false
    private var keyboardMoves = 0
    private var raises = false
    private var place = Place.hidden
    private var reads = 0

    var headingButtons: [FrameworkElement] { activity?.headingButtons ?? pane.headingButtons }

    private var center: PersonalAgentCenter { agents.center }
    private var fits: Bool { view.actualWidth >= Self.conversationWidth + Double(SessionRailPlacement.width) }

    init(_ agents: PersonalAgentsWindowState, doors: Doors, log: QAEventLog) {
        self.agents = agents
        self.doors = doors
        self.log = log
        files = AgentFiles(windowHandle: doors.windowHandle)
        view.background = ComposerParts.clear
        SidebarStyle.columns(view, [SidebarStyle.star])
        column.width = SidebarStyle.pixels(0)
        view.columnDefinitions.append(column)
        front.children.append(pane.view)
        view.children.append(front)
        try? Grid.setColumn(beside, 1)
        view.children.append(beside)
        raised.onDismiss = { [weak self] in self?.dismiss() }
        let line = SidePanelParts.rule()
        line.verticalAlignment = .top
        for part in [line, raised.view] as [FrameworkElement] {
            try? Grid.setColumnSpan(part, 2)
            view.children.append(part)
        }
        heading.padding = Thickness(left: 12, top: 0, right: 0, bottom: 0)
        heading.child = pane.toolbar
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        for part in [front, heading] as [UIElement] {
            part.gotFocus.addHandler { [weak self] _, _ in
                self?.keyboardMoves += 1
                self?.hasKeyboard = true
            }
            part.lostFocus.addHandler { [weak self] _, _ in self?.keyboardLeft() }
        }
        for part in [view, heading] as [UIElement] {
            part.previewKeyDown.addHandler { [weak self] _, args in
                guard let self, let args, args.key == .escape, self.place == .raised else { return }
                args.handled = true
                self.dismiss()
            }
        }
    }

    func show(_ identity: PersonalAgentIdentity) {
        if identity != showing {
            showing = identity
            raises = false
        }
        isShown = true
        pane.show(identity)
        follow()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        reads += 1
        pane.hide()
        details.hide()
    }

    func windowHidden(_ isHidden: Bool, isAway: Bool) {
        pane.windowHidden(isHidden, isAway: isAway)
        guard (isHidden || isAway) != self.isHidden else { return }
        self.isHidden = isHidden || isAway
        followDetails()
    }

    func focus() { if let activity { activity.focus() } else { pane.focus() } }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { pane.emphasize(emphasis) }

    private func keyboardLeft() {
        keyboardMoves += 1
        let move = keyboardMoves
        Task { @MainActor [weak self] in
            guard let self, self.keyboardMoves == move, !WindowKeyboard.isInAnotherWindow(than: self.view) else { return }
            self.hasKeyboard = false
        }
    }

    private func follow() {
        reads += 1
        let current = reads
        let (agent, reading): (PersonalAgent?, PersonalAgentActivityReading?) = withObservationTracking {
            let agent = center.conversation == nil ? nil : center.selected.flatMap { $0.id == showing ? $0 : nil }
            return (agent, center.activityReading.flatMap { $0.agentID == agent?.id ? $0 : nil })
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.reads else { return }
                self.follow()
            }
        }
        hasAgent = agent != nil
        showActivity(reading, of: agent)
        fit()
    }

    private func showActivity(_ reading: PersonalAgentActivityReading?, of agent: PersonalAgent?) {
        guard reading !== activity?.reading else { return }
        let hadActivity = activity != nil, hadKeyboard = hasKeyboard
        activity?.stop()
        activity = nil
        if hadActivity { front.children.removeAtEnd() }
        if let reading, let agent {
            let next = AgentActivityPane(reading, of: agent, in: center, doors: .init(
                close: { [center] in center.closeActivity() }, toggleDetails: { [weak self] in self?.toggleDetails() }))
            next.isPaused = isUnseen
            activity = next
            front.children.append(next.view)
            next.showDetails(isOn: place != .hidden)
            log.write("agent task: \(QAEventLog.masked(reading.activity.title))")
        } else if hadActivity {
            log.write("agent task: closed")
        }
        heading.child = activity?.toolbar ?? pane.toolbar
        pane.isCovered = activity != nil
        ConnectorSetupParts.show(pane.view, when: activity == nil)
        guard hadActivity, activity == nil, isShown, hadKeyboard else { return }
        if !WindowKeyboard.waits(for: view, { [weak self] in self?.focus() }) { pane.focus() }
    }

    private func toggleDetails() {
        if fits { agents.showsDetails.toggle() } else { raises.toggle() }
        fit()
        if place == .raised { details.focus() }
        log.write("agent details: \(place == .hidden ? "hidden" : place == .beside ? "beside" : "raised")")
    }

    private func dismiss() {
        guard place == .raised else { return }
        raises = false
        fit()
        focus()
        log.write("agent details: hidden")
    }

    private func fit() {
        guard view.actualWidth > 0 else { return }
        if fits { raises = false }
        let next: Place = !hasAgent ? .hidden : fits ? (agents.showsDetails ? .beside : .hidden) : raises ? .raised : .hidden
        if next != place { put(next) }
        followDetails()
    }

    private func put(_ next: Place) {
        place = next
        beside.child = nil
        raised.show(nil)
        switch next {
        case .hidden: break
        case .beside: beside.child = details.view
        case .raised: raised.show(details.view)
        }
        details.isRaised = next == .raised
        column.width = SidebarStyle.pixels(next == .beside ? Double(SessionRailPlacement.width) : 0)
        pane.showDetails(isOn: next != .hidden)
        activity?.showDetails(isOn: next != .hidden)
    }

    private func followDetails() {
        if isShown, !isHidden, place != .hidden, let showing { details.show(showing) } else { details.hide() }
    }
}
