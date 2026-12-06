import Foundation

struct MailReadBuffer {
    private var bytes: [UInt8] = []
    private var start = 0
    private var scanned = 0

    var count: Int { bytes.count - start }

    mutating func append(_ data: Data) {
        bytes.append(contentsOf: data)
    }

    mutating func takeLine() -> [UInt8]? {
        var index = max(start, scanned)
        while index < bytes.count {
            if bytes[index] == 0x0A {
                let end = index > start && bytes[index - 1] == 0x0D ? index - 1 : index
                let line = Array(bytes[start..<end])
                consume(upTo: index + 1)
                return line
            }
            index += 1
        }
        scanned = index
        return nil
    }

    mutating func take(_ count: Int) -> [UInt8]? {
        guard self.count >= count else { return nil }
        let taken = Array(bytes[start..<start + count])
        consume(upTo: start + count)
        return taken
    }

    mutating func removeAll() {
        bytes.removeAll()
        start = 0
        scanned = 0
    }

    private mutating func consume(upTo index: Int) {
        start = index
        scanned = index
        if start == bytes.count {
            bytes.removeAll(keepingCapacity: true)
            start = 0
            scanned = 0
        } else if start > 64 * 1024, start > bytes.count / 2 {
            bytes.removeSubrange(0..<start)
            start = 0
            scanned = 0
        }
    }
}

enum MailWireText {
    static func crlfLines(_ message: Data, dotStuffed: Bool = false) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(message.count + message.count / 40 + 8)
        var atLineStart = true
        var previous: UInt8 = 0
        for byte in message {
            defer { previous = byte }
            switch byte {
            case 0x0A:
                if previous != 0x0D { out += [0x0D, 0x0A] }
                atLineStart = true
            case 0x0D:
                out += [0x0D, 0x0A]
                atLineStart = true
            default:
                if dotStuffed, atLineStart, byte == 0x2E { out.append(0x2E) }
                out.append(byte)
                atLineStart = false
            }
        }
        return out
    }
}
