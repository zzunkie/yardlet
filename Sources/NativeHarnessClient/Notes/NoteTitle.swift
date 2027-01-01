import Foundation
#if os(Windows)
import YardletRemote
#endif

enum NoteTitle {
    static let fileExtension = "md"
    static let stemLimit = 80
    static let stemBytes = 200
    static let excerptLimit = 140

    static var untitled: String { L10n.string("Untitled note") }

    static func title(of text: String) -> String {
        firstLines(of: text, count: 1).first ?? ""
    }

    static func excerpt(of text: String) -> String {
        String(firstLines(of: text, count: 2).dropFirst().first?.prefix(excerptLimit) ?? "")
    }

    static func shownTitle(of text: String) -> String {
        let title = title(of: text)
        return title.isEmpty ? untitled : title
    }

    private static func firstLines(of text: String, count: Int) -> [String] {
        var found: [String] = []
        var inCode = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inCode.toggle(); continue }
            let words = inCode ? trimmed : plain(trimmed)
            guard !words.isEmpty else { continue }
            found.append(words)
            if found.count == count { break }
        }
        return found
    }

    static func plain(_ line: String) -> String {
        var rest = Substring(line)
        let markers: [String] = ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "- ", "* ", "+ ", "> "]
        while rest.first == "#" { rest = rest.dropFirst() }
        rest = rest.drop { $0 == " " }
        for marker in markers where rest.hasPrefix(marker) {
            rest = rest.dropFirst(marker.count)
            break
        }
        if let dot = rest.firstIndex(where: { !$0.isNumber }), dot != rest.startIndex,
           rest[dot] == "." || rest[dot] == ")", rest[rest.index(after: dot)...].first == " " {
            rest = rest[rest.index(dot, offsetBy: 2)...]
        }
        if rest.hasPrefix("!["), let close = rest.firstIndex(of: "]") {
            rest = rest[rest.index(rest.startIndex, offsetBy: 2)..<close]
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    static func fileStem(for title: String) -> String {
        var stem = ""
        for scalar in title.precomposedStringWithCanonicalMapping.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || "/\\:*?\"<>|".unicodeScalars.contains(scalar) {
                stem.unicodeScalars.append(" ")
            } else {
                stem.unicodeScalars.append(scalar)
            }
        }
        stem = trimmed(stem.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        while stem.count > stemLimit || stem.utf8.count > stemBytes { stem.removeLast() }
        stem = trimmed(stem)
        guard !stem.isEmpty else { return untitled }
        return PathRules.isReadAsAnotherNameOnWindows(stem) ? "Note \(stem)" : stem
    }

    private static func trimmed(_ stem: String) -> String {
        var rest = Substring(stem)
        while let first = rest.first, first == "." || first.isWhitespace { rest.removeFirst() }
        while let last = rest.last, last == "." || last.isWhitespace { rest.removeLast() }
        return String(rest)
    }

    static func fileName(for title: String, taken: Set<String>, keeping current: String? = nil) -> String {
        let stem = fileStem(for: title)
        let others = Set(taken.map(folded)).subtracting(current.map { [folded($0)] } ?? [])
        var number = 1
        while true {
            let name = (number == 1 ? stem : "\(stem) \(number)") + "." + fileExtension
            if !others.contains(folded(name)) { return name }
            number += 1
        }
    }

    static func folded(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    static func isNoteName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
            && name != "." && name != ".." && (name as NSString).pathExtension.lowercased() == fileExtension
            && isPlain(name)
    }

    static func isPlain(_ name: String) -> Bool {
#if os(Windows)
        WindowsScopedFolder.isPlainName(name)
#else
        true
#endif
    }

    static func ofFile(_ name: String) -> String { (name as NSString).deletingPathExtension }
}
