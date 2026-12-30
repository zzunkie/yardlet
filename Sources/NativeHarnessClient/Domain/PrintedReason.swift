import Foundation

enum PrintedReason {
    private static let limit = 800
    private static let naming = #"^Error\b|(^|[\s(\[])([A-Za-z_.]*Error|error|ERROR)( ?\[[^\]]*\])?: *(?!undefined|null)[^\s{\[]"#

    static func words(in printed: String) -> String? {
        let printed = TerminalEscapes.plain(printed)
        let printedLines = printed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let lines = printedLines.filter { !$0.isEmpty && $0.count <= limit }
        guard let last = lines.last else { return printedLines.last { !$0.isEmpty }.map { String($0.prefix(limit)) } }
        let telling = (asksForAccount(printed) ? lines.last(where: asksForAccount) : nil)
            ?? named(in: Array(lines.suffix(40)))
            ?? lines.last { !isAside($0) }
            ?? last
        let end = String(lines.suffix(8).joined(separator: "\n").suffix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return end == telling || end.hasPrefix(telling + "\n") ? end : telling + "\n" + end
    }

    static func isNamed(in printed: String) -> Bool {
        TerminalEscapes.plain(printed).split(whereSeparator: \.isNewline).contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return names(line) || isPanic(line)
        }
    }

    private static func named(in lines: [String]) -> String? {
        guard let index = lines.lastIndex(where: { names($0) || isPanic($0) }) else { return nil }
        let line = lines[index]
        guard isPanic(line), line.hasSuffix(":"), lines.indices.contains(index + 1), !isAside(lines[index + 1]) else { return line }
        return lines[index + 1]
    }

    private static func isPanic(_ line: String) -> Bool { line.contains(" panicked at ") }

    private static func isAside(_ line: String) -> Bool {
        let line = line.lowercased()
        return ["note: ", "warning: ", "(node:", "(use `node --trace-"].contains(where: line.hasPrefix)
    }

    private static func names(_ line: String) -> Bool {
        line.range(of: naming, options: .regularExpression) != nil
    }

    private static func asksForAccount(_ text: String) -> Bool {
        ProviderSignIn.asksToSignIn(text) || ProviderSignIn.needsSubscriptionPayment(text, harness: .claudeCode)
    }
}
