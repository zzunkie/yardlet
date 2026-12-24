import Foundation

struct WebPageFilledValues {
    static let mostBytes = 16 * 1024

    private var values: [Data] = []
    private var bytes = 0

    var isEmpty: Bool { values.isEmpty }

    mutating func add(_ more: [String]) {
        let more = more.filter { !$0.isEmpty }.map { Data($0.utf8) }
        let added = more.reduce(0) { $0 + $1.count + 1 }
        if bytes + added > Self.mostBytes { self = WebPageFilledValues() }
        values += more
        bytes += added
    }

    func areCarried(by address: String) -> Bool {
        guard !values.isEmpty else { return false }
        let raw = Data(address.utf8)
        if isAnyFound(in: raw) { return true }
        for plusIsSpace in [false, true] {
            let once = Self.decoded(raw, plusIsSpace: plusIsSpace)
            if isAnyFound(in: once) { return true }
            if isAnyFound(in: Self.decoded(once, plusIsSpace: false)) || isAnyFound(in: Self.decoded(once, plusIsSpace: true)) {
                return true
            }
        }
        return false
    }

    private func isAnyFound(in text: Data) -> Bool {
        values.contains { text.range(of: $0) != nil }
    }

    private static func decoded(_ text: Data, plusIsSpace: Bool) -> Data {
        let bytes = [UInt8](text)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x25, index + 2 < bytes.count, let high = VaultScrubList.hexDigit(bytes[index + 1]),
               let low = VaultScrubList.hexDigit(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 3
            } else {
                out.append(plusIsSpace && bytes[index] == 0x2B ? 0x20 : bytes[index])
                index += 1
            }
        }
        return Data(out)
    }
}
