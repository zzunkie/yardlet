import Foundation

enum WindowTabWidths {
    static let most: Double = 240
    static let least: Double = 120
    static let shownLeast: Double = 170
    static let shownFloor: Double = 96
    static let mark: Double = 36
    static let titled: Double = 90
    static let pinned: Double = 40

    static func widths(count: Int, room: Double) -> (shown: Double, other: Double) {
        guard count > 0 else { return (most, most) }
        let even = room / Double(count)
        if even >= least || count == 1 {
            let width = min(most, max(even, least))
            return (width, width)
        }
        let others = Double(count - 1)
        let other = max(mark, min(least, (room - shownLeast) / others))
        return (min(most, max(shownFloor, room - others * other)), other)
    }
}
