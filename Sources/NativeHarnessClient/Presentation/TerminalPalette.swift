import Foundation

enum TerminalPalette {
    static let light: [UInt32] = [
        0x202124, 0xb3261e, 0x216e39, 0x805600, 0x174ea6, 0x7839a5, 0x006778, 0x5f6368,
        0x6c7075, 0xc0342b, 0x2b7741, 0x916200, 0x285db0, 0x8645ad, 0x147180, 0x3c4043
    ]
    static let dark: [UInt32] = [
        0x202124, 0xf07178, 0x9ccc65, 0xffcb6b, 0x82aaff, 0xc792ea, 0x89ddff, 0xdadce0,
        0x73777f, 0xff8b92, 0xb5d98a, 0xffdf91, 0xa5c2ff, 0xdbaff5, 0xb0eaff, 0xffffff
    ]

    static func extended(_ code: UInt8) -> UInt32 {
        guard code >= 232 else {
            let index = UInt32(max(16, code)) - 16
            let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
            return steps[Int(index / 36)] << 16 | steps[Int(index / 6 % 6)] << 8 | steps[Int(index % 6)]
        }
        let level = 8 + UInt32(code - 232) * 10
        return level << 16 | level << 8 | level
    }
}
