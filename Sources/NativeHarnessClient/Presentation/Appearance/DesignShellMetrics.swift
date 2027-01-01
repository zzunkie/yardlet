import Foundation

enum DesignTitleBarMetrics {
    static let historyLead: CGFloat = DesignSpaceMetrics.s12
    static let insideToolGap: CGFloat = 2
    static let titleGap: CGFloat = 1

    static func historyWidth(scale: CGFloat) -> CGFloat {
        let tool = DesignToolGroupMetrics.toolWidth * scale
        return DesignToolGroupMetrics.padding + tool + DesignToolGroupMetrics.gap + tool + DesignToolGroupMetrics.padding
    }

    static func collapsedWidth(lead: CGFloat, scale: CGFloat) -> CGFloat {
        lead + DesignSpaceMetrics.s8 * 3 + DesignMetrics.button * 2 * scale
    }
}

enum DesignWindowTabMetrics {
    static let height: CGFloat = DesignMetrics.small
    static let trackInset: CGFloat = 2
}

enum DesignSidebarMetrics {
    static let stripPadding: CGFloat = 3
    static let stripBelow: CGFloat = DesignSpaceMetrics.s8
    static let tabHeight: CGFloat = 30
    static let tabRadius: CGFloat = 15
    static let tabIcon: CGFloat = 13.5
    static let tabSide: CGFloat = 14
    static let tabDot: CGFloat = 6
    static let replyDot: CGFloat = 7
    static let deleteDialogWidth: CGFloat = 400
    static let deleteDialogPadding: CGFloat = DesignSpaceMetrics.s24
}

enum DesignRailInfoMetrics {
    static let icon: CGFloat = 18
    static let glyph: CGFloat = 13.5
    static let iconGap: CGFloat = 10
    static let splitSpace: CGFloat = 10
}

enum DesignSidePanelMetrics {
    static let header: CGFloat = DesignBarMetrics.title
    static let headerInset: CGFloat = DesignSpaceMetrics.s12
    static let tabHeight: CGFloat = 26
    static let tabInset: CGFloat = 7
    static let tabIconGap: CGFloat = 6
    static let trackPadding: CGFloat = 3
    static let scopeSide: CGFloat = 14
    static let scopeAbove: CGFloat = 2
    static let scopeBelow: CGFloat = 10
    static let filesMargin: CGFloat = 14
}

enum DesignRewindMetrics {
    static let visibleFiles = 4
    static let sheetWidth: CGFloat = 460
}
