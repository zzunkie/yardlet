import Foundation

enum TypedText {
    static let lettersLogged = 2_000

    static func withNewlines(_ typed: String) -> String {
        var typed = typed
        let changed: String? = typed.withUTF8 { bytes in
            guard bytes.contains(13) else { return nil }
            return String(unsafeUninitializedCapacity: bytes.count) { out in
                var count = 0, index = 0
                while index < bytes.count {
                    let byte = bytes[index]
                    index += 1
                    if byte == 13, index < bytes.count, bytes[index] == 10 { index += 1 }
                    out[count] = byte == 13 ? 10 : byte
                    count += 1
                }
                return count
            }
        }
        return changed ?? typed
    }

    static func isMessage(_ typed: String) -> Bool {
        guard typed.hasWords else { return false }
        guard typed.first(where: { !$0.isWhitespace }) == "/" else { return true }
        return ComposerCommands.query(in: typed.trimmingCharacters(in: .whitespacesAndNewlines)) == nil
    }

    static func logged(_ typed: String, tells: (String) -> String = { QAEventLog.masked($0) }) -> String {
        typed.utf16.count > lettersLogged ? QAEventLog.masked(typed, tells: false) : tells(typed)
    }
}
