import Foundation
import UWP
import WinUI

@MainActor
enum SidebarEndMark {
    nonisolated static func mark(of session: SessionRecord, detail: TaskAttentionDetail?, isShellBusy: Bool) -> SidebarRowMark? {
        guard NewDesign.shows(.sidebarRows) else { return nil }
        return SidebarRowMarkProjection.mark(of: session, detail: detail, isShellBusy: isShellBusy)
    }

    nonisolated static func mark(of sessions: [SessionRecord], details: [UUID: TaskAttentionDetail],
                                 shellBusy: Set<UUID>) -> SidebarRowMark? {
        guard NewDesign.shows(.sidebarRows) else { return nil }
        return SidebarRowMarkProjection.mark(of: sessions, details: details, shellBusy: shellBusy)
    }

    nonisolated static func mark(_ own: SidebarRowMark?, with pullRequest: TaskPullRequestRowMark?) -> SidebarRowMark? {
        NewDesign.shows(.sidebarRows) ? SidebarRowMarkProjection.mark(own, with: pullRequest) : nil
    }

    static func view(_ mark: SidebarRowMark) -> FrameworkElement {
        let view = mark.showsWords ? words(mark) : sign(mark)
        view.verticalAlignment = .center
        view.margin = Thickness(left: Double(DesignSpaceMetrics.s4), top: 0, right: trailing(mark), bottom: 0)
        return view
    }

    private static func trailing(_ mark: SidebarRowMark) -> Double {
        switch mark {
        case .needsAnswer, .blocked: 0
        case .newReply: 2
        case .running: 1
        }
    }

    private static func words(_ mark: SidebarRowMark) -> FrameworkElement {
        let isAsking = mark == .needsAnswer
        let label = SidebarStyle.label(mark.title, size: Double(DesignTypeMetrics.caption),
                                       color: isAsking ? WindowsTheme.text : WindowsTheme.secondaryText)
        label.fontWeight = UWP.FontWeight(weight: isAsking ? 600 : 500)
        try? AutomationProperties.setAccessibilityView(label, .raw)
        return label
    }

    private static func sign(_ mark: SidebarRowMark) -> FrameworkElement {
        guard mark == .newReply else { return WorkingRing.view(size: Double(DesignProgressMetrics.spinner)) }
        let dot = Ellipse()
        dot.width = Double(DesignSidebarMetrics.replyDot)
        dot.height = Double(DesignSidebarMetrics.replyDot)
        dot.fill = WindowsTheme.accent.brush
        return dot
    }
}
