import Foundation

struct EditableFileText: Equatable, Sendable {
    static let characterLimit = 400_000
    static let lineLimit = 3_000
    static let lineLengthLimit = 20_000
    private static let breaksOfTheBox: [Unicode.Scalar] = ["\u{0B}", "\u{0C}", "\u{2028}", "\u{2029}"]

    let shown: String
    let lineCount: Int
    private let lineEnd: String
    private let softBreaks: [Unicode.Scalar]

    init?(_ source: String) {
        var pairs = 0, single = 0, last: UInt8 = 0
        var bytes: [UInt8] = []
        bytes.reserveCapacity(source.utf8.count)
        for byte in source.utf8 {
            if byte == 10 {
                if last == 13 {
                    pairs += 1
                } else {
                    single += 1
                    bytes.append(13)
                }
            } else {
                guard last != 13 else { return nil }
                bytes.append(byte)
            }
            last = byte
        }
        guard last != 13, pairs == 0 || single == 0, pairs + single < Self.lineLimit, bytes.count <= Self.characterLimit,
              !Self.hasLongLine(source) else { return nil }
        shown = String(decoding: bytes, as: UTF8.self)
        lineCount = pairs + single + 1
        lineEnd = pairs > 0 ? "\r\n" : "\n"
        softBreaks = Self.breaksOfTheBox.filter { !source.unicodeScalars.contains($0) }
    }

    func shown(in box: String) -> String {
        let words = box.hasSuffix("\r") ? box.dropLast() : box[...]
        guard words.utf8.contains(where: { $0 == 0x0B || $0 == 0x0C || $0 == 0xE2 }),
              words.unicodeScalars.contains(where: softBreaks.contains) else { return String(words) }
        return String(String.UnicodeScalarView(words.unicodeScalars.map { softBreaks.contains($0) ? "\r" : $0 }))
    }

    func source(from edited: String) -> String {
        var bytes: [UInt8] = [], last: UInt8 = 0
        bytes.reserveCapacity(edited.utf8.count)
        for byte in edited.utf8 {
            if byte == 13 || byte == 10 && last != 13 {
                bytes.append(contentsOf: lineEnd.utf8)
            } else if byte != 10 {
                bytes.append(byte)
            }
            last = byte
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func isTooLong(_ document: WorkspaceFileDocument) -> Bool {
        document.lineStarts.count > lineLimit || document.text.utf8.count > characterLimit || hasLongLine(document.text)
    }

    private static func hasLongLine(_ text: String) -> Bool {
        var length = 0
        for byte in text.utf8 {
            length = byte == 10 ? 0 : length + 1
            if length > lineLengthLimit { return true }
        }
        return false
    }

    static func lineCount(of edited: String) -> Int {
        edited.utf8.reduce(1) { $1 == 13 ? $0 + 1 : $0 }
    }
}
