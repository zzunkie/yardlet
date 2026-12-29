import SwiftUI

enum NewTitleBarMetrics {
    static let trafficLightsLead: CGFloat = 19
    static let trafficLights: CGFloat = 78
    static let historyLead: CGFloat = ParitySpace.s12
    static func historyWidth(scale: CGFloat) -> CGFloat { 3 + 30 * scale + 2 + 30 * scale + 3 }
    static let plateTrailing: CGFloat = 10
    static func plateRowHeight(_ height: CGFloat, scale: CGFloat) -> CGFloat {
        max(height - DesignMetrics.sidebarInset * 2, DesignMetrics.button * scale + 6)
    }
    static func plateHeaderHeight(_ height: CGFloat, scale: CGFloat) -> CGFloat {
        max(height - DesignMetrics.sidebarInset, plateRowHeight(height, scale: scale) + ParitySpace.s8)
    }
    static func plateToolScale(width: CGFloat, tools: Int, scale: CGFloat) -> CGFloat {
        let count = CGFloat(tools)
        let fixed = trafficLights - DesignMetrics.sidebarInset + ParitySpace.s8 * (count + 1) + 4 + plateTrailing
        return min(scale, max(1, (width - fixed) / (DesignMetrics.button * count)))
    }
    static func sidebarCollapsedWidth(scale: CGFloat) -> CGFloat {
        trafficLights + ParitySpace.s8 * 3 + DesignMetrics.button * 2 * scale
    }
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
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Group {
            if part.isSidebarVisible {
                let toolScale = NewTitleBarMetrics.plateToolScale(width: part.width, tools: part.activityToggle == nil ? 2 : 3,
                                                                  scale: interfaceScale)
                HStack(spacing: ParitySpace.s8) {
                    Color.clear.frame(width: NewTitleBarMetrics.trafficLights - DesignMetrics.sidebarInset)
                    WindowDragRegion().frame(minWidth: 4, maxWidth: .infinity)
                    if let activityToggle = part.activityToggle { NewActivityViewButton(toggle: activityToggle) }
                    newTaskTool
                    sidebarTool
                }
                .environment(\.yardletInterfaceScale, toolScale)
                .padding(.trailing, NewTitleBarMetrics.plateTrailing)
                .frame(width: part.width, height: NewTitleBarMetrics.plateRowHeight(part.height, scale: toolScale))
                .frame(height: NewTitleBarMetrics.plateHeaderHeight(part.height, scale: toolScale), alignment: .top)
            } else {
                HStack(spacing: 0) {
                    HStack(spacing: ParitySpace.s8) {
                        Color.clear.frame(width: NewTitleBarMetrics.trafficLights)
                        sidebarTool
                        newTaskTool
                    }
                    WindowDragRegion().frame(minWidth: ParitySpace.s8, maxWidth: .infinity)
                }
                .frame(width: NewTitleBarMetrics.sidebarCollapsedWidth(scale: interfaceScale))
            }
        }
        .frame(height: part.isSidebarVisible ? nil : part.height)
        .background(part.isSidebarVisible ? Color.clear : ParityTheme.canvas)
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

struct TitleBarIconButton: View {
    let systemName: String
    let help: String
    var shortcut: KeyboardShortcut? = nil
    var isOn = false
    let action: () -> Void

    var body: some View {
        if NewDesign.isOn {
            DesignIconButton(systemName: systemName, help: help, isOn: isOn, shortcut: shortcut, action: action)
        } else {
            ParityHeaderButton(systemName: systemName, help: help, shortcut: shortcut, isOn: isOn, action: action)
        }
    }
}

struct TitleBarMenuButton<Content: View>: View {
    let systemName: String
    let help: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        if NewDesign.isOn {
            DesignGlassBar(standsAlone: true) {
                Menu(content: content) { Image(systemName: systemName) }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(DesignGlassToolStyle())
                    .fixedSize()
                    .designFocusRing(in: Capsule())
                    .accessibilityLabel(help)
                    .help(help)
            }
        } else {
            ParityHeaderMenu(systemName: systemName, help: help, content: content)
        }
    }
}
