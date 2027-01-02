import Foundation

@MainActor
enum WindowsDeskPresence {
    private final class Owner {}
    private static var owner: Owner?

    static func install() {
        guard owner == nil else { return }
        let follower = Owner()
        owner = follower
        DeskPresence.shared.install(idle: { WindowsIdleTime.seconds })
        DeskPresence.shared.setAway(WindowsSight.shared.isAway)
        WindowsSight.shared.follow(follower) { DeskPresence.shared.setAway(WindowsSight.shared.isAway) }
    }
}
