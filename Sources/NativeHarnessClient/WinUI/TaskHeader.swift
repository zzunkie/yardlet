import Foundation
import UWP
import WinUI

@MainActor
final class TaskHeader {
    let view = Grid()
    private var actions: TaskActions
    private let title = DropDownButton()
    private let titleText = TextBlock()
    private let harnessMark = Border()
    private let harnessName = TextBlock()
    private let activity = Grid()
    private let hostBadge = StackPanel()
    private let hostName = TextBlock()
    private let hostDot = Ellipse()
    private var drawn: State?

    struct Host: Equatable {
        var name: String
        var connection: DesktopHostConnectionState
    }

    private struct State: Equatable {
        let id: UUID
        let title: String
        let harness: HarnessKind
        let status: SessionStatus
        let host: Host?
    }

    init(actions: TaskActions) {
        self.actions = actions
        view.height = WindowChrome.titleBarHeight
        view.padding = Thickness(left: 12, top: 0, right: 16, bottom: 0)
        view.horizontalAlignment = .left
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        view.columnSpacing = 8

        titleText.fontSize = 13
        titleText.fontWeight = UWP.FontWeight(weight: 500)
        titleText.foreground = WindowsTheme.text.brush
        titleText.textWrapping = .noWrap
        titleText.textTrimming = .characterEllipsis
        titleText.maxLines = 1
        title.content = titleText
        SidebarStyle.stylePlain(title)
        title.horizontalAlignment = .left
        title.cornerRadius = CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
        title.padding = Thickness(left: 8, top: 4, right: 6, bottom: 4)
        title.maxWidth = 480
        title.verticalAlignment = .center
        view.children.append(title)

        let harness = StackPanel()
        harness.orientation = .horizontal
        harness.spacing = 6
        harness.verticalAlignment = .center
        harnessMark.width = 14
        harnessMark.height = 14
        harness.children.append(harnessMark)
        harnessName.fontSize = 12
        harnessName.foreground = WindowsTheme.secondaryText.brush
        harnessName.verticalAlignment = .center
        harness.children.append(harnessName)
        try? Grid.setColumn(harness, 1)
        view.children.append(harness)

        activity.width = 16
        activity.height = 16
        activity.verticalAlignment = .center
        try? Grid.setColumn(activity, 2)
        activity.visibility = .collapsed
        view.children.append(activity)

        hostBadge.orientation = .horizontal
        hostBadge.spacing = 5
        hostBadge.verticalAlignment = .center
        hostName.fontSize = 12
        hostName.foreground = WindowsTheme.secondaryText.brush
        hostName.textTrimming = .characterEllipsis
        hostName.maxLines = 1
        hostName.maxWidth = 180
        hostName.verticalAlignment = .center
        hostBadge.children.append(hostName)
        hostDot.width = SidebarStyle.statusDotSize
        hostDot.height = SidebarStyle.statusDotSize
        hostDot.verticalAlignment = .center
        hostBadge.children.append(hostDot)
        hostBadge.visibility = .collapsed
        try? Grid.setColumn(hostBadge, 3)
        view.children.append(hostBadge)
        view.visibility = .collapsed
    }

    var interactive: [FrameworkElement] {
        guard view.visibility == .visible else { return [] }
        return activity.visibility == .visible ? [title, activity] : [title]
    }

    func show(_ session: SessionRecord?, actions: TaskActions? = nil, host: Host? = nil) {
        let state = session.map { State(id: $0.id, title: $0.title, harness: $0.harness, status: $0.status, host: host) }
        let swapped = actions.map { $0 !== self.actions } ?? false
        if let actions { self.actions = actions }
        guard state != drawn || swapped else { return }
        let before = drawn
        drawn = state
        guard let state else {
            view.visibility = .collapsed
            showHost(nil)
            return
        }
        view.visibility = .visible
        if before?.id != state.id || swapped { title.flyout = self.actions.titleMenu(for: state.id) }
        if before?.title != state.title {
            titleText.text = state.title
            try? AutomationProperties.setName(title, state.title)
            try? ToolTipService.setToolTip(title, state.title)
        }
        if before?.harness != state.harness {
            harnessMark.child = HarnessIcon.element(for: state.harness, size: 14)
            harnessName.text = state.harness.displayName
        }
        if before?.status != state.status { showActivity(state.status) }
        if before == nil || before?.host != state.host { showHost(state.host) }
    }

    private func showHost(_ host: Host?) {
        guard let host else {
            hostBadge.visibility = .collapsed
            return
        }
        hostName.text = host.name
        hostDot.fill = SidebarHostStyle.color(host.connection).brush
        let line = L10n.format("%@, %@", host.name, SidebarHostStyle.connectionName(host.connection))
        try? AutomationProperties.setName(hostBadge, line)
        hostBadge.visibility = .visible
    }

    private func showActivity(_ status: SessionStatus) {
        activity.children.clear()
        activity.visibility = .collapsed
        let mark: FrameworkElement
        switch status {
        case .running:
            let ring = ProgressRing()
            ring.isActive = true
            ring.width = 14
            ring.height = 14
            mark = ring
        case .waitingForApproval:
            mark = SidebarStyle.glyph(ConversationStyle.Glyph.shield, size: 12, color: WindowsTheme.secondaryText)
        case .failed:
            mark = SidebarStyle.glyph(ConversationStyle.Glyph.warning, size: 12, color: SidebarStyle.red)
        case .ready, .completed:
            return
        }
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        try? AutomationProperties.setName(mark, status.displayName)
        try? ToolTipService.setToolTip(mark, status.displayName)
        activity.children.append(mark)
        activity.visibility = .visible
    }
}
