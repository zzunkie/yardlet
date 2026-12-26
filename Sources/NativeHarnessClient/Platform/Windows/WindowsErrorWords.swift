import Foundation
import WinSDK

enum WindowsErrorWords {
    static func of(_ code: DWORD) -> String? {
        var text = [WCHAR](repeating: 0, count: 512)
        let flags = DWORD(FORMAT_MESSAGE_FROM_SYSTEM) | DWORD(FORMAT_MESSAGE_IGNORE_INSERTS) | DWORD(FORMAT_MESSAGE_MAX_WIDTH_MASK)
        let count = FormatMessageW(flags, nil, code, 0, &text, DWORD(text.count), nil)
        let words = String(decoding: text.prefix(Int(count)), as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || words.contains("%1") ? nil : words
    }
}
