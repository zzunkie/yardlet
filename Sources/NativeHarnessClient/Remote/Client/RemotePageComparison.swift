import Foundation

struct RemotePagePart: Equatable, Sendable {
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

    var share: Double { (right - left) * (bottom - top) }

    fileprivate func holds(_ other: RemotePagePart) -> Bool {
        left <= other.left && top <= other.top && right >= other.right && bottom >= other.bottom
    }

    fileprivate func touches(_ other: RemotePagePart) -> Bool {
        left <= other.right && other.left <= right && top <= other.bottom && other.top <= bottom
    }

    fileprivate func joined(with other: RemotePagePart) -> RemotePagePart {
        RemotePagePart(left: min(left, other.left), top: min(top, other.top),
                       right: max(right, other.right), bottom: max(bottom, other.bottom))
    }
}

extension [RemotePagePart] {
    var share: Double { reduce(0) { $0 + $1.share } }

    func grown(by parts: [RemotePagePart]) -> [RemotePagePart] {
        parts.reduce(self) { places, part in
            guard !places.contains(where: { $0.holds(part) }) else { return places }
            return places.filter { !$0.touches(part) }
                + [places.filter { $0.touches(part) }.reduce(part) { $0.joined(with: $1) }]
        }.few
    }

    private var few: [RemotePagePart] {
        guard count > RemotePageDetail.mostParts else { return self }
        let pairs = indices.flatMap { one in
            indices.dropFirst(one + 1).map { other in
                let joined = self[one].joined(with: self[other])
                return (one: one, other: other, joined: joined, added: joined.share - self[one].share - self[other].share)
            }
        }
        guard let least = pairs.min(by: { $0.added < $1.added }) else { return self }
        return (indices.filter { $0 != least.one && $0 != least.other }.map { self[$0] } + [least.joined]).few
    }
}

private struct RemotePageBox {
    var rows: Range<Int>
    var columns: Range<Int>

    var area: Int { rows.count * columns.count }

    func joined(with other: RemotePageBox) -> RemotePageBox {
        RemotePageBox(rows: min(rows.lowerBound, other.rows.lowerBound)..<max(rows.upperBound, other.rows.upperBound),
                      columns: min(columns.lowerBound, other.columns.lowerBound)..<max(columns.upperBound, other.columns.upperBound))
    }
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
    private static let gap = 8
    static let mostParts = 3

    let bytes: [UInt8]
    let width: Int
    let height: Int

    init?(bytes: [UInt8], width: Int, height: Int) {
        guard bytes.count == width * height * 4 else { return nil }
        self.bytes = bytes
        self.width = width
        self.height = height
    }

    func parts(changedSince page: RemotePageDetail) -> [RemotePagePart] {
        let oldWidth = page.width, high = Self.shared(height, page.height), wide = Self.shared(width, oldWidth)
        var changed = [Bool](repeating: false, count: high * wide)
        bytes.withUnsafeBufferPointer { new in
            page.bytes.withUnsafeBufferPointer { old in
                for row in 0..<high {
                    for column in 0..<wide
                    where Self.isChanged(new, (row * width + column) * 4, old, (row * oldWidth + column) * 4) {
                        changed[row * wide + column] = true
                    }
                }
            }
        }
        let boxes = Self.runs(0..<high) { row in (0..<wide).contains { changed[row * wide + $0] } }.flatMap { rows in
            Self.runs(0..<wide) { column in rows.contains { changed[$0 * wide + column] } }.compactMap { columns in
                let own = rows.filter { row in columns.contains { changed[row * wide + $0] } }
                return own.last.map { RemotePageBox(rows: own[0]..<($0 + 1), columns: columns) }
            }
        }
        return Self.few(boxes).map(part)
    }

    private func part(_ box: RemotePageBox) -> RemotePagePart {
        RemotePagePart(left: Double(max(box.columns.lowerBound - Self.border, 0)) / Double(width),
                       top: Double(max(box.rows.lowerBound - Self.border, 0)) / Double(height),
                       right: Double(min(box.columns.upperBound + Self.border, width)) / Double(width),
                       bottom: Double(min(box.rows.upperBound + Self.border, height)) / Double(height))
    }

    private static func runs(_ places: Range<Int>, _ isChanged: (Int) -> Bool) -> [Range<Int>] {
        places.filter(isChanged).reduce(into: []) { runs, place in
            if let last = runs.last, place - last.upperBound < gap {
                runs[runs.count - 1] = last.lowerBound..<(place + 1)
            } else {
                runs.append(place..<(place + 1))
            }
        }
    }

    private static func few(_ boxes: [RemotePageBox]) -> [RemotePageBox] {
        var boxes = boxes
        while boxes.count > mostParts {
            let joined = (1..<boxes.count).map { place in
                let both = boxes[place - 1].joined(with: boxes[place])
                return (place: place, both: both, added: both.area - boxes[place - 1].area - boxes[place].area)
            }
            guard let least = joined.min(by: { $0.added < $1.added }) else { break }
            boxes[least.place - 1] = least.both
            boxes.remove(at: least.place)
        }
        return boxes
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
