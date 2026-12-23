import Foundation

struct ImageMarkPainter {
    let width: Int
    let height: Int

    func paint(_ marks: [ImageMark], into pixels: inout [UInt8]) {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return }
        for mark in marks { paint(mark, into: &pixels) }
    }

    private struct Area {
        let left: Int, top: Int, right: Int, bottom: Int
        var width: Int { right - left }
    }

    private func paint(_ mark: ImageMark, into pixels: inout [UInt8]) {
        let outline = mark.outline, half = Double(mark.lineWidth) / 2
        guard let area = area(around: outline.line + outline.head, margin: half + 1) else { return }
        var cover = [UInt8](repeating: 0, count: area.width * (area.bottom - area.top))
        let line = outline.isClosed ? outline.line + outline.line.prefix(1) : outline.line
        for (from, to) in zip(line, line.dropFirst()) { addSegment(from, to, half: half, in: area, to: &cover) }
        addTriangle(outline.head, in: area, to: &cover)
        let (red, green, blue) = mark.color.components
        let ink = [blue, green, red, 1].map { Int(($0 * 255).rounded()) }
        for y in area.top..<area.bottom {
            var from = (y - area.top) * area.width, into = (y * width + area.left) * 4
            for _ in 0..<area.width {
                let share = Int(cover[from])
                if share > 0 {
                    for part in 0..<4 {
                        pixels[into + part] = UInt8((ink[part] * share + Int(pixels[into + part]) * (255 - share) + 127) / 255)
                    }
                }
                from += 1
                into += 4
            }
        }
    }

    private func area(around points: [CGPoint], margin: Double) -> Area? {
        guard let first = points.first else { return nil }
        var low = first, high = first
        for point in points {
            low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
            high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
        }
        let area = Area(left: column(Double(low.x) - margin), top: row(Double(low.y) - margin),
                        right: column(Double(high.x) + margin + 1), bottom: row(Double(high.y) + margin + 1))
        return area.left < area.right && area.top < area.bottom ? area : nil
    }

    private func column(_ x: Double) -> Int { Int(min(max(x.rounded(.down), 0), Double(width))) }
    private func row(_ y: Double) -> Int { Int(min(max(y.rounded(.down), 0), Double(height))) }

    private func addSegment(_ from: CGPoint, _ to: CGPoint, half: Double, in area: Area, to cover: inout [UInt8]) {
        let (x0, y0) = (Double(from.x), Double(from.y))
        let (dx, dy) = (Double(to.x) - x0, Double(to.y) - y0)
        let length = dx * dx + dy * dy, reach = half + 1
        let rows = max(area.top, row(min(y0, y0 + dy) - reach))..<max(area.top, min(area.bottom, row(max(y0, y0 + dy) + reach + 1)))
        for y in rows {
            let middle = Double(y) + 0.5
            var start = 0.0, end = 1.0
            if dy != 0 {
                let first = (middle - reach - y0) / dy, second = (middle + reach - y0) / dy
                start = min(max(min(first, second), 0), 1)
                end = min(max(max(first, second), 0), 1)
            }
            let near = x0 + dx * start, far = x0 + dx * end
            let left = max(area.left, column(min(near, far) - reach)), right = min(area.right, column(max(near, far) + reach + 1))
            guard left < right else { continue }
            for x in left..<right {
                let (px, py) = (Double(x) + 0.5 - x0, middle - y0)
                let along = length > 0 ? min(max((px * dx + py * dy) / length, 0), 1) : 0
                let (ox, oy) = (px - dx * along, py - dy * along)
                raise(&cover[(y - area.top) * area.width + x - area.left], to: half + 0.5 - (ox * ox + oy * oy).squareRoot())
            }
        }
    }

    private func addTriangle(_ corners: [CGPoint], in area: Area, to cover: inout [UInt8]) {
        guard corners.count == 3 else { return }
        let points = corners.map { (x: Double($0.x), y: Double($0.y)) }
        let turn = (points[1].x - points[0].x) * (points[2].y - points[0].y) - (points[1].y - points[0].y) * (points[2].x - points[0].x)
        guard turn != 0 else { return }
        let edges = (0..<3).map { index in
            let from = points[index], to = points[(index + 1) % 3]
            let length = hypot(to.x - from.x, to.y - from.y) * (turn > 0 ? 1 : -1)
            return (x: from.x, y: from.y, across: -(to.y - from.y) / length, down: (to.x - from.x) / length)
        }
        let rows = max(area.top, row(points.map(\.y).min()! - 1))..<max(area.top, min(area.bottom, row(points.map(\.y).max()! + 2)))
        let left = max(area.left, column(points.map(\.x).min()! - 1)), right = min(area.right, column(points.map(\.x).max()! + 2))
        guard left < right else { return }
        for y in rows {
            for x in left..<right {
                let inside = edges.map { (Double(x) + 0.5 - $0.x) * $0.across + (Double(y) + 0.5 - $0.y) * $0.down }.min()!
                raise(&cover[(y - area.top) * area.width + x - area.left], to: inside + 0.5)
            }
        }
    }

    private func raise(_ cover: inout UInt8, to share: Double) {
        guard share > 0 else { return }
        cover = max(cover, UInt8((min(share, 1) * 255).rounded()))
    }
}
