import Foundation

struct SidebarRoomContent: Equatable {
    var wantsInfo = false
    var panel: TaskWorkspacePreferences?

    func room(windowWidth: Double, windowHeight: Double, sidebarWidth: Double) -> NarrowWindowLayout.Room {
        NarrowWindowLayout.room(windowWidth: CGFloat(windowWidth), sidebarWidth: CGFloat(sidebarWidth),
                                windowHeight: CGFloat(windowHeight), wantsInfo: wantsInfo, panel: panel)
    }
}

struct SidebarPresence: Equatable {
    let followsRoom: Bool
    private(set) var isWanted = true
    private(set) var isKept = false
    private var room = NarrowWindowLayout.Room(windowWidth: 0, sidebarWidth: 0)

    init(followsRoom: Bool) {
        self.followsRoom = followsRoom
    }

    var isShown: Bool {
        guard followsRoom else { return isWanted }
        return NarrowWindowLayout.resolve(room, wantsSidebar: isWanted, keepsSidebar: isKept).showsSidebar
    }

    mutating func take(_ next: NarrowWindowLayout.Room) {
        guard followsRoom, next.windowWidth > 0 else { return }
        room = next
        keep(after: .roomChanged)
    }

    mutating func toggle() {
        let shows = !isShown
        isWanted = shows
        keep(after: .toggled(shows: shows))
    }

    mutating func reveal() {
        isWanted = true
        keep(after: .revealed)
    }

    mutating func resized() {
        if isWanted { keep(after: .revealed) }
    }

    private mutating func keep(after step: NarrowWindowLayout.SidebarStep) {
        guard followsRoom else { return }
        isKept = NarrowWindowLayout.keepsSidebar(isKept, after: step, crowds: NarrowWindowLayout.crowdsConversation(room))
    }
}
