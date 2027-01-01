#if os(Windows)
import Foundation
import WinSDK

struct WindowsLetters: Hashable, Sendable {
    let codePage: UINT

    static let utf8 = WindowsLetters(codePage: UINT(CP_UTF8))
    static let windowsCP1252 = WindowsLetters(codePage: 1252)
    static let korean = WindowsLetters(codePage: 949)
    static let chinese = WindowsLetters(codePage: 54936)
    static let japanese = WindowsLetters(codePage: 932)

    private static let pages: [String: UINT] = [
        "big5": 950, "big5-hkscs": 950, "cn-big5": 950, "csbig5": 950, "hz-gb-2312": 52936,
        "euc-jp": 20932, "x-euc-jp": 20932, "iso-2022-jp": 50220, "csiso2022jp": 50220, "iso-2022-kr": 50225,
        "koi8-r": 20866, "koi8-u": 21866, "tis-620": 874, "iso-8859-11": 874, "windows-874": 874, "macintosh": 10000,
    ]
    private static let checksNothing = Set<UINT>(50220...50229).union([52936])
    private static let latinParts: Set<UINT> = [2, 3, 4, 5, 6, 7, 8, 9, 13, 15]

    init(codePage: UINT) {
        self.codePage = codePage
    }

    init?(named name: String) {
        if let page = Self.pages[name] {
            codePage = page
        } else if let page = Self.number(in: name, after: ["windows-", "x-cp", "cp"]), (1250...1258).contains(page) {
            codePage = page
        } else if let part = Self.number(in: name, after: ["iso-8859-", "iso8859-", "iso_8859-"]), Self.latinParts.contains(part) {
            codePage = 28590 + part
        } else {
            return nil
        }
    }

    private static func number(in name: String, after starts: [String]) -> UINT? {
        starts.lazy.compactMap { name.hasPrefix($0) ? UINT(name.dropFirst($0.count)) : nil }.first
    }

    func text(_ data: Data) -> String? {
        guard !data.isEmpty else { return "" }
        guard self != .utf8 else { return String(data: data, encoding: .utf8) }
        let flags = Self.checksNothing.contains(codePage) ? 0 : DWORD(MB_ERR_INVALID_CHARS)
        return data.withUnsafeBytes { bytes in
            let start = bytes.bindMemory(to: CHAR.self).baseAddress, count = Int32(clamping: bytes.count)
            let size = MultiByteToWideChar(codePage, flags, start, count, nil, 0)
            guard size > 0 else { return nil }
            var units = [WCHAR](repeating: 0, count: Int(size))
            let written = MultiByteToWideChar(codePage, flags, start, count, &units, size)
            return String(decoding: units.prefix(Int(written)), as: UTF16.self)
        }
    }

    static let ofThisPC = page(LCTYPE(LOCALE_IDEFAULTANSICODEPAGE))
    static let ofItsConsole = page(LCTYPE(LOCALE_IDEFAULTCODEPAGE))

    private static func page(_ kind: LCTYPE) -> UINT {
        var digits = [WCHAR](repeating: 0, count: 8)
        let count = GetLocaleInfoW(GetSystemDefaultLCID(), kind, &digits, Int32(digits.count))
        return UINT(String(decoding: digits.prefix(max(0, Int(count) - 1)), as: UTF16.self)) ?? 0
    }

    static func printedText(_ data: Data, onPCWith page: UINT = ofItsConsole) -> String {
        if let text = wideText(data) ?? String(data: data, encoding: .utf8) { return text }
        return data.split(separator: 0x0A, omittingEmptySubsequences: false).map { line in
            let line = Data(line)
            return String(data: line, encoding: .utf8) ?? olderText(line, onPCWith: page) ?? String(decoding: line, as: UTF8.self)
        }.joined(separator: "\n")
    }

    private static func wideText(_ data: Data) -> String? {
        let isMarked = data.starts(with: [0xFF, 0xFE])
        guard isMarked || data.count % 2 == 0 && data.contains(0) else { return nil }
        let bytes = [UInt8](data.dropFirst(isMarked ? 2 : 0))
        let units = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        let isText = units.allSatisfy { (0x09...0x7E).contains($0) } || units.contains { [0x0A, 0x20].contains($0) }
        guard isMarked || isText && !units.contains(0) else { return nil }
        return String(decoding: units, as: UTF16.self)
    }

    static func olderText(_ data: Data, onPCWith page: UINT = ofThisPC) -> String? {
        let own = [0, 1252, UINT(CP_UTF8)].contains(page) ? [] : [WindowsLetters(codePage: page)]
        let others = page != 1252 ? [korean] : hasSyllable(data) ? [korean, windowsCP1252] : [windowsCP1252]
        return (own + others).lazy.compactMap { $0.text(data) }.first { !$0.unicodeScalars.contains(where: isNoLetter) }
    }

    private static func hasSyllable(_ data: Data) -> Bool {
        zip(data, data.dropFirst()).contains { (0xB0...0xC8).contains($0) && (0xA1...0xFE).contains($1) }
    }

    private static func isNoLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x80...0x9F).contains(scalar.value) || (0xF8F0...0xF8FF).contains(scalar.value)
    }
}
#endif
