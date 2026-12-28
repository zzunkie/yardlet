import Foundation

enum WindowsDropWindows {
    struct Space: Equatable {
        let origin: CGPoint
        let scale: Double

        init?(origin: CGPoint, scale: Double) {
            guard scale > 0, scale.isFinite else { return nil }
            self.origin = origin
            self.scale = scale
        }

        func onScreen(_ point: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
        }

        func inside(_ place: CGPoint) -> CGPoint {
            CGPoint(x: (place.x - origin.x) / scale, y: (place.y - origin.y) / scale)
        }
    }

    struct Window {
        let handle: UInt64
        let space: Space
    }

    struct Shown {
        let handle: UInt64
        let frame: WindowsSight.Area
        let hidesWhatIsBehind: Bool
    }

    enum Place: Equatable {
        case own
        case other(UInt64, CGPoint)
        case nothing
    }

    static func place(at place: CGPoint, own: UInt64, others: [Window], shown: some Sequence<Shown>, hit: UInt64?) -> Place {
        guard hit != own else { return .own }
        let top = shown.first { ($0.hidesWhatIsBehind || $0.handle == hit) && $0.frame.contains(place) }?.handle
        guard let top, top != own else { return top == nil ? .nothing : .own }
        return others.first { $0.handle == top }.map { .other(top, $0.space.inside(place)) } ?? .nothing
    }
}
