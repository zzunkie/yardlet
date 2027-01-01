import Foundation

enum SidebarTabSigns {
    static let mail = "\u{E715}"
    static let calendar = "\u{E787}"
    static let address = "\u{E910}"

    static func glyph(of tab: SidebarTab) -> String {
        switch tab {
        case .tasks: "\u{E8BD}"
        case .mail: mail
        case .calendar: calendar
        case .notes: "\u{E70B}"
        }
    }

    static func glyph(of service: ConnectableService) -> String {
        switch service.symbol {
        case "at": address
        case "calendar": calendar
        default: mail
        }
    }
}

enum SidebarTabRoom {
    private static let comfortable = 72.0
    private static let leastSide = 6.0

    static func side(besideWords room: Double, wanted: Double) -> Double {
        max(min(leastSide, wanted), wanted - max(0, comfortable - room) / 2)
    }

    static func words(in track: Double, others: Int, least: Double, icon: Double, side: Double) -> Double {
        max(0, track - Double(max(0, others)) * least - icon - 2 * side)
    }
}
