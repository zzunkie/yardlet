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

    static func room(windowWidth: CGFloat, sidebarWidth: CGFloat, windowHeight: CGFloat, wantsInfo: Bool,
                     panel layout: TaskWorkspacePreferences?) -> Room {
        let info = wantsInfo ? SessionRailPlacement.width : nil
        guard let layout else { return Room(windowWidth: windowWidth, sidebarWidth: sidebarWidth, infoWidth: info) }
        let isChosen = layout.panelWidthRatio != nil || layout.panelWidth != TaskWorkspaceSizes.defaultPanelWidth
        guard isChosen else {
            let panel = SidePanelWidth.resolve(layout, areaWidth: windowWidth, windowHeight: windowHeight, keepsRail: wantsInfo)
            return Room(windowWidth: windowWidth, sidebarWidth: sidebarWidth, infoWidth: info,
                        panelWidth: panel + SidePanelWidth.divider)
        }
        let area = max(0, windowWidth - sidebarWidth)
        let panel = SidePanelWidth.resolve(layout, areaWidth: area, windowHeight: windowHeight, keepsRail: wantsInfo)
            + SidePanelWidth.divider
        let railFits = area - panel >= SessionRailPlacement.minimumBesidePanelWidth
        return Room(windowWidth: windowWidth, sidebarWidth: sidebarWidth, infoWidth: railFits ? info : nil,
                    panelWidth: panel)
    }

    enum SidebarStep: Equatable, Sendable {
        case toggled(shows: Bool)
        case revealed
        case roomChanged
    }

    static func keepsSidebar(_ keeps: Bool, after step: SidebarStep, crowds: Bool) -> Bool {
        switch step {
        case let .toggled(shows): shows && crowds
        case .revealed: keeps || crowds
        case .roomChanged: keeps && crowds
        }
    }

    static func crowdsConversation(_ room: Room) -> Bool {
        guard room.windowWidth > 0 else { return false }
        if room.windowWidth < sidebarWindowMinimum { return true }
        guard room.infoWidth != nil || room.panelWidth != nil else { return false }
        let beside = (room.infoWidth ?? 0) + (room.panelWidth ?? 0)
        return room.windowWidth - room.sidebarWidth - beside < conversationMinimum
    }
}
