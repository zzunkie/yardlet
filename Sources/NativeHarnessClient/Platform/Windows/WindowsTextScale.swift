import Foundation

struct WindowsTextScale: Equatable, Sendable {
    var factor = 1.0

    func size(_ points: Double) -> Double {
        guard factor > 1, points > 0 else { return points }
        return points + max(18 - exp(1) * log(max(points, 1)), 0) * (factor - 1)
    }

    func ratio(_ points: Double) -> Double { points > 0 ? size(points) / points : 1 }

    func width(_ width: Double, holding points: Double, atMost widest: Double = .infinity) -> Double {
        max(width, min((width * ratio(points)).rounded(), widest))
    }

    func room(_ side: Double, holding points: Double) -> Double { max(side, size(points)) }

    func height(_ height: Double, holding points: Double, around: Double = 4) -> Double {
        guard factor > 1 else { return height }
        return max(height, (size(points) * 4 / 3 + around).rounded(.up))
    }

    func pageHeight(_ told: Double, atLeast lowest: Double, atMost highest: Double) -> Double {
        min(max((told * factor).rounded(.up), lowest), highest * factor)
    }
}
