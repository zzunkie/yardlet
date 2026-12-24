import Foundation

struct QRCodeField {
    let width: Int
    let height: Int
    let marks: [Bool]

    private static let mostCorners = 24

    private func isDark(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && marks[y * width + x]
    }

    private func isDark(_ point: (x: Double, y: Double)?) -> Bool {
        guard let point, point.x >= 0, point.y >= 0, point.x < Double(width), point.y < Double(height) else { return false }
        return marks[Int(point.y) * width + Int(point.x)]
    }

    func corners() -> [QRCodeCorner] {
        let step = max(1, min(width, height) / 600)
        var found: [QRCodeCorner] = []
        for y in stride(from: step / 2, to: height, by: step) {
            var runs = [0, 0, 0, 0, 0]
            var wasDark = false
            for x in 0...width {
                let isDark = isDark(x, y)
                if isDark == wasDark {
                    runs[4] += 1
                    continue
                }
                if wasDark, Self.isCorner(runs), let corner = corner(atX: x - runs[4] - runs[3] - (runs[2] + 1) / 2, y, runs) {
                    if !found.indices.contains(where: { found[$0].add(corner) }) { found.append(corner) }
                }
                runs.removeFirst()
                runs.append(1)
                wasDark = isDark
            }
        }
        let sure = found.filter { $0.count > 1 && Double($0.count * step) >= $0.module }
        return Array((sure.count >= 3 ? sure : found).sorted { $0.count > $1.count }.prefix(Self.mostCorners))
    }

    private func corner(atX x: Int, _ y: Int, _ runs: [Int]) -> QRCodeCorner? {
        let width = runs.reduce(0, +)
        func isAlike(_ total: Int) -> Bool { abs(total - width) * 5 < width * 2 }
        guard let down = crossing(x, y, 0, 1, within: width), isAlike(down.total) else { return nil }
        let middleY = Double(y) + 0.5 + down.middle
        guard let across = crossing(x, Int(middleY), 1, 0, within: width), isAlike(across.total) else { return nil }
        let middleX = Double(x) + 0.5 + across.middle
        let isSquare = [1, -1].contains { crossing(Int(middleX), Int(middleY), 1, $0, within: width, slack: 0.75) != nil }
        guard isSquare else { return nil }
        return QRCodeCorner(x: middleX, y: middleY, module: Double(across.total + down.total) / 14)
    }

    private func crossing(_ x: Int, _ y: Int, _ stepX: Int, _ stepY: Int, within limit: Int, slack: Double = 0.5)
        -> (total: Int, middle: Double)? {
        guard isDark(x, y) else { return nil }
        func arm(_ sign: Int, from start: Int) -> [Int] {
            var runs = [0, 0, 0]
            var column = x + stepX * sign * start, row = y + stepY * sign * start
            for part in runs.indices {
                while column >= 0, row >= 0, column < width, row < height, isDark(column, row) == (part != 1), runs[part] <= limit {
                    runs[part] += 1
                    column += stepX * sign
                    row += stepY * sign
                }
            }
            return runs
        }
        let back = arm(-1, from: 0), ahead = arm(1, from: 1)
        let runs = [back[2], back[1], back[0] + ahead[0], ahead[1], ahead[2]]
        guard Self.isCorner(runs, slack: slack) else { return nil }
        return (runs.reduce(0, +), Double(ahead[0] - back[0] + 1) / 2)
    }

    private static func isCorner(_ runs: [Int], slack: Double = 0.5) -> Bool {
        let total = runs.reduce(0, +)
        guard total >= 7, !runs.contains(0) else { return false }
        let module = Double(total) / 7
        return zip(runs, [1.0, 1, 3, 1, 1]).allSatisfy { abs(module * $1 - Double($0)) < module * slack * $1 }
    }

    func message(at shape: QRCodeShape) -> String? {
        let edge = shape.origin.distance(to: shape.right), other = shape.origin.distance(to: shape.down)
        guard edge > 0, other > 0 else { return nil }
        let slope = max(abs(shape.right.x - shape.origin.x), abs(shape.right.y - shape.origin.y)) / edge
        let module = (shape.origin.module + shape.right.module + shape.down.module) / 3 * slope
        let version = Int(min(41, max(0, (((edge + other) / 2 / module - 10) / 4).rounded())))
        let reach = 1 + version / 8
        let fits = (max(1, version - reach)...max(1, min(40, version + reach))).compactMap { version -> Fit? in
            var shape = shape
            shape.size = version * 4 + 17
            return fit(shape)
        }.sorted { $0.score > $1.score }
        for fit in fits.prefix(3) {
            for shape in [fit.shape.size > 21 ? marked(fit.shape) : nil, fit.shape, fit.shape.leaning(0, 0)].compactMap({ $0 }) {
                guard let grid = grid(shape) else { continue }
                if let message = grid.message ?? grid.transposed?.message { return message }
            }
        }
        return nil
    }

