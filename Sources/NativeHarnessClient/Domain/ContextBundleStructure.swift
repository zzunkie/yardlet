import Foundation

enum ContextBundleStructure {
    static func escaped(_ text: String) -> String { mapped(text) { isStructure($0.drop { $0 == "\\" }, isFirst: $1) ? "\\" + $0 : $0 } }

    static func unescaped(_ text: String) -> String {
        mapped(text) { $0.hasPrefix("\\") && isStructure($0.drop { $0 == "\\" }, isFirst: $1) ? String($0.dropFirst()) : $0 }
    }

    private static func mapped(_ text: String, _ change: (String, Bool) -> String) -> String {
        var followsBlank = true, isFirst = true
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            guard !line.allSatisfy(\.isWhitespace) else {
                followsBlank = true
                return String(line)
            }
            defer { (followsBlank, isFirst) = (false, false) }
            return followsBlank ? change(String(line), isFirst) : String(line)
        }.joined(separator: "\n")
    }

    private static func isStructure(_ line: Substring, isFirst: Bool) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("## ") { return titles.contains(String(line.dropFirst(3))) }
        if line.hasPrefix("**") { return line.hasSuffix(":**") }
        if line.hasPrefix("[") {
            return line.hasSuffix("]") && (line.hasPrefix("[User #") || line.hasPrefix("[Delegated from ")
                || line.hasSuffix("-token budget.]") || line.hasSuffix("its end follows.]"))
        }
        return ContextBundleBuilder.emptyBodies.contains(line) || isFirst && line.hasPrefix(">")
    }

    private static let titles = Set([
        ContextBundleSectionKind.initialRequest, .userInstructionsAndDecisions, .recentConversation, .changedFiles,
        .localArchiveSearchNote,
    ].flatMap(ContextBundleBuilder.titles(of:)))
}
