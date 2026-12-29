import Foundation

struct NarrowWindowLayout: Equatable, Sendable {
    static let conversationMinimum: CGFloat = 470
    static let sidebarWindowMinimum: CGFloat = 820

    struct Room: Equatable, Sendable {
        var windowWidth: CGFloat
        var sidebarWidth: CGFloat
        var infoWidth: CGFloat?
        var panelWidth: CGFloat?
    }

    let showsSidebar: Bool
    let hidesSidebarForRoom: Bool

    static func resolve(_ room: Room, wantsSidebar: Bool, keepsSidebar: Bool = false) -> Self {
        let hides = wantsSidebar && !keepsSidebar && crowdsConversation(room)
        return Self(showsSidebar: wantsSidebar && !hides, hidesSidebarForRoom: hides)
    }

    static func panelWidth(_ layout: TaskWorkspacePreferences, windowWidth: CGFloat, sidebarWidth: CGFloat,
                           windowHeight: CGFloat, keepsRail: Bool) -> CGFloat {
        let isChosen = layout.panelWidthRatio != nil || layout.panelWidth != TaskWorkspaceSizes.defaultPanelWidth
        let area = isChosen ? max(0, windowWidth - sidebarWidth) : windowWidth
        return SidePanelWidth.resolve(layout, areaWidth: area, windowHeight: windowHeight, keepsRail: keepsRail)
            + SidePanelWidth.divider
    }

    static func crowdsConversation(_ room: Room) -> Bool {
        guard room.windowWidth > 0 else { return false }
        if room.windowWidth < sidebarWindowMinimum { return true }
        guard room.infoWidth != nil || room.panelWidth != nil else { return false }
        let beside = (room.infoWidth ?? 0) + (room.panelWidth ?? 0)
        return room.windowWidth - room.sidebarWidth - beside < conversationMinimum
    }
}
