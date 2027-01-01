import Foundation

struct TitleBarLook: Equatable {
    var isDesign = false
    var bar = TitleBarRow.plain
    var belowTabs: Double = 36
    var tabHeight: Double = 30
    var tabLead: Double = 9
    var tabInset: Double = 10
    var tabCloseEnd: Double = 5
    var trackInset: Double = 0
    var historyLead: Double = 8
    var historyWidth: Double = 58
    var panelTools: Double = 124
    var titleSize: Double = 13
    var titleWeight: UInt16 = 500
    var archivedTitleAbove: Double = 9

    static let plain = TitleBarLook()
    static let design = TitleBarLook(
        isDesign: true, bar: 48, belowTabs: Double(DesignBarMetrics.areaHeader),
        tabHeight: Double(DesignWindowTabMetrics.height), tabLead: Double(DesignSpaceMetrics.s8),
        tabInset: Double(DesignWindowTabMetrics.trackInset), tabCloseEnd: 3,
        trackInset: Double(DesignWindowTabMetrics.trackInset), historyLead: Double(DesignTitleBarMetrics.historyLead),
        historyWidth: Double(DesignTitleBarMetrics.historyWidth(scale: 1)),
        panelTools: groupWidth(tools: 3) + toolGap + Double(DesignToolGroupMetrics.aloneSize),
        titleSize: Double(DesignTypeMetrics.body), titleWeight: 600, archivedTitleAbove: 14)

    static var shown: TitleBarLook { NewDesign.shows(.titleBar) ? design : plain }

    static let toolGap = Double(DesignSpaceMetrics.s8)
    private static let pill: Double = 20

    var historyRoom: Double { historyLead + historyWidth }

    func panelGlyph(_ glyph: String, isRail: Bool) -> String { isDesign && isRail ? "\u{E946}" : glyph }

    func showsClose(isPinned: Bool, showsTitle: Bool, isSelected: Bool, isHovering: Bool) -> Bool {
        !isPinned && showsTitle && (isSelected || isHovering && !isDesign)
    }

    func stacksTitle(in height: Double, scale: WindowsTextScale, isCompact: Bool) -> Bool {
        guard isDesign, !isCompact else { return false }
        let title = scale.size(titleSize) * 4 / 3
        let below = max(Self.pill, scale.size(Double(DesignTypeMetrics.caption)) * 4 / 3 + 4)
        return title + Double(DesignTitleBarMetrics.titleGap) + below - TitleBarRow.slackOfLines <= height
    }

    static func groupWidth(tools count: Int) -> Double {
        typealias Group = DesignToolGroupMetrics
        return Double(2 * Group.padding) + Double(count) * Double(Group.toolWidth)
            + Double(max(0, count - 1)) * Double(Group.gap)
    }
}

struct SidePanelStripLook: Equatable {
    var isDesign = false
    var height: Double = 40
    var inset: Double = 8
    var trackPadding: Double = 0
    var buttonRadius: Double = 7
    var tabHeight: Double = 28
    var tabRadius: Double = 7
    var tabSide: Double = 8
    var tabGap: Double = 8
    var shownWeight: UInt16 = 500

    static let plain = SidePanelStripLook()
    static let design = SidePanelStripLook(
        isDesign: true, height: Double(DesignBarMetrics.areaHeader), inset: Double(DesignSidePanelMetrics.headerInset),
        trackPadding: Double(DesignSidePanelMetrics.trackPadding), buttonRadius: Double(DesignIconButtonMetrics.size) / 2,
        tabHeight: Double(DesignSidePanelMetrics.tabHeight), tabRadius: Double(DesignSidePanelMetrics.tabHeight) / 2,
        tabSide: Double(DesignSidePanelMetrics.tabInset), tabGap: Double(DesignSidePanelMetrics.tabIconGap), shownWeight: 600)

    static var shown: SidePanelStripLook { NewDesign.shows(.titleBar) ? design : plain }
}
