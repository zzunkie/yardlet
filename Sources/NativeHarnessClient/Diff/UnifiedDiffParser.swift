import Foundation

enum DiffLineKind: String, Codable, Equatable, Sendable {
    case fileHeader, hunkHeader, addition, deletion, context, metadata
}

struct DiffLine: Codable, Hashable, Identifiable, Sendable {
    let id: Int
    let kind: DiffLineKind
    let text: String
    var oldLine: Int? = nil
    var newLine: Int? = nil
}

struct DiffFile: Codable, Hashable, Identifiable, Sendable {
    let id: Int
    let oldPath: String?
    let newPath: String?
    let lines: [DiffLine]

    var path: String { newPath ?? oldPath ?? L10n.string("Unknown file") }
    var additionCount: Int { lines.filter { $0.kind == .addition }.count }
    var deletionCount: Int { lines.filter { $0.kind == .deletion }.count }
    var isBinary: Bool { lines.contains { $0.text.hasPrefix("Binary files ") || $0.text == "GIT binary patch" } }
    var isConflicted: Bool { lines.first.map { UnifiedDiffParser.conflictedPath($0.text) != nil } ?? false }
    var isUnreadable: Bool { lines.prefix(3).contains { $0.kind == .metadata && $0.text == UnifiedDiffParser.unreadableMark } }
    var isChangedOnlyInside: Bool {
        let mark = "Subproject commit "
        guard let old = lines.first(where: { $0.kind == .deletion })?.text.dropFirst(), old.hasPrefix(mark),
              let new = lines.first(where: { $0.kind == .addition })?.text.dropFirst() else { return false }
        return new == old + "-dirty" && !lines.contains { $0.kind == .metadata && $0.text.hasPrefix("index ") }
    }
    var isSubmoduleMove: Bool {
        let mark = "Subproject commit "
        return lines.contains { $0.kind == .metadata && $0.text.hasPrefix("index ") && $0.text.hasSuffix(" 160000") }
            && lines.contains { $0.kind == .deletion && $0.text.dropFirst().hasPrefix(mark) }
            && lines.contains { $0.kind == .addition && $0.text.dropFirst().hasPrefix(mark) }
    }
    var isCopy: Bool { lines.prefix { $0.kind != .hunkHeader }.contains { $0.kind == .metadata && $0.text.hasPrefix("copy from ") } }
    var status: String {
        if isConflicted { return L10n.string("Merge conflict") }
        if oldPath == nil { return L10n.string("Added") }
        if newPath == nil { return L10n.string("Deleted") }
        if isCopy { return L10n.string("Copied file state") }
        if oldPath != newPath { return L10n.string("Renamed") }
        return L10n.string("Modified")
    }
    var headStatus: String { changesOnlyLineEnds ? L10n.string("Line ends only") : status }

    var changesOnlyLineEnds: Bool {
        guard let oldPath, oldPath == newPath, !isConflicted else { return false }
        var removed: [Substring] = [], added: [Substring] = [], isFound = false
        func matches() -> Bool {
            guard removed.count == added.count else { return false }
            for (old, new) in zip(removed, added) {
                guard Self.withoutReturn(old).utf8.elementsEqual(Self.withoutReturn(new).utf8) else { return false }
                if old.utf8.count != new.utf8.count { isFound = true }
            }
            removed = []
            added = []
            return true
        }
        for line in lines {
            switch line.kind {
            case .deletion:
                if !added.isEmpty, !matches() { return false }
                removed.append(line.text.dropFirst())
            case .addition: added.append(line.text.dropFirst())
            case .context, .hunkHeader: if !matches() { return false }
            case .fileHeader, .metadata: continue
            }
        }
        return matches() && isFound
    }

    private static func withoutReturn(_ text: Substring) -> Substring { text.hasSuffix("\r") ? text.dropLast() : text }
}

struct DiffSnapshot: Codable, Equatable, Sendable {
    let lines: [DiffLine]
    let isTruncated: Bool
    let files: [DiffFile]

    init(lines: [DiffLine], isTruncated: Bool) {
        self.lines = lines
        self.isTruncated = isTruncated
        self.files = UnifiedDiffParser.files(from: lines)
    }

