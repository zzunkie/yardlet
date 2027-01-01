import Foundation
import UWP
import WindowsFoundation
import WinUI

enum WindowTabShape {
    static let height: Double = 30
    static let cornerRadius: Double = 8
    static let footRadius: Double = 6
    private static let steps = 6

    @MainActor
    static var shownHeight: Double { TextScale.shared.value.height(TitleBarLook.shown.tabHeight, holding: 13) }

    static func points(width: Double, height: Double = WindowTabShape.height) -> [CGPoint] {
        let left = footRadius + 0.5, right = footRadius + width - 0.5, top = 0.5, base = height - 0.5
        let foot = footRadius, corner = min(cornerRadius, max(0, right - left) / 2)
        var points = [CGPoint(x: left - foot, y: height)]
        points += arc(x: left - foot, y: base - foot, radius: foot, from: 90, to: 0)
        points += arc(x: left + corner, y: top + corner, radius: corner, from: 180, to: 270)
        points += arc(x: right - corner, y: top + corner, radius: corner, from: 270, to: 360)
        points += arc(x: right + foot, y: base - foot, radius: foot, from: 180, to: 90)
        points.append(CGPoint(x: right + foot, y: height))
        return points
    }

    private static func arc(x: Double, y: Double, radius: Double, from start: Double, to end: Double) -> [CGPoint] {
        (0...steps).map { step in
            let angle = (start + (end - start) * Double(step) / Double(steps)) * .pi / 180
            return CGPoint(x: x + radius * cos(angle), y: y + radius * sin(angle))
        }
    }

    @MainActor
    static func line() -> Border {
        let line = Border()
        line.height = 1
        line.verticalAlignment = .bottom
        line.background = WindowChrome.layerStroke.brush
        line.isHitTestVisible = false
        return line
    }
}

@MainActor
final class WindowTabGround {
    let view = Polyline()
    private var size: (width: Double, height: Double)?

    init() {
        view.margin = Thickness(left: -WindowTabShape.footRadius, top: 0, right: -WindowTabShape.footRadius, bottom: 0)
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        view.fill = WindowsTheme.canvas.brush
        view.stroke = WindowChrome.layerStroke.brush
        view.strokeThickness = 1
        view.strokeLineJoin = .round
        view.isHitTestVisible = false
    }

    func show(width: Double, height: Double) {
        if let size, size == (width, height) { return }
        guard width > 0 else { return }
        size = (width, height)
        view.points.clear()
        for point in WindowTabShape.points(width: width, height: height) {
            view.points.append(Point(x: Float(point.x), y: Float(point.y)))
        }
    }
}
