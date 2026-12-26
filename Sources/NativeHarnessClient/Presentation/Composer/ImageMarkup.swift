import Foundation
import Observation

struct ImageMark: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case arrow(from: CGPoint, to: CGPoint)
        case rectangle(from: CGPoint, to: CGPoint)
        case pen([CGPoint])
    }

    enum Color: String, CaseIterable, Sendable {
        case red, yellow, blue, black

        var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
            switch self {
            case .red: (0.93, 0.19, 0.18)
            case .yellow: (0.98, 0.78, 0.10)
            case .blue: (0.10, 0.46, 0.95)
            case .black: (0.08, 0.08, 0.08)
            }
        }

        var name: String {
            switch self {
            case .red: L10n.string("Red")
            case .yellow: L10n.string("Yellow")
            case .blue: L10n.string("Blue")
            case .black: L10n.string("Black")
            }
        }
    }

    struct Outline: Equatable, Sendable {
        var line: [CGPoint]
        var isClosed = false
        var head: [CGPoint] = []
    }

    var kind: Kind
    var color: Color
    var lineWidth: CGFloat

    var outline: Outline {
        switch kind {
        case let .arrow(from, to):
            let angle = atan2(to.y - from.y, to.x - from.x)
            let head = max(lineWidth * 4, 12)
            func behind(_ length: CGFloat, turned: CGFloat = 0) -> CGPoint {
                CGPoint(x: to.x - length * cos(angle + turned), y: to.y - length * sin(angle + turned))
            }
            return Outline(line: [from, behind(head * 0.6)],
                           head: [to, behind(head, turned: -.pi / 7), behind(head, turned: .pi / 7)])
        case let .rectangle(from, to):
            return Outline(line: [from, CGPoint(x: to.x, y: from.y), to, CGPoint(x: from.x, y: to.y)], isClosed: true)
        case let .pen(points):
            return Outline(line: points)
        }
    }
}

@MainActor
@Observable
final class ImageMarkupModel {
    enum Tool: String, CaseIterable, Sendable {
        case arrow, rectangle, pen

        var name: String {
            switch self {
            case .arrow: L10n.string("Arrow")
            case .rectangle: L10n.string("Rectangle")
            case .pen: L10n.string("Pen")
            }
        }
    }

    let size: CGSize
    private(set) var marks: [ImageMark] = []
    private(set) var drawing: ImageMark?
    var tool: Tool = .arrow
    var color: ImageMark.Color = .red

    init(size: CGSize) {
        self.size = size
    }

    var lineWidth: CGFloat { max(3, (min(size.width, size.height) / 160).rounded()) }

    func drag(from start: CGPoint, to point: CGPoint) {
        let start = clamped(start), point = clamped(point)
        switch tool {
        case .arrow: drawing = ImageMark(kind: .arrow(from: start, to: point), color: color, lineWidth: lineWidth)
        case .rectangle: drawing = ImageMark(kind: .rectangle(from: start, to: point), color: color, lineWidth: lineWidth)
        case .pen:
            if case .pen(var points)? = drawing?.kind {
                points.append(point)
                drawing?.kind = .pen(points)
            } else {
                drawing = ImageMark(kind: .pen([start, point]), color: color, lineWidth: lineWidth)
            }
        }
    }

    func endDrag() {
        defer { drawing = nil }
        guard let drawing, Self.isVisible(drawing, lineWidth: lineWidth) else { return }
        marks.append(drawing)
    }

    func undo() {
        if !marks.isEmpty { marks.removeLast() }
    }

    func add(_ mark: ImageMark) {
        marks.append(mark)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    private static func isVisible(_ mark: ImageMark, lineWidth: CGFloat) -> Bool {
        switch mark.kind {
        case let .arrow(from, to), let .rectangle(from, to): hypot(to.x - from.x, to.y - from.y) >= lineWidth * 2
        case let .pen(points): points.count > 1
        }
    }
}
