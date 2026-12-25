import Foundation

struct ImageZoom: Equatable, Sendable {
    enum Step: Sendable {
        case `in`, out, fit, actualSize
    }

    static let steps: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8]
    static let longestDecodedSide = 8_192

    static func decodedWidth(of pixels: ImagePixelSize) -> Int {
        let longest = max(pixels.width, pixels.height)
        guard longest > longestDecodedSide else { return pixels.width }
        return max(1, pixels.width * longestDecodedSide / longest)
    }

    let picture: CGSize
    let viewport: CGSize

    var fit: Double {
        guard picture.width > 0, picture.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
        return min(1, Double(viewport.width / picture.width), Double(viewport.height / picture.height))
    }

    var smallest: Double { min(fit, Self.steps[0]) }
    var largest: Double { Self.steps[Self.steps.count - 1] }

    func isFit(_ zoom: Double) -> Bool { abs(zoom - fit) < 0.002 }

    func next(_ step: Step, from zoom: Double) -> Double {
        switch step {
        case .fit: fit
        case .actualSize: 1
        case .in: Self.steps.first { $0 > zoom + 0.002 } ?? largest
        case .out: Self.steps.last { $0 < zoom - 0.002 && $0 >= smallest } ?? smallest
        }
    }

    func offset(from old: CGPoint, zoom: Double, to new: Double, around point: CGPoint? = nil) -> CGPoint {
        guard zoom > 0 else { return .zero }
        func moved(_ old: CGFloat, _ length: CGFloat, _ side: CGFloat, _ place: CGFloat?) -> CGFloat {
            let place = place ?? length / 2, beside = max(0, (length - side * zoom) / 2)
            let spot = min(max(0, (old + place - beside) / zoom), side)
            return min(max(0, spot * new - place), max(0, side * new - length))
        }
        return CGPoint(x: moved(old.x, viewport.width, picture.width, point?.x),
                       y: moved(old.y, viewport.height, picture.height, point?.y))
    }

    func stepOfDoubleClick(fitsWindow: Bool) -> Step { fitsWindow ? fit < 1 ? .actualSize : .in : .fit }
}
