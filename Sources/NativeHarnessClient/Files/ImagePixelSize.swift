import Foundation

struct ImagePixelSize: Equatable, Sendable {
    var width: Int
    var height: Int

    static let headLength = 512 * 1024

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    init?(head: Data) {
        let bytes = [UInt8](head.prefix(Self.headLength))
        guard let size = Self.png(bytes) ?? Self.gif(bytes) ?? Self.bmp(bytes) ?? Self.webP(bytes) ?? Self.jpeg(bytes),
              size.width > 0, size.height > 0 else { return nil }
        self = size
    }

    private static func big(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int? {
        guard at >= 0, at + count <= bytes.count else { return nil }
        return bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }

    private static func little(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int? {
        guard at >= 0, at + count <= bytes.count else { return nil }
        return bytes[at..<at + count].reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    private static func starts(_ bytes: [UInt8], _ text: String, at: Int = 0) -> Bool {
        bytes.dropFirst(at).starts(with: Array(text.utf8))
    }

    private static func png(_ bytes: [UInt8]) -> Self? {
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]), starts(bytes, "IHDR", at: 12),
              let width = big(bytes, 16, 4), let height = big(bytes, 20, 4) else { return nil }
        return Self(width: width, height: height)
    }

    private static func gif(_ bytes: [UInt8]) -> Self? {
        guard starts(bytes, "GIF8"), let width = little(bytes, 6, 2), let height = little(bytes, 8, 2) else { return nil }
        return Self(width: width, height: height)
    }

    private static func bmp(_ bytes: [UInt8]) -> Self? {
        guard starts(bytes, "BM"), let header = little(bytes, 14, 4), header >= 40,
              let width = little(bytes, 18, 4), let height = little(bytes, 22, 4) else { return nil }
        let signed = Int(Int32(truncatingIfNeeded: height))
        return Self(width: Int(Int32(truncatingIfNeeded: width)), height: abs(signed))
    }

    private static func webP(_ bytes: [UInt8]) -> Self? {
        guard starts(bytes, "RIFF"), starts(bytes, "WEBP", at: 8) else { return nil }
        if starts(bytes, "VP8X", at: 12), let width = little(bytes, 24, 3), let height = little(bytes, 27, 3) {
            return Self(width: width + 1, height: height + 1)
        }
        if starts(bytes, "VP8L", at: 12), let packed = little(bytes, 21, 4) {
            return Self(width: packed & 0x3FFF + 1, height: packed >> 14 & 0x3FFF + 1)
        }
        guard starts(bytes, "VP8 ", at: 12), let width = little(bytes, 26, 2), let height = little(bytes, 28, 2) else { return nil }
        return Self(width: width & 0x3FFF, height: height & 0x3FFF)
    }

    private static func jpeg(_ bytes: [UInt8]) -> Self? {
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var at = 2
        var turned = false
        while let marker = big(bytes, at, 2), marker & 0xFF00 == 0xFF00 {
            let kind = marker & 0xFF
            if kind == 0xFF || kind == 0x01 || (0xD0...0xD8).contains(kind) {
                at += kind == 0xFF ? 1 : 2
                continue
            }
            guard let length = big(bytes, at + 2, 2), length >= 2 else { return nil }
            if kind == 0xE1, isTurned(bytes, exif: at + 4) { turned = true }
            if (0xC0...0xCF).contains(kind), ![0xC4, 0xC8, 0xCC].contains(kind) {
                guard let height = big(bytes, at + 5, 2), let width = big(bytes, at + 7, 2) else { return nil }
                return turned ? Self(width: height, height: width) : Self(width: width, height: height)
            }
            at += 2 + length
        }
        return nil
    }

    private static func isTurned(_ bytes: [UInt8], exif start: Int) -> Bool {
        guard starts(bytes, "Exif", at: start) else { return false }
        let tiff = start + 6
        let read = starts(bytes, "II", at: tiff) ? little : big
        guard let offset = read(bytes, tiff + 4, 4), let count = read(bytes, tiff + offset, 2) else { return false }
        for index in 0..<min(count, 64) {
            let entry = tiff + offset + 2 + index * 12
            guard read(bytes, entry, 2) == 0x0112 else { continue }
            return (5...8).contains(read(bytes, entry + 8, 2) ?? 1)
        }
        return false
    }

    func fitting(width limit: Int, height heightLimit: Int) -> Self {
        let factor = min(1, Double(limit) / Double(width), Double(heightLimit) / Double(height))
        return Self(width: max(1, Int((Double(width) * factor).rounded())), height: max(1, Int((Double(height) * factor).rounded())))
    }
}
