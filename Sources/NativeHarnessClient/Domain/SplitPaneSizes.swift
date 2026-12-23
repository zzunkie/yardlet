import Foundation

enum SplitPaneSizes {
    static let minimumWidth: Double = 320
    static let minimumHeight: Double = 200
    static let handle: Double = 6

    static func canSplit(width: Double, height: Double, _ direction: SplitDirection) -> Bool {
        direction.axis == .horizontal ? width >= minimumWidth * 2 + handle : height >= minimumHeight * 2 + handle
    }

    static func moving(_ fractions: [Double], boundary: Int, by delta: Double, available: Double,
                       axis: SplitAxis) -> [Double] {
        guard fractions.indices.contains(boundary), fractions.indices.contains(boundary + 1) else { return fractions }
        let pair = fractions[boundary] + fractions[boundary + 1]
        let least = axis == .horizontal ? minimumWidth : minimumHeight
        let minimum = min(least / max(available, 1), pair / 2)
        var result = fractions
        result[boundary] = min(max(fractions[boundary] + delta, minimum), pair - minimum)
        result[boundary + 1] = pair - result[boundary]
        return result
    }
}
