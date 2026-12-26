import Foundation

enum QRCodeWords {
    static func repaired(_ block: [UInt8], check: Int) -> [UInt8]? {
        let words = block.map(Int.init)
        let syndromes = syndromes(of: words, check: check)
        guard syndromes.contains(where: { $0 != 0 }) else { return block }
        guard let locator = locator(of: syndromes) else { return nil }
        var evaluator = Array(repeating: 0, count: check)
        for index in 0..<check {
            for part in 0...min(index, locator.count - 1) {
                evaluator[index] ^= Field.product(locator[part], syndromes[index - part])
            }
        }
        var fixed = words
        var found = 0
        for place in words.indices {
            let inverse = Field.powers[(255 - place % 255) % 255]
            guard value(of: locator, at: inverse) == 0 else { continue }
            var slope = 0
            for part in stride(from: 1, to: locator.count, by: 2) {
                slope ^= Field.product(locator[part], Field.powers[Field.logarithms[inverse] * (part - 1) % 255])
            }
            guard slope != 0 else { return nil }
            let change = Field.quotient(value(of: evaluator, at: inverse), slope)
            fixed[words.count - 1 - place] ^= Field.product(change, Field.powers[place % 255])
            found += 1
        }
        guard found == locator.count - 1, !Self.syndromes(of: fixed, check: check).contains(where: { $0 != 0 }) else { return nil }
        return fixed.map { UInt8(truncatingIfNeeded: $0) }
    }

    private static func syndromes(of words: [Int], check: Int) -> [Int] {
        (0..<check).map { power in words.reduce(0) { Field.product($0, Field.powers[power]) ^ $1 } }
    }

    private static func locator(of syndromes: [Int]) -> [Int]? {
        var locator = [1], earlier = [1]
        var length = 0, gap = 1, last = 1
        for index in syndromes.indices {
            var difference = syndromes[index]
            for part in 1..<max(1, min(length + 1, locator.count)) {
                difference ^= Field.product(locator[part], syndromes[index - part])
            }
            guard difference != 0 else {
                gap += 1
                continue
            }
            let scale = Field.quotient(difference, last), old = locator
            while locator.count < earlier.count + gap { locator.append(0) }
            for part in earlier.indices { locator[part + gap] ^= Field.product(scale, earlier[part]) }
            if 2 * length <= index {
                length = index + 1 - length
                earlier = old
                last = difference
                gap = 1
            } else {
                gap += 1
            }
        }
        while locator.count > 1, locator.last == 0 { locator.removeLast() }
        return locator.count - 1 == length && length * 2 <= syndromes.count ? locator : nil
    }

    private static func value(of polynomial: [Int], at point: Int) -> Int {
        polynomial.reversed().reduce(0) { Field.product($0, point) ^ $1 }
    }

    private enum Field {
        static let powers: [Int] = {
            var powers: [Int] = []
            var value = 1
            for _ in 0..<255 {
                powers.append(value)
                value <<= 1
                if value > 255 { value ^= 0x11D }
            }
            return powers + powers
        }()

        static let logarithms: [Int] = {
            var logarithms = Array(repeating: 0, count: 256)
            for power in 0..<255 { logarithms[powers[power]] = power }
            return logarithms
        }()

        static func product(_ first: Int, _ second: Int) -> Int {
            first == 0 || second == 0 ? 0 : powers[logarithms[first] + logarithms[second]]
        }

        static func quotient(_ first: Int, _ second: Int) -> Int {
            first == 0 ? 0 : powers[logarithms[first] + 255 - logarithms[second]]
        }
    }

    static func text(in data: [UInt8], version: Int) -> String? {
        var reader = BitReader(data: data)
        let size = version < 10 ? 0 : version < 27 ? 1 : 2
        var bytes: [UInt8] = []
        reading: while let mode = reader.read(4) {
            switch mode {
            case 0: break reading
            case 1:
                guard let count = reader.read([10, 12, 14][size]), let digits = reader.digits(count) else { return nil }
                bytes += digits
            case 2:
                guard let count = reader.read([9, 11, 13][size]), let letters = reader.letters(count) else { return nil }
                bytes += letters
            case 4:
                guard let count = reader.read([8, 16, 16][size]), let read = reader.bytes(count) else { return nil }
                bytes += read
            case 7:
                guard let first = reader.read(8), reader.read(first < 0x80 ? 0 : first < 0xC0 ? 8 : 16) != nil else { return nil }
            case 3: guard reader.read(16) != nil else { return nil }
            case 5: continue
            case 9: guard reader.read(8) != nil else { return nil }
            default: return nil
            }
        }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1)
    }

    private struct BitReader {
        let data: [UInt8]
        private var place = 0

        init(data: [UInt8]) {
            self.data = data
        }

        mutating func read(_ count: Int) -> Int? {
            guard place + count <= data.count * 8 else { return nil }
            var value = 0
            for _ in 0..<count {
                value = value << 1 | Int(data[place >> 3] >> UInt8(7 - place & 7) & 1)
                place += 1
            }
            return value
        }

        mutating func digits(_ count: Int) -> [UInt8]? {
            var digits: [UInt8] = [], left = count
            while left > 0 {
                let part = min(3, left)
                guard let value = read(part * 3 + 1), value < [10, 100, 1000][part - 1] else { return nil }
                for unit in [100, 10, 1].suffix(part) { digits.append(UInt8(48 + value / unit % 10)) }
                left -= part
            }
            return digits
        }

        mutating func letters(_ count: Int) -> [UInt8]? {
            var letters: [UInt8] = [], left = count
            while left > 0 {
                let isPair = left > 1
                guard let value = read(isPair ? 11 : 6), value < (isPair ? 2025 : 45) else { return nil }
                if isPair { letters.append(Self.letters[value / 45]) }
                letters.append(Self.letters[value % 45])
                left -= isPair ? 2 : 1
            }
            return letters
        }

        mutating func bytes(_ count: Int) -> [UInt8]? {
            var bytes: [UInt8] = []
            for _ in 0..<count {
                guard let byte = read(8) else { return nil }
                bytes.append(UInt8(byte))
            }
            return bytes
        }

        private static let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:".utf8)
    }
}