    private struct Fit {
        var shape: QRCodeShape
        var score: Double
    }

    private func fit(_ shape: QRCodeShape) -> Fit? {
        let guess = pow(shape.origin.module / shape.down.module, 2.0 / 3) - 1
        let guesses = abs(guess) > 0.03 ? [guess, 0] : [0, guess]
        return guesses.lazy.compactMap { fit(shape, leaningDown: $0) }.first
    }

    private func fit(_ shape: QRCodeShape, leaningDown guess: Double) -> Fit? {
        guard let across = lean(shape.size, { shape.leaning($0, guess) }, { ($0, 6.5) }),
              let along = lean(shape.size, { shape.leaning(across.value, $0) }, { (6.5, $0) }) else { return nil }
        return Fit(shape: shape.leaning(across.value, along.value), score: across.score + along.score)
    }

    private func lean(_ size: Int, _ leaning: (Double) -> QRCodeShape, _ place: (Double) -> (Double, Double))
        -> (value: Double, score: Double)? {
        let span = size - 7, all = size - 16
        var best = all * 78 / 100 + 1, sum = 0.0, count = 0
        for step in (-span / 2)...(span / 2) {
            let value = Double(step) / Double(span), shape = leaning(value)
            var score = 0
            for module in 8..<(size - 8) {
                let (column, row) = place(Double(module) + 0.5)
                if isDark(shape.point(column, row)) == (module % 2 == 0) { score += 1 }
            }
            if score > best {
                best = score
                sum = 0
                count = 0
            }
            guard score == best else { continue }
            sum += value
            count += 1
        }
        return count == 0 ? nil : (sum / Double(count), Double(best) / Double(all))
    }

    private func marked(_ shape: QRCodeShape) -> QRCodeShape? {
        let middle = Double(shape.size) - 6.5, steps = max(3, shape.size / 20) * 2
        var best = 22, places: [(column: Double, row: Double)] = []
        for down in -steps...steps {
            for right in -steps...steps {
                let column = middle + Double(right) / 2, row = middle + Double(down) / 2
                let score = markScore(shape, column, row)
                if score > best {
                    best = score
                    places = []
                }
                if score == best { places.append((column, row)) }
            }
        }
        func distance(_ place: (column: Double, row: Double)) -> Double {
            (place.column - middle) * (place.column - middle) + (place.row - middle) * (place.row - middle)
        }
        guard let nearest = places.min(by: { distance($0) < distance($1) }) else { return nil }
        let group = places.filter { abs($0.column - nearest.column) <= 1 && abs($0.row - nearest.row) <= 1 }
        let column = group.reduce(0) { $0 + $1.column } / Double(group.count)
        let row = group.reduce(0) { $0 + $1.row } / Double(group.count)
        return shape.point(column, row).flatMap(shape.through)
    }

    private func markScore(_ shape: QRCodeShape, _ column: Double, _ row: Double) -> Int {
        var score = 0
        for down in -2...2 {
            for right in -2...2 {
                let isRing = max(abs(right), abs(down)) == 1
                if isDark(shape.point(column + Double(right), row + Double(down))) != isRing { score += 1 }
            }
        }
        return score
    }

    private static let samples = [(0.5, 0.5), (0.3, 0.5), (0.7, 0.5), (0.5, 0.3), (0.5, 0.7)]

    private func grid(_ shape: QRCodeShape) -> QRCodeGrid? {
        var modules: [Bool] = []
        modules.reserveCapacity(shape.size * shape.size)
        for row in 0..<shape.size {
            for column in 0..<shape.size {
                var votes = 0
                for sample in Self.samples {
                    guard let point = shape.point(Double(column) + sample.0, Double(row) + sample.1) else { return nil }
                    if isDark(point) { votes += 1 }
                }
                modules.append(votes > 2)
            }
        }
        return QRCodeGrid(size: shape.size, modules: modules)
    }
}
