import Foundation

struct RemotePagePart: Equatable, Sendable {
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

    var share: Double { (right - left) * (bottom - top) }
}

struct RemotePageGrid: Hashable, Sendable {
    private static let side = 8

    let columns: Int
    let rows: Int

    static func pair(_ one: (width: Int, height: Int), _ other: (width: Int, height: Int)) -> (RemotePageGrid, RemotePageGrid) {
        let columns = counts(one.width, other.width), rows = counts(one.height, other.height)
        return (RemotePageGrid(columns: columns.one, rows: rows.one), RemotePageGrid(columns: columns.other, rows: rows.other))
    }

    private static func counts(_ one: Int, _ other: Int) -> (one: Int, other: Int) {
        let usual = max((one + side - 1) / side, 1)
        guard one != other, one > 0 else { return (usual, usual) }
        var best = (one: usual, other: usual, error: Double.infinity)
        for count in max(usual * 4 / 5, 1)...(usual * 5 / 4) {
            let exact = Double(other) * Double(count) / Double(one), error = abs(exact - exact.rounded())
            if error < best.error { best = (count, max(Int(exact.rounded()), 1), error) }
        }
        return (best.one, best.other)
    }
}

struct RemotePageDetail: Sendable {
    private static let leastLight = 10
    private static let leastColor = 40
    private static let border = 2

    let bytes: [UInt8]
    let width: Int
    let height: Int

    init?(bytes: [UInt8], width: Int, height: Int) {
        guard bytes.count == width * height * 4 else { return nil }
        self.bytes = bytes
        self.width = width
        self.height = height
    }

    func part(changedSince page: RemotePageDetail) -> RemotePagePart? {
        let oldWidth = page.width, oldHeight = page.height
        var columns = (first: width, last: -1), rows = (first: height, last: -1)
        bytes.withUnsafeBufferPointer { new in
            page.bytes.withUnsafeBufferPointer { old in
                for row in 0..<Self.shared(height, oldHeight) {
                    for column in 0..<Self.shared(width, oldWidth)
                    where Self.isChanged(new, (row * width + column) * 4, old, (row * oldWidth + column) * 4) {
                        columns = (min(columns.first, column), max(columns.last, column))
                        rows = (min(rows.first, row), max(rows.last, row))
                    }
                }
            }
        }
        guard columns.last >= 0 else { return nil }
        return RemotePagePart(left: Double(max(columns.first - Self.border, 0)) / Double(width),
                              top: Double(max(rows.first - Self.border, 0)) / Double(height),
                              right: Double(min(columns.last + 1 + Self.border, width)) / Double(width),
                              bottom: Double(min(rows.last + 1 + Self.border, height)) / Double(height))
    }

    private static func shared(_ one: Int, _ other: Int) -> Int { one == other ? one : max(min(one, other) - 1, 0) }

    private static func isChanged(_ new: UnsafeBufferPointer<UInt8>, _ place: Int,
                                  _ old: UnsafeBufferPointer<UInt8>, _ oldPlace: Int) -> Bool {
        let blue = Int(new[place]) - Int(old[oldPlace]), green = Int(new[place + 1]) - Int(old[oldPlace + 1])
        let red = Int(new[place + 2]) - Int(old[oldPlace + 2])
        let light = (114 * blue + 587 * green + 299 * red) / 1_000
        return abs(light) >= leastLight || abs(blue - light) >= leastColor || abs(red - light) >= leastColor
    }
}

enum RemotePictureGrade {
    static func isCoarser(_ steps: Int, than shown: Int) -> Bool { steps * 20 > shown * 21 }

    static func steps(in picture: Data) -> Int? {
        picture.withUnsafeBytes { bytes in
            guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
            var place = 2
            while place + 4 <= bytes.count, bytes[place] == 0xFF {
                let marker = bytes[place + 1]
                if marker == 0xFF {
                    place += 1
                    continue
                }
                let end = place + 2 + Int(bytes[place + 2]) << 8 + Int(bytes[place + 3])
                guard marker != 0xDA, end >= place + 4, end <= bytes.count else { return nil }
                if marker == 0xDB, let steps = lightSteps(in: bytes, from: place + 4, to: end) { return steps }
                place = end
            }
            return nil
        }
    }

    private static func lightSteps(in bytes: UnsafeRawBufferPointer, from start: Int, to end: Int) -> Int? {
        var table = start
        while table < end {
            let bytesEach = bytes[table] >> 4 == 0 ? 1 : 2, next = table + 1 + 64 * bytesEach
            guard next <= end else { return nil }
            if bytes[table] & 0x0F == 0 {
                return stride(from: table + 1, to: next, by: bytesEach).reduce(0) { sum, place in
                    sum + (bytesEach == 1 ? Int(bytes[place]) : Int(bytes[place]) << 8 + Int(bytes[place + 1]))
                }
            }
            table = next
        }
        return nil
    }
}
