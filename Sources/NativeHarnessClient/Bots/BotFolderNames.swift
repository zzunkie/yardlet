import Foundation

enum BotFolderNames {
    static let forbidden: Set<Character> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]
    static let reserved = Set<String>(["CON", "PRN", "AUX", "NUL"])
        .union((1...9).flatMap { ["COM\($0)", "LPT\($0)"] })
    static let fallbackName = "Bot"

    static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".")
            && !name.contains(where: { forbidden.contains($0) || $0.isNewline })
    }

    static func sanitized(_ name: String) -> String {
        var result = String(name.precomposedStringWithCanonicalMapping.map { character -> Character in
            if forbidden.contains(character) { return " " }
            if character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return " " }
            return character
        })
        result = result.trimmingCharacters(in: .whitespaces)
        while let last = result.last, last == " " || last == "." { result.removeLast() }
        while result.hasPrefix(".") { result.removeFirst() }
        result = result.trimmingCharacters(in: .whitespaces)
        if result.isEmpty { return fallbackName }
        let stem = result.split(separator: ".", maxSplits: 1).first.map(String.init) ?? result
        return reserved.contains(stem.uppercased()) ? result + " " + fallbackName : result
    }

    static func pathKey(_ name: String) -> String {
        String(name.precomposedStringWithCanonicalMapping.utf16.map { unit -> Character in
            switch unit {
            case 48...57, 65...90, 97...122: Character(UnicodeScalar(UInt8(unit)))
            default: "-"
            }
        })
    }

    static func available(_ wanted: String, among existing: [String], createdOn date: Date) -> String {
        let base = sanitized(wanted)
        let taken = Set(existing.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        let keys = Set(existing.map(pathKey))
        func isFree(_ name: String) -> Bool {
            !taken.contains(name.lowercased()) && !keys.contains(pathKey(name))
        }
        if isFree(base) { return base }
        let dated = "\(base) \(day(date))"
        if !taken.contains(base.lowercased()), isFree(dated) { return dated }
        let stem = taken.contains(base.lowercased()) ? base : dated
        for number in 2... {
            let candidate = "\(stem) \(number)"
            if isFree(candidate) { return candidate }
        }
        return base
    }

    private static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

enum BotWorkingFolders {
    static func allocate(named name: String, in parent: URL, date: Date = Date()) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let existing = (try? manager.contentsOfDirectory(atPath: parent.path(percentEncoded: false))) ?? []
        let folder = parent.appending(path: BotFolderNames.available(name, among: existing, createdOn: date),
                                      directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    static func contents(of folder: URL?) -> (files: Int, bytes: Int64) {
        guard let folder, let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) else { return (0, 0) }
        var files = 0
        var bytes: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            files += 1
            bytes += Int64(values.fileSize ?? 0)
        }
        return (files, bytes)
    }
}
