import Foundation

struct QRCodePicture: Sendable {
    let width: Int
    let height: Int
    let gray: [UInt8]

    init?(width: Int, height: Int, gray: [UInt8]) {
        guard width > 0, height > 0, gray.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.gray = gray
    }

    init?(width: Int, height: Int, overWhite colors: [UInt8]) {
        guard colors.count == width * height * 4 else { return nil }
        var gray = Array(repeating: UInt8(0), count: width * height)
        for index in gray.indices {
            let blue = Int(colors[index * 4]), green = Int(colors[index * 4 + 1]), red = Int(colors[index * 4 + 2])
            let whiteBehind = 255 - Int(colors[index * 4 + 3])
            gray[index] = UInt8(min(255, (blue + green * 2 + red) / 4 + whiteBehind))
        }
        self.init(width: width, height: height, gray: gray)
    }

    func shrunk(by factor: Int) -> QRCodePicture? {
        guard factor > 1 else { return self }
        let width = width / factor, height = height / factor
        var small: [UInt8] = []
        small.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0
                for row in (y * factor)..<((y + 1) * factor) {
                    let start = row * self.width + x * factor
                    for index in start..<(start + factor) { sum += Int(gray[index]) }
                }
                small.append(UInt8(sum / (factor * factor)))
            }
        }
        return QRCodePicture(width: width, height: height, gray: small)
    }

    var darkOverall: [Bool] {
        var counts = Array(repeating: 0, count: 256)
        for value in gray { counts[Int(value)] += 1 }
        let sum = counts.indices.reduce(0) { $0 + $1 * counts[$1] }
        var below = 0, belowSum = 0, limit = 127, widest = -1.0
        for value in counts.indices {
            below += counts[value]
            belowSum += value * counts[value]
            let above = gray.count - below
            guard below > 0, above > 0 else { continue }
            let gap = Double(belowSum) / Double(below) - Double(sum - belowSum) / Double(above)
            let spread = Double(below) * Double(above) * gap * gap
            guard spread > widest else { continue }
            widest = spread
            limit = value
        }
        return gray.map { Int($0) <= limit }
    }

    func darkNearby(within reach: Int) -> [Bool] {
        let row = width + 1
        var sums = Array(repeating: 0, count: row * (height + 1))
        for y in 0..<height {
            var sum = 0
            for x in 0..<width {
                sum += Int(gray[y * width + x])
                sums[(y + 1) * row + x + 1] = sums[y * row + x + 1] + sum
            }
        }
        var isDark: [Bool] = []
        isDark.reserveCapacity(gray.count)
        for y in 0..<height {
            let top = max(0, y - reach) * row, bottom = min(height, y + reach + 1) * row
            for x in 0..<width {
                let left = max(0, x - reach), right = min(width, x + reach + 1)
                let sum = sums[bottom + right] - sums[top + right] - sums[bottom + left] + sums[top + left]
                let area = (right - left) * ((bottom - top) / row)
                isDark.append(Int(gray[y * width + x]) * area * 100 < sum * 95)
            }
        }
        return isDark
    }
}

enum QRCodeReader {
    private static let comfortableSide = 1600

    static func messages(in picture: QRCodePicture) -> [String] {
        let shortest = min(picture.width, picture.height)
        let first = (max(picture.width, picture.height) + comfortableSide - 1) / comfortableSide
        var tried: Set<Int> = [], left = mostTriesInAll
        for factor in [first, max(1, first / 2), 1, first * 2, first * 3]
        where shortest / factor >= 21 && tried.insert(factor).inserted {
            guard let picture = picture.shrunk(by: factor) else { continue }
            for reach in [nil, shortest / factor / 4, shortest / factor / 16] {
                guard !Task.isCancelled else { return [] }
                let isDark = reach.map { picture.darkNearby(within: max(8, $0)) } ?? picture.darkOverall
                for marks in [isDark, isDark.map { !$0 }] {
                    let field = QRCodeField(width: picture.width, height: picture.height, marks: marks)
                    let found = messages(in: field, tries: &left)
                    if !found.isEmpty { return found }
                    guard left > 0 else { return [] }
                }
            }
        }
        return []
    }

    private static let mostTries = 150
    private static let mostTriesInAll = 600

