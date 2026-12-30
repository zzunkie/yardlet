import Foundation

enum TerminalEscapes {
    static func stripped(_ text: String) -> String {
        guard text.utf8.contains(0x1B) else { return text }
        var text = text
        return text.withUTF8 { bytes in
            var kept: [UInt8] = []
            kept.reserveCapacity(bytes.count)
            var index = 0
            while index < bytes.count {
                if bytes[index] == 0x1B {
                    index = end(ofSequenceAt: index, in: bytes)
                } else {
                    kept.append(bytes[index])
                    index += 1
                }
            }
            return String(decoding: kept, as: UTF8.self)
        }
    }

    static func plain(_ text: String) -> String {
        stripped(text).replacingOccurrences(of: #"[[\p{Cc}\p{Cf}]&&[^\s]]"#, with: "", options: .regularExpression)
    }

    private static func end(ofSequenceAt start: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var index = start + 1
        guard index < bytes.count else { return bytes.count }
        switch bytes[index] {
        case UInt8(ascii: "["):
            index += 1
            while index < bytes.count, (0x20...0x3F).contains(bytes[index]) { index += 1 }
            guard index < bytes.count else { return bytes.count }
            return (0x40...0x7E).contains(bytes[index]) ? index + 1 : index
        case UInt8(ascii: "]"):
            return endOfCommand(at: start, in: bytes)
        case 0x20...0x2F:
            while index < bytes.count, (0x20...0x2F).contains(bytes[index]) { index += 1 }
            guard index < bytes.count else { return bytes.count }
            return (0x30...0x7E).contains(bytes[index]) ? index + 1 : index
        case 0x30...0x7E:
            return index + 1
        default:
            return index
        }
    }

    private static func endOfCommand(at start: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var index = start + 2
        while index < bytes.count {
            switch bytes[index] {
            case 0x07: return index + 1
            case 0x0A, 0x0D: return start + 2
            case 0x1B:
                guard index + 1 < bytes.count else { return bytes.count }
                return bytes[index + 1] == UInt8(ascii: "\\") ? index + 2 : index
            default: index += 1
            }
        }
        return bytes.count
    }
}
