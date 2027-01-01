import Foundation

enum PrintedReason {
    private static let limit = 800
    private static let naming = #"^Error\b|(^|[\s(\[])([A-Za-z_.]*Error|error|ERROR)( ?\[[^\]]*\])?: *(?!undefined|null)[^\s{\[]"#

    static func words(in printed: String) -> String? {
        let printed = TerminalEscapes.plain(printed)
        let lines = lines(of: printed)
        guard let telling = telling(printed, lines) else { return nil }
        let end = lastWhole(lines)
        return (end.first == telling ? end : [telling] + end).joined(separator: "\n")
    }

    static func line(in printed: String) -> String? {
        let printed = TerminalEscapes.plain(printed)
        return telling(printed, lines(of: printed))
    }

    private static func telling(_ printed: String, _ lines: [String]) -> String? {
        (asksForAccount(printed) ? lines.last(where: asksForAccount) : nil)
            ?? named(in: Array(lines.suffix(40)))
            ?? lines.last { !isAside($0) }
            ?? lines.last
    }

    private static func lines(of printed: String) -> [String] {
        let all = printed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let kept = all.indices.filter { index in
            guard all[index].count > limit else { return true }
            let start = String(all[index].prefix(200))
            return names(start) || isPanic(start) || asksForAccount(start) || index > 0 && announces(all[index - 1])
        }
        return (kept.isEmpty ? Array(all.indices.suffix(1)) : kept).map { shortened(all[$0]) }
    }

    private static func shortened(_ line: String) -> String {
        line.count > limit ? line.prefix(limit - 1) + "…" : line
    }

    private static func lastWhole(_ lines: [String]) -> [String] {
        var room = limit
        let end = lines.suffix(8).reversed().prefix { line in
            room -= line.count
            return room >= 0
        }
        return end.reversed()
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
        guard announces(line), lines.indices.contains(index + 1), !isAside(lines[index + 1]) else { return line }
        return lines[index + 1]
    }

    private static func isPanic(_ line: String) -> Bool { line.contains(" panicked at ") }

    private static func announces(_ line: String) -> Bool { isPanic(line) && line.hasSuffix(":") }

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