    var isEmpty: Bool { files.isEmpty }
    var changeableFiles: [DiffFile] { files.filter { !$0.isConflicted && !$0.isUnreadable && !$0.isChangedOnlyInside } }
    var discardableFiles: [DiffFile] { changeableFiles.filter { !$0.isSubmoduleMove } }
    var fileCount: Int { files.count }
    var additionCount: Int { lines.filter { $0.kind == .addition }.count }
    var deletionCount: Int { lines.filter { $0.kind == .deletion }.count }
    var text: String { lines.map(\.text).joined(separator: "\n") }
}

struct DiffFileSection: Codable, Hashable, Sendable {
    let path: String
    let index: Int
}

extension DiffSnapshot {
    func section(of file: DiffFile) -> DiffFileSection {
        DiffFileSection(path: file.path, index: files.count { $0.path == file.path && $0.id < file.id })
    }

    func file(at path: String?, section: DiffFileSection?) -> DiffFile? {
        let sections = files.filter { $0.path == path }
        guard let section, section.path == path, sections.indices.contains(section.index) else { return sections.first }
        return sections[section.index]
    }
}

struct UnifiedDiffParser: Sendable {
    func parse(_ text: String, byteLimit: Int) -> DiffSnapshot {
        guard text.utf8.count > byteLimit else { return parse(text) }
        var head = String(decoding: text.utf8.prefix(byteLimit), as: UTF8.self)
        if let newline = head.utf8.lastIndex(of: 0x0A) { head = String(decoding: head.utf8[...newline], as: UTF8.self) }
        return parse(head, isTruncated: true)
    }

    func parse(_ text: String, isTruncated: Bool = false) -> DiffSnapshot {
        guard !text.isEmpty else { return DiffSnapshot(lines: [], isTruncated: isTruncated) }
        var source = text.linesAtLineFeeds
        if source.last == "" { source.removeLast() }
        var oldLine: Int?
        var newLine: Int?
        let lines = source.enumerated().map { index, text -> DiffLine in
            var kind: DiffLineKind = .metadata
            var oldNumber: Int?
            var newNumber: Int?
            if text.hasPrefix("diff --git ") || Self.startsConflict(text) {
                oldLine = nil; newLine = nil
                kind = .fileHeader
            } else if Self.conflictedPath(text) != nil {
                oldLine = nil; newLine = nil
            } else if text.hasPrefix("@@ ") {
                (oldLine, newLine) = Self.hunkStart(text)
                kind = .hunkHeader
            } else if oldLine != nil, newLine != nil {
                if text.hasPrefix("+") {
                    kind = .addition; newNumber = newLine; newLine! += 1
                } else if text.hasPrefix("-") {
                    kind = .deletion; oldNumber = oldLine; oldLine! += 1
                } else if text.hasPrefix(" ") {
                    kind = .context; oldNumber = oldLine; newNumber = newLine
                    oldLine! += 1; newLine! += 1
                }
            } else if text.hasPrefix("--- ") || text.hasPrefix("+++ ") {
                kind = .fileHeader
            }
            return DiffLine(id: index, kind: kind, text: text, oldLine: oldNumber, newLine: newNumber)
        }
        return DiffSnapshot(lines: lines, isTruncated: isTruncated)
    }

