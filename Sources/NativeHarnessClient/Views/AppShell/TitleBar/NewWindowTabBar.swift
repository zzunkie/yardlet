import SwiftUI

struct NewWindowTabBar<SelectedTitle: View>: View {
    let bar: WindowTabBar<SelectedTitle>

    var body: some View {
        let tabs = bar.tabs
        HStack(spacing: 0) {
            if let windowLead = bar.windowLead { windowLead }
            if let history = bar.history { TitleBarHistoryNavigation(history: history) }
            WindowTabStrip(tabs: tabs.tabs, selection: tabs.selection, onSelect: tabs.onSelect,
                           onClose: tabs.onClose, onCloseOthers: tabs.onCloseOthers, onNewTab: tabs.onNewTab,
                           onOpenTask: tabs.onOpenTask, onCloseToRight: tabs.onCloseToRight,
                           onTogglePin: tabs.onTogglePin, onReopenClosed: tabs.onReopenClosed,
                           canReopenClosed: tabs.canReopenClosed, selectedTitle: bar.selectedTitle)
                .padding(.leading, ParitySpace.s8)
                .layoutPriority(1)
            WindowDragRegion().frame(minWidth: 24, maxWidth: .infinity)
        }
        .padding(.trailing, ParitySpace.s8)
        .frame(height: ParityTheme.windowTabBarHeight)
        .background(ParityTheme.canvas)
        .accessibilitySortPriority(ParityAccessibility.titleBar)
        .focusSection()
    }
}

struct NewWindowTabTrack: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.vertical, NewWindowTabMetrics.trackInset)
            .background(ParityTheme.selectedFill, in: Capsule())
    }
}

struct NewWindowTabGround: View {
    let isSelected: Bool
    let isHovering: Bool

    var body: some View {
        if isSelected {
            Color.clear.designPlate(NewWindowTabMetrics.tabHeight / 2, isLifted: true)
        } else {
            Capsule().fill(isHovering ? ParityTheme.hoverFill : .clear)
        }
    }
}

enum NewWindowTabMetrics {
    static let tabHeight: CGFloat = DesignWindowTabMetrics.height
    static let trackInset: CGFloat = DesignWindowTabMetrics.trackInset
    static let barHeight: CGFloat = DesignBarMetrics.windowTabs
}
