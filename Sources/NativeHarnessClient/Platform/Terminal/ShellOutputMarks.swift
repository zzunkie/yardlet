import Foundation

struct ShellOutputMarks {
    enum Event: Equatable {
        case output([UInt8])
        case mark(Character, status: Int32?)
    }

    static let introducer: [UInt8] = Array("\u{1B}]6973;".utf8)
    private static let longestBody = 64
    let nonce: String
    private var pending: [UInt8] = []

    init(nonce: String) {
        self.nonce = nonce
    }

    mutating func feed(_ bytes: ArraySlice<UInt8>) -> [Event] {
        pending.append(contentsOf: bytes)
        let introducer = Self.introducer
        var events: [Event] = []
        var plainStart = 0
        var index = 0
        scan: while index < pending.count {
            guard pending[index] == 0x1B else { index += 1; continue }
            let available = min(pending.count - index, introducer.count)
            guard pending[index..<(index + available)].elementsEqual(introducer.prefix(available)) else {
                index += 1
                continue
            }
            guard available == introducer.count else { break scan }
            let bodyStart = index + introducer.count
            let searchEnd = min(pending.count, bodyStart + Self.longestBody)
            guard let bell = pending[bodyStart..<searchEnd].firstIndex(of: 0x07) else {
                if searchEnd < bodyStart + Self.longestBody { break scan }
                index += 1
                continue
            }
            let fields = String(decoding: pending[bodyStart..<bell], as: UTF8.self).split(separator: ";")
            guard fields.count >= 2, fields[0].count == 1, fields[1] == nonce, let kind = fields[0].first else {
                index += 1
                continue
            }
            if plainStart < index { events.append(.output(Array(pending[plainStart..<index]))) }
            events.append(.mark(kind, status: fields.count > 2 ? Int32(fields[2]) : nil))
            index = bell + 1
            plainStart = index
        }
        if plainStart < index { events.append(.output(Array(pending[plainStart..<index]))) }
        pending.removeFirst(index)
        return events
    }
}
