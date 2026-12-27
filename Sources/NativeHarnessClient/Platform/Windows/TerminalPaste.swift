import Foundation

struct TerminalPaste: Equatable {
    private static let shownLines = 4
    private static let shownLetters = 100

    private let text: String
    let leavesOutControls: Bool

    init(_ pasted: String) {
        let lines = pasted.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        text = String(lines.unicodeScalars.filter { $0 == "\t" || !PowerShellText.isKey($0) })
        leavesOutControls = text.unicodeScalars.count != lines.unicodeScalars.count
    }

    var isEmpty: Bool { text.isEmpty }

    private var trimmed: String { text.trimmingCharacters(in: .newlines) }

    private var lines: [Substring] { trimmed.split(separator: "\r", omittingEmptySubsequences: false) }

    var lineCount: Int { lines.count }

    func runsLines(bracketed: Bool) -> Bool { !bracketed && trimmed.unicodeScalars.contains("\r") }

    func bytes(bracketed: Bool) -> [UInt8] {
        guard bracketed else { return Array(trimmed.utf8) }
        return isEmpty ? [] : Array(("\u{1B}[200~" + text + "\u{1B}[201~").utf8)
    }

    var beginning: String {
        let lines = lines
        let shown = lines.prefix(Self.shownLines).map { line in
            line.count > Self.shownLetters ? line.prefix(Self.shownLetters) + "…" : String(line)
        }
        return (shown + (lines.count > Self.shownLines ? ["…"] : [])).joined(separator: "\n")
    }
}