    private static func messages(in field: QRCodeField, tries left: inout Int) -> [String] {
        let corners = field.corners()
        var used: Set<Int> = [], messages: [String] = [], tries = 0
        for square in squares(among: corners) where used.isDisjoint(with: square.corners) {
            tries += 1
            guard tries <= mostTries, left > 0 else { break }
            left -= 1
            let shape = QRCodeShape(origin: corners[square.corners[0]], right: corners[square.corners[1]],
                                    down: corners[square.corners[2]])
            guard let message = field.message(at: shape) else { continue }
            used.formUnion(square.corners)
            if !messages.contains(message) { messages.append(message) }
        }
        return messages
    }

    private struct Square {
        var corners: [Int]
        var strain: Double
    }

    private static func squares(among corners: [QRCodeCorner]) -> [Square] {
        var squares: [Square] = []
        for first in corners.indices {
            for second in corners.indices.dropFirst(first + 1) {
                for third in corners.indices.dropFirst(second + 1) {
                    if let square = square([first, second, third], in: corners) { squares.append(square) }
                }
            }
        }
        return squares.sorted { $0.strain < $1.strain }
    }

    private static func square(_ places: [Int], in corners: [QRCodeCorner]) -> Square? {
        let modules = places.map { corners[$0].module }
        guard let largest = modules.max(), let smallest = modules.min(), largest <= smallest * 1.6 else { return nil }
        let sides = (0..<3).map { index -> (length: Double, facing: [Int]) in
            let facing = [places[index], places[(index + 1) % 3], places[(index + 2) % 3]]
            return (corners[facing[1]].distance(to: corners[facing[2]]), facing)
        }.sorted { $0.length < $1.length }
        let short = sides[0].length, middle = sides[1].length, long = sides[2].length
        guard short >= 8.4 * smallest, middle <= short * 1.6 else { return nil }
        let bend = abs(long * long - short * short - middle * middle) / (long * long)
        guard bend <= 0.35 else { return nil }
        let facing = sides[2].facing, origin = corners[facing[0]], one = corners[facing[1]], other = corners[facing[2]]
        let turn = (one.x - origin.x) * (other.y - origin.y) - (one.y - origin.y) * (other.x - origin.x)
        return Square(corners: turn < 0 ? [facing[0], facing[2], facing[1]] : facing,
                      strain: largest / smallest + middle / short + bend)
    }
}

struct QRCodeCorner {
    var x: Double
    var y: Double
    var module: Double
    var count = 1

    func distance(to other: QRCodeCorner) -> Double {
        ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
    }

    mutating func add(_ other: QRCodeCorner) -> Bool {
        let reach = other.module * 1.5
        guard abs(x - other.x) <= reach, abs(y - other.y) <= reach,
              max(module, other.module) < min(module, other.module) * 1.5 else { return false }
        let total = Double(count + 1)
        x += (other.x - x) / total
        y += (other.y - y) / total
        module += (other.module - module) / total
        count += 1
        return true
    }
}

struct QRCodeShape {
    var origin: QRCodeCorner
    var right: QRCodeCorner
    var down: QRCodeCorner
    var size = 21
    var leanRight = 0.0
    var leanDown = 0.0

    func leaning(_ right: Double, _ down: Double) -> QRCodeShape {
        var shape = self
        shape.leanRight = right
        shape.leanDown = down
        return shape
    }

    func point(_ column: Double, _ row: Double) -> (x: Double, y: Double)? {
        let span = Double(size - 7), across = (column - 3.5) / span, along = (row - 3.5) / span
        let depth = 1 + leanRight * across + leanDown * along
        guard depth > 0.1 else { return nil }
        func place(_ origin: Double, _ right: Double, _ down: Double) -> Double {
            (origin + across * (right * (1 + leanRight) - origin) + along * (down * (1 + leanDown) - origin)) / depth
        }
        return (place(origin.x, right.x, down.x), place(origin.y, right.y, down.y))
    }

    func through(_ mark: (x: Double, y: Double)) -> QRCodeShape? {
        let share = Double(size - 10) / Double(size - 7)
        let rightX = share * (right.x - mark.x), rightY = share * (right.y - mark.y)
        let downX = share * (down.x - mark.x), downY = share * (down.y - mark.y)
        let restX = mark.x - origin.x - share * (right.x - origin.x) - share * (down.x - origin.x)
        let restY = mark.y - origin.y - share * (right.y - origin.y) - share * (down.y - origin.y)
        let whole = rightX * downY - rightY * downX
        guard abs(whole) > 1e-6 else { return nil }
        return leaning((restX * downY - restY * downX) / whole, (rightX * restY - rightY * restX) / whole)
    }
}
