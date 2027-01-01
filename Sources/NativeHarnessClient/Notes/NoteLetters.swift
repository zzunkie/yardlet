import Foundation

struct NoteLetters: Equatable, Sendable {
    var encoding = WorkspaceFileEncoding.utf8
    var hasReturns = false

    static func read(_ data: Data, rules: PathRules = .current) -> (text: String, letters: NoteLetters)? {
        guard rules.isWindows else { return (String(decoding: data, as: UTF8.self), NoteLetters()) }
        let encoding = encoding(of: data)
        let source: String?
        if encoding.isUTF8 {
            source = data.contains(0) ? nil : String(data: words(of: data, in: encoding), encoding: .utf8)
        } else {
            source = data.count.isMultiple(of: 2) ? String(data: data, encoding: .utf16) : nil
        }
        guard let source else { return nil }
        let (text, hasReturns) = plain(source)
        return (text, NoteLetters(encoding: encoding, hasReturns: hasReturns))
    }

    func data(_ text: String) -> Data? { encoding.data(written(text)) }

    func written(_ text: String) -> String {
        guard hasReturns else { return text }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        for byte in Self.plain(text).text.utf8 {
            if byte == 10 { bytes.append(13) }
            bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func plain(_ source: String) -> (text: String, hasReturns: Bool) {
        guard source.utf8.contains(13) else { return (source, false) }
        var bytes: [UInt8] = [], pairs = 0, others = 0, last: UInt8 = 0
        bytes.reserveCapacity(source.utf8.count)
        for byte in source.utf8 {
            if byte == 10, last == 13 {
                pairs += 1
                others -= 1
            } else if byte == 10 || byte == 13 {
                others += 1
                bytes.append(10)
            } else {
                bytes.append(byte)
            }
            last = byte
        }
        return (String(decoding: bytes, as: UTF8.self), pairs > others)
    }

    static func beginning(_ data: Data, isCut: Bool) -> String {
        let encoding = encoding(of: data)
        guard encoding.isUTF8 else {
            return String(data: data.count.isMultiple(of: 2) ? data : data.dropLast(), encoding: .utf16) ?? ""
        }
        let words = words(of: data, in: encoding)
        for cut in 0...(isCut ? min(3, words.count) : 0) {
            if let text = String(data: words.dropLast(cut), encoding: .utf8) { return text }
        }
#if os(Windows)
        if let text = WindowsLetters.olderText(words) ?? WindowsLetters.olderText(words.dropLast()) { return text }
#endif
        return String(decoding: words, as: UTF8.self)
    }

    private static func encoding(of data: Data) -> WorkspaceFileEncoding {
        if data.starts(with: [0xff, 0xfe]) { return .utf16LittleEndian }
        if data.starts(with: [0xfe, 0xff]) { return .utf16BigEndian }
        return data.starts(with: WorkspaceFileEncoding.utf8Mark) ? .utf8WithMark : .utf8
    }

    private static func words(of data: Data, in encoding: WorkspaceFileEncoding) -> Data {
        encoding == .utf8WithMark ? Data(data.dropFirst(WorkspaceFileEncoding.utf8Mark.count)) : data
    }
}
