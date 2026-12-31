import Foundation

enum BotFolderNames {
    static let forbidden: Set<Unicode.Scalar> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]
    static let fallbackName = "Bot"

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.controlCharacters.contains(scalar)
            || CharacterSet.newlines.contains(scalar)
    }

    static func isPlainFileName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first != "." else { return false }
        return !name.unicodeScalars.contains(where: { forbidden.contains($0) || isControl($0) })
            && !PathRules.isReadAsAnotherNameOnWindows(name)
    }

    static func sanitized(_ name: String) -> String {
        var scalars = name.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar -> Unicode.Scalar in
            forbidden.contains(scalar) || isControl(scalar) ? " " : scalar
        }
        func isTrimmed(_ scalar: Unicode.Scalar) -> Bool {
            scalar == "." || CharacterSet.whitespaces.contains(scalar)
        }
        while let first = scalars.first, isTrimmed(first) { scalars.removeFirst() }
        while let last = scalars.last, isTrimmed(last) { scalars.removeLast() }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        let result = String(view)
        if result.isEmpty { return fallbackName }
        return PathRules.isReadAsAnotherNameOnWindows(result) ? fallbackName + " " + result : result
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
        let keys = Set(existing.map { pathKey($0).lowercased() })
        func isFree(_ name: String) -> Bool {
            !taken.contains(name.lowercased()) && !keys.contains(pathKey(name).lowercased())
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
    static let harnessHomesFolder = "bot-harness"

    static func harnessHomes(root: URL, botID: String) -> URL {
        root.appending(path: harnessHomesFolder, directoryHint: .isDirectory)
            .appending(path: BotFolderNames.pathKey(botID), directoryHint: .isDirectory)
    }

    static func harnessHome(root: URL, botID: String, harnessID: String) -> URL {
        harnessHomes(root: root, botID: botID).appending(path: BotFolderNames.pathKey(harnessID),
                                                         directoryHint: .isDirectory)
    }

    static func allocate(named name: String, in parent: URL, date: Date = Date()) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let existing = (try? manager.contentsOfDirectory(atPath: parent.nativePath)) ?? []
        let folder = parent.appending(path: BotFolderNames.available(name, among: existing, createdOn: date),
                                      directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    static func contents(of folder: URL?) -> (files: Int, bytes: Int64) {
        let entries = BotFiles.entries(in: folder)
        return (entries.count, entries.reduce(0) { $0 + $1.bytes })
    }
}