    static func hunkStart<Line: StringProtocol>(_ text: Line) -> (Int?, Int?) {
        let parts = text.split(separator: " ")
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return (nil, nil) }
        return (parts[1].dropFirst().split(separator: ",").first.flatMap { Int($0) }.map { min($0, 1 << 40) },
                parts[2].dropFirst().split(separator: ",").first.flatMap { Int($0) }.map { min($0, 1 << 40) })
    }

    static func files(from lines: [DiffLine]) -> [DiffFile] {
        let starts = lines.indices.filter { index in
            if conflictedPath(lines[index].text) != nil { return true }
            guard lines[index].text.hasPrefix("diff --git ") else { return false }
            guard index > 0, let conflicted = conflictedPath(lines[index - 1].text) else { return true }
            return headerPaths(in: lines[index]).1 != conflicted
        }
        return starts.enumerated().map { offset, start in
            let next = offset + 1 < starts.count ? starts[offset + 1] : lines.endIndex
            let end = lines[start..<next].firstIndex { startsConflict($0.text) } ?? next
            let block = Array(lines[start..<end])
            let conflicted = conflictedPath(block[0].text)
            let paths = conflicted.map { ($0, $0) } ?? headerPaths(in: block[0])
            var oldPath = paths.0
            var newPath = paths.1
            for line in block where line.kind == .fileHeader || line.kind == .metadata {
                if line.text.hasPrefix("--- ") { oldPath = path(String(line.text.dropFirst(4))) }
                if line.text.hasPrefix("+++ ") { newPath = path(String(line.text.dropFirst(4))) }
                if line.text.hasPrefix("new file mode ") { oldPath = nil }
                if line.text.hasPrefix("deleted file mode ") { newPath = nil }
                if line.text.hasPrefix("rename from ") { oldPath = unquote(String(line.text.dropFirst(12))) }
                if line.text.hasPrefix("rename to ") { newPath = unquote(String(line.text.dropFirst(10))) }
                if line.text.hasPrefix("copy from ") { oldPath = unquote(String(line.text.dropFirst(10))) }
                if line.text.hasPrefix("copy to ") { newPath = unquote(String(line.text.dropFirst(8))) }
            }
            return DiffFile(id: start, oldPath: oldPath, newPath: newPath, lines: block)
        }
    }

    static func wholeLines(of text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        let head = text.utf8.prefix(bytes)
        return head.lastIndex(of: 0x0A).map { String(decoding: head[...$0], as: UTF8.self) } ?? ""
    }

    static let unreadableMark = "* Unreadable file"

    static func unreadable(_ path: String, isNew: Bool) -> String {
        "diff --git a/\(path) b/\(path)\n" + (isNew ? "new file mode 100644\n" : "") + unreadableMark + "\n"
    }

    static func conflictedPath(_ line: String) -> String? {
        let mark = "* Unmerged path "
        return line.hasPrefix(mark) ? String(line.dropFirst(mark.count)) : nil
    }

    private static func headerPaths(in line: DiffLine) -> (String?, String?) {
        headerPaths(String(line.text.dropFirst("diff --git ".count)))
    }

    private static func startsConflict(_ line: String) -> Bool {
        line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ")
    }

    private static func headerPaths(_ value: String) -> (String?, String?) {
        if value.hasPrefix("\"") {
            var escaped = false
            for index in value.indices.dropFirst() {
                let character = value[index]
                if character == "\"", !escaped {
                    let end = value.index(after: index)
                    return (path(String(value[..<end])), path(String(value[end...]).trimmingCharacters(in: .whitespaces)))
                }
                if character == "\\", !escaped { escaped = true } else { escaped = false }
            }
        }
        var search = value.startIndex..<value.endIndex
        while let separator = value.range(of: " b/", range: search) {
            let left = String(value[..<separator.lowerBound])
            let right = String(value[separator.upperBound...])
            if left.hasPrefix("a/"), String(left.dropFirst(2)) == right {
                return (right, right)
            }
            search = separator.upperBound..<value.endIndex
        }
        if let separator = value.range(of: " b/", options: .backwards) {
            return (path(String(value[..<separator.lowerBound])), path(String(value[separator.upperBound...]), prefixed: false))
        }
        return (nil, nil)
    }

    private static func path(_ value: String, prefixed: Bool = true) -> String? {
        let decoded = unquote(value.components(separatedBy: "\t")[0])
        guard decoded != "/dev/null" else { return nil }
        if prefixed && (decoded.hasPrefix("a/") || decoded.hasPrefix("b/")) { return String(decoded.dropFirst(2)) }
        return decoded
    }

    static func unquote(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        let bytes = Array(value.dropFirst().dropLast().utf8)
        var result: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == 92, index + 1 < bytes.count {
                index += 1
                if (48...55).contains(bytes[index]) {
                    var number = 0
                    var count = 0
                    while index < bytes.count, (48...55).contains(bytes[index]), count < 3 {
                        number = number * 8 + Int(bytes[index] - 48); index += 1; count += 1
                    }
                    result.append(UInt8(truncatingIfNeeded: number)); continue
                }
                result.append([UInt8(110): 10, 116: 9, 114: 13, 98: 8, 102: 12, 118: 11, 97: 7][bytes[index]] ?? bytes[index])
            } else { result.append(bytes[index]) }
            index += 1
        }
        return String(decoding: result, as: UTF8.self)
    }
}
