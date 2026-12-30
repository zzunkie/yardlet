import Foundation

enum PrintedReason {
    private static let limit = 800
    private static let naming = #"^Error\b|(^|[\s(\[])([A-Za-z_.]*Error|error|ERROR)( ?\[[^\]]*\])?: *(?!undefined|null)[^\s{\[]"#

    static func words(in printed: String) -> String? {
        let printedLines = printed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let lines = printedLines.filter { !$0.isEmpty && $0.count <= limit }
        guard let last = lines.last else { return printedLines.last { !$0.isEmpty }.map { String($0.prefix(limit)) } }
        let telling = (asksForAccount(printed) ? lines.last(where: asksForAccount) : nil)
            ?? lines.suffix(40).last(where: names)
            ?? last
        let end = String(lines.suffix(8).joined(separator: "\n").suffix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return end == telling || end.hasPrefix(telling + "\n") ? end : telling + "\n" + end
    }

    static func isNamed(in printed: String) -> Bool {
        printed.split(whereSeparator: \.isNewline).contains { names($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func names(_ line: String) -> Bool {
        line.range(of: naming, options: .regularExpression) != nil
    }

    private static func asksForAccount(_ text: String) -> Bool {
        ProviderSignIn.asksToSignIn(text) || ProviderSignIn.needsSubscriptionPayment(text, harness: .claudeCode)
    }
}
