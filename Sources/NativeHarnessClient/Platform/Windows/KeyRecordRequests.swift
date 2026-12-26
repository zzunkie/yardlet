import Foundation

struct KeyRecordRequests {
    private static let mode = Array("9001".utf8)
    private static let longest = 64

    private(set) var isOn = false
    private var sequence: [UInt8]?

    mutating func follow(_ bytes: [UInt8]) {
        guard sequence != nil || bytes.contains(0x1B) else { return }
        for byte in bytes {
            if byte == 0x1B {
                sequence = []
            } else if let count = sequence?.count {
                add(byte, at: count)
            }
        }
    }

    private mutating func add(_ byte: UInt8, at index: Int) {
        switch (index, byte) {
        case (0, UInt8(ascii: "[")), (1, UInt8(ascii: "?")),
             (2..<Self.longest, UInt8(ascii: "0")...UInt8(ascii: ";")):
            sequence?.append(byte)
        case (2..., UInt8(ascii: "h")), (2..., UInt8(ascii: "l")):
            let modes = sequence?.dropFirst(2).split(separator: UInt8(ascii: ";")) ?? []
            if modes.contains(where: { $0.elementsEqual(Self.mode) }) { isOn = byte == UInt8(ascii: "h") }
            sequence = nil
        default:
            sequence = nil
        }
    }
}
