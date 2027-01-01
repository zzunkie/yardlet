import Foundation
import UWP
import WindowsFoundation
import WinUI

@MainActor
enum EdgeFade {
    enum Edge: Hashable { case top, bottom, left, right }

    enum Ground: Hashable {
        case canvas, block, raised, card, side

        @MainActor var color: ThemeColor {
            switch self {
            case .canvas: WindowsTheme.canvasShade
            case .block: WindowsTheme.blockShade
            case .raised: WindowsTheme.raised
            case .card: DesignPartColors.card
            case .side: WindowsTheme.innerRail
            }
        }
    }

    private struct Paint: Hashable {
        let edge: Edge
        let ground: Ground
    }

    @MainActor
    private final class Lines {
        private let lines: [(edge: Edge, view: Border)]

        init(_ lines: [(edge: Edge, view: Border)]) {
            self.lines = lines
        }

        func fit(_ scroller: ScrollViewer?) {
            guard let scroller else { return }
            for line in lines {
                let hidden = switch line.edge {
                case .top: scroller.verticalOffset
                case .bottom: scroller.scrollableHeight - scroller.verticalOffset
                case .left: scroller.horizontalOffset
                case .right: scroller.scrollableWidth - scroller.horizontalOffset
                }
                line.view.visibility = hidden > 1 ? .visible : .collapsed
            }
        }
    }

    private static var brushes: [Paint: LinearGradientBrush] = [:]

    static func area(_ scroller: ScrollViewer, _ edges: [Edge], length: Double, on ground: Ground = .canvas) -> Grid {
        let area = Grid()
        area.children.append(scroller)
        let lines = Lines(edges.map { edge in
            let line = line(edge, length: length, on: ground)
            area.children.append(line)
            return (edge, line)
        })
        scroller.viewChanged.addHandler { sender, _ in lines.fit(sender as? ScrollViewer) }
        scroller.sizeChanged.addHandler { sender, _ in lines.fit(sender as? ScrollViewer) }
        if let content = scroller.content as? FrameworkElement {
            content.sizeChanged.addHandler { sender, _ in
                lines.fit((sender as? FrameworkElement)?.parent as? ScrollViewer)
            }
        }
        return area
    }

    static func line(_ edge: Edge, length: Double, on ground: Ground) -> Border {
        let line = Border()
        switch edge {
        case .top, .bottom:
            line.height = length
            line.verticalAlignment = edge == .top ? .top : .bottom
        case .left, .right:
            line.width = length
            line.horizontalAlignment = edge == .left ? .left : .right
        }
        line.background = brush(Paint(edge: edge, ground: ground))
        line.isHitTestVisible = false
        line.visibility = .collapsed
        try? AutomationProperties.setAccessibilityView(line, .raw)
        return line
    }

    private static func brush(_ paint: Paint) -> LinearGradientBrush {
        if let brush = brushes[paint] { return brush }
        let brush = gradient(from: paint.edge)
        brushes[paint] = brush
        paint.ground.color.onApply = { repaint(paint.ground) }
        repaint(paint.ground)
        return brush
    }

    static func gradient(from edge: Edge) -> LinearGradientBrush {
        let brush = LinearGradientBrush()
        let (start, end): (Point, Point) = switch edge {
        case .top: (Point(x: 0, y: 0), Point(x: 0, y: 1))
        case .bottom: (Point(x: 0, y: 1), Point(x: 0, y: 0))
        case .left: (Point(x: 0, y: 0), Point(x: 1, y: 0))
        case .right: (Point(x: 1, y: 0), Point(x: 0, y: 0))
        }
        brush.startPoint = start
        brush.endPoint = end
        for offset in [0.0, 1.0] {
            let stop = GradientStop()
            stop.offset = offset
            brush.gradientStops.append(stop)
        }
        return brush
    }

    private static func repaint(_ ground: Ground) {
        let color = ground.color.color
        for (paint, brush) in brushes where paint.ground == ground {
            brush.gradientStops.getAt(0)?.color = color
            brush.gradientStops.getAt(1)?.color = UWP.Color(a: 0, r: color.r, g: color.g, b: color.b)
        }
    }
}
