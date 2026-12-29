import SwiftUI
import Foundation
import Observation

enum SidebarWidth {
    static let minimum: CGFloat = 240
    static let maximum: CGFloat = 520
    static var standard: CGFloat { ParityTheme.sidebarWidth }
    static let minimumContentWidth: CGFloat = SplitLayoutMetrics.minimumPaneWidth
    static let defaultsKey = "Yardlet.sidebarWidth"
    static let adjustmentStep: CGFloat = 20
    static var chrome: CGFloat { NewDesign.isOn ? DesignMetrics.sidebarInset + 1 : 1 }

    static func clamped(_ width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return standard }
        return min(maximum, max(minimum, width.rounded()))
    }

    static func fitting(_ width: CGFloat, windowWidth: CGFloat?) -> CGFloat {
        let set = clamped(width)
        guard let windowWidth, windowWidth.isFinite, windowWidth > 0 else { return set }
        let room = windowWidth - chrome - minimumContentWidth
        return max(minimum, min(set, room.rounded(.down)))
    }

    static func stored(in defaults: UserDefaults = .yardlet) -> CGFloat {
        guard let value = defaults.object(forKey: defaultsKey) as? Double else { return standard }
        return clamped(CGFloat(value))
    }

    static func store(_ width: CGFloat, in defaults: UserDefaults = .yardlet) {
        defaults.set(Double(clamped(width)), forKey: defaultsKey)
    }
}

@MainActor
@Observable
final class SidebarWidthState {
    private(set) var width: CGFloat
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        width = SidebarWidth.stored(in: defaults)
    }

    func shown(inWindowWidth windowWidth: CGFloat?) -> CGFloat {
        SidebarWidth.fitting(width, windowWidth: windowWidth)
    }

    func resize(to proposed: CGFloat) {
        let clamped = SidebarWidth.clamped(proposed)
        if clamped != width { width = clamped }
    }

    func commit() {
        SidebarWidth.store(width, in: defaults)
    }
}
