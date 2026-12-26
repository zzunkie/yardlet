import Foundation

struct QRCodeGrid {
    let size: Int
    private let modules: [Bool]
    private var version: Int { (size - 17) / 4 }

    init?(size: Int, modules: [Bool]) {
        guard (21...177).contains(size), size % 4 == 1, modules.count == size * size else { return nil }
        self.size = size
        self.modules = modules
    }

    var transposed: QRCodeGrid? {
        var turned: [Bool] = []
        turned.reserveCapacity(modules.count)
        for y in 0..<size {
            for x in 0..<size { turned.append(isDark(y, x)) }
        }
        return QRCodeGrid(size: size, modules: turned)
    }

    var message: String? { data.flatMap { QRCodeWords.text(in: $0, version: version) } }

    private func isDark(_ x: Int, _ y: Int) -> Bool { modules[y * size + x] }

    private struct Format {
        var level: Int
        var mask: Int
    }

    private var format: Format? {
        var first = 0, second = 0
        for bit in 0..<15 {
            let here: (x: Int, y: Int) = switch bit {
            case 0..<6: (8, bit)
            case 6, 7: (8, bit + 1)
            case 8: (7, 8)
            default: (14 - bit, 8)
            }
            if isDark(here.x, here.y) { first |= 1 << bit }
            if bit < 8 ? isDark(size - 1 - bit, 8) : isDark(8, size - 15 + bit) { second |= 1 << bit }
        }
        var closest: Int?
        var least = 4
        for value in 0..<32 {
            var rest = value
            for _ in 0..<10 { rest = rest << 1 ^ (rest >> 9) * 0x537 }
            let code = (value << 10 | rest) ^ 0x5412
            for read in [first, second] where (read ^ code).nonzeroBitCount < least {
                least = (read ^ code).nonzeroBitCount
                closest = value
            }
        }
        guard let closest, let level = [1, 0, 3, 2].firstIndex(of: closest >> 3) else { return nil }
        return Format(level: level, mask: closest & 7)
    }

    private var data: [UInt8]? {
        guard let format else { return nil }
        let words = codewords(mask: format.mask)
        let count = Self.blockCounts[format.level][version - 1], check = Self.checkWords[format.level][version - 1]
        let plain = words.count / count - check, firstLong = count - words.count % count
        var blocks = Array(repeating: [UInt8](), count: count)
        var next = 0
        for index in 0..<(plain + 1 + check) {
            for block in 0..<count where index != plain || block >= firstLong {
                blocks[block].append(words[next])
                next += 1
            }
        }
        var data: [UInt8] = []
        for block in blocks {
            guard let repaired = QRCodeWords.repaired(block, check: check) else { return nil }
            data += repaired.dropLast(check)
        }
        return data
    }

    private func codewords(mask: Int) -> [UInt8] {
        let isFixed = fixedModules()
        var words: [UInt8] = []
        var word: UInt8 = 0, bits = 0, right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            let isUpward = (right + 1) & 2 == 0
            for step in 0..<size {
                let y = isUpward ? size - 1 - step : step
                for x in [right, right - 1] where !isFixed[y * size + x] {
                    word = word << 1 | (isDark(x, y) != Self.flips(mask, x, y) ? 1 : 0)
                    bits += 1
                    guard bits == 8 else { continue }
                    words.append(word)
                    word = 0
                    bits = 0
                }
            }
            right -= 2
        }
        return words
    }

    private func fixedModules() -> [Bool] {
        var isFixed = Array(repeating: false, count: size * size)
        func fix(_ columns: Range<Int>, _ rows: Range<Int>) {
            for y in rows {
                for x in columns { isFixed[y * size + x] = true }
            }
        }
        fix(6..<7, 0..<size)
        fix(0..<size, 6..<7)
        fix(0..<9, 0..<9)
        fix((size - 8)..<size, 0..<9)
        fix(0..<9, (size - 8)..<size)
        if version >= 7 {
            fix((size - 11)..<(size - 8), 0..<6)
            fix(0..<6, (size - 11)..<(size - 8))
        }
        let centers = alignmentCenters, last = size - 7
        for x in centers {
            for y in centers where !(x == 6 && (y == 6 || y == last)) && !(x == last && y == 6) {
                fix((x - 2)..<(x + 3), (y - 2)..<(y + 3))
            }
        }
        return isFixed
    }

    private var alignmentCenters: [Int] {
        guard version > 1 else { return [] }
        let count = version / 7 + 2
        let step = version == 32 ? 26 : (version * 4 + count * 2 + 1) / (count * 2 - 2) * 2
        return [6] + (0..<(count - 1)).reversed().map { size - 7 - $0 * step }
    }

    private static func flips(_ mask: Int, _ x: Int, _ y: Int) -> Bool {
        switch mask {
        case 0: (x + y) % 2 == 0
        case 1: y % 2 == 0
        case 2: x % 3 == 0
        case 3: (x + y) % 3 == 0
        case 4: (x / 3 + y / 2) % 2 == 0
        case 5: x * y % 6 == 0
        case 6: (x * y % 2 + x * y % 3) % 2 == 0
        default: ((x + y) % 2 + x * y % 3) % 2 == 0
        }
    }

    private static let checkWords = [
        [7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28,
         28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
         26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
        [13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30,
         28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28,
         30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30]
    ]

    private static let blockCounts = [
        [1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8,
         8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
        [1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
         17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
        [1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20,
         23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
        [1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25,
         25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81]
    ]
}
