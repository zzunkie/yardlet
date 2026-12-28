import SwiftUI

enum NewTitleBarMetrics {
    static let trafficLights: CGFloat = 66
    static let historyLead: CGFloat = ParitySpace.s12
    static let historyWidth: CGFloat = 3 + 30 + 2 + 30 + 3
    static let sidebarCollapsedWidth: CGFloat = trafficLights + DesignMetrics.button * 2 + ParitySpace.s8 * 3 + 4
}

struct NewTitleBarHistory: View {
    let history: TitleBarHistory

    var body: some View {
        DesignGlassBar {
            DesignGlassTool(systemName: "chevron.left", help: L10n.string("Back"),
                            shortcut: MacShortcut.back.binding) { history.goBack?() }
                .disabled(history.goBack == nil)
            DesignGlassTool(systemName: "chevron.right", help: L10n.string("Forward"),
                            shortcut: MacShortcut.forward.binding) { history.goForward?() }
                .disabled(history.goForward == nil)
        }
        .fixedSize()
        .padding(.leading, NewTitleBarMetrics.historyLead)
    }
}

struct NewTitleBarSidebarPart: View {
    let part: TitleBarSidebarPart

    var body: some View {
        HStack(spacing: ParitySpace.s8) {
            Color.clear.frame(width: NewTitleBarMetrics.trafficLights)
            if part.isSidebarVisible {
                WindowDragRegion().frame(minWidth: 4, maxWidth: .infinity)
                if let activityToggle = part.activityToggle { NewActivityViewButton(toggle: activityToggle) }
                newTaskTool
                sidebarTool
            } else {
                sidebarTool
                newTaskTool
                WindowDragRegion().frame(minWidth: 4, maxWidth: .infinity)
            }
        }
        .padding(.trailing, ParitySpace.s8)
        .frame(width: part.width, height: part.height)
        .background(part.isSidebarVisible ? ParityTheme.sidebar : ParityTheme.canvas)
        .accessibilitySortPriority(ParityAccessibility.titleBar)
        .focusSection()
    }

    private var newTaskTool: some View {
        DesignGlassBar(standsAlone: true) {
            DesignGlassTool(systemName: "square.and.pencil", help: L10n.string("New task"),
                            shortcut: MacShortcut.newTask.binding, action: part.onNewTask)
        }
    }

    private var sidebarTool: some View {
        DesignGlassBar(standsAlone: true) {
            DesignGlassTool(systemName: "sidebar.left",
                            help: TaskCommandTitle.sidebar(isVisible: part.isSidebarVisible),
                            shortcut: MacShortcut.toggleSidebar.binding, action: part.onToggleSidebar)
        }
    }
}

private struct NewActivityViewButton: View {
    let toggle: ActivityViewToggle

    var body: some View {
        DesignGlassBar(standsAlone: true) {
            Button(action: toggle.toggle) { icon }
                .buttonStyle(DesignGlassToolStyle(isOn: toggle.isOn))
                .designFocusRing(in: Capsule())
                .help(ShortcutHelp.text(toggle.help, MacShortcut.toggleActivityView.binding))
                .accessibilityLabel(toggle.accessibilityLabel)
                .accessibilityHint(L10n.string("See chats that are unread, active, or awaiting a response"))
                .accessibilityAddTraits(toggle.isOn ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var icon: some View {
        if toggle.needsAttention {
            Image(systemName: "bell.badge")
                .symbolRenderingMode(.palette)
                .foregroundStyle(ParityTheme.accent, ParityTheme.text)
        } else {
            Image(systemName: "bell")
        }
    }
}
