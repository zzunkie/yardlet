import Foundation

/// Lets emphasis close and open next to Chinese, Japanese and Korean words as one writes them.
///
/// CommonMark decides whether `**` can open or close by the characters on either side: a run after a
/// punctuation mark closes only before white space or more punctuation. Korean puts a particle right
/// after the word (`**코드 모드(Code Mode)**다`, `**"인용"**을`, `**100%**가`), and Japanese and Chinese
/// write no spaces at all, so such a run neither closes nor opens and the asterisks show. Like the
/// CJK-friendly amendment to the specification, a run between a punctuation mark and a CJK character
/// here counts as both: a mark that cmark reads as punctuation goes between the run and the CJK
/// character before parsing, and the reading leaves it out again (`mark`).
///
/// Only Markdown text is touched: not code blocks or spans, HTML, autolinks, link destinations or bare
/// addresses. A source that already holds the mark is read as written.
enum TranscriptCJKEmphasis {
    /// U+2E19 PALM BRANCH: punctuation to cmark, and next to never written.
    static let mark: Unicode.Scalar = "\u{2E19}"

    /// The source to parse, and whether marks were put in it.
    static func prepare(_ source: String) -> (source: String, isMarked: Bool) {
        guard source.utf8.contains(where: { $0 == UInt8(ascii: "*") || $0 == UInt8(ascii: "~") }),
              source.utf8.contains(where: { $0 >= 0xE1 }), // A CJK character is three UTF-8 bytes or more.
              !source.unicodeScalars.contains(mark) else { return (source, false) }
        var output = String.UnicodeScalarView()
        var inserted = false
        var fence: (mark: Unicode.Scalar, length: Int)?
        var inHTML = false
        var previousBlank = true
        var previousIndentedCode = false
        for line in lines(source) {
            let scalars = Array(source.unicodeScalars[line.text])
            let isBlank = scalars.allSatisfy { $0 == " " || $0 == "\t" }
            var verbatim = false
            if let open = fence {
                verbatim = true
                if let run = Self.fence(in: scalars), run.mark == open.mark, run.length >= open.length, run.isBare {
                    fence = nil
                }
            } else if let run = Self.fence(in: scalars) {
                verbatim = true
                fence = (run.mark, run.length)
            } else if inHTML {
                verbatim = !isBlank
                inHTML = !isBlank
            } else if !isBlank, indent(of: scalars) >= 4, previousBlank || previousIndentedCode {
                verbatim = true
            } else if startsHTML(scalars) {
                verbatim = true
                inHTML = true
            }
            previousIndentedCode = verbatim && fence == nil && !inHTML && !isBlank && indent(of: scalars) >= 4
            previousBlank = isBlank
            if verbatim {
                output.append(contentsOf: scalars)
            } else {
                inserted = markText(scalars, into: &output) || inserted
            }
            output.append(contentsOf: source.unicodeScalars[line.ending])
        }
        return inserted ? (String(output), true) : (source, false)
    }

    /// The text without the marks `prepare` put in.
    static func removingMarks(_ text: String) -> String {
        var scalars = text.unicodeScalars
        scalars.removeAll { $0 == mark }
        return String(scalars)
    }

    // MARK: - Lines

    private static func lines(_ source: String) -> [(text: Range<String.UnicodeScalarIndex>, ending: Range<String.UnicodeScalarIndex>)] {
        var result: [(Range<String.UnicodeScalarIndex>, Range<String.UnicodeScalarIndex>)] = []
        let scalars = source.unicodeScalars
        var start = scalars.startIndex
        var index = start
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar == "\n" || scalar == "\r" {
                var end = scalars.index(after: index)
                if scalar == "\r", end < scalars.endIndex, scalars[end] == "\n" { end = scalars.index(after: end) }
                result.append((start..<index, index..<end))
                start = end
                index = end
            } else {
                index = scalars.index(after: index)
            }
        }
        result.append((start..<scalars.endIndex, scalars.endIndex..<scalars.endIndex))
        return result
    }

    private static func indent(of line: [Unicode.Scalar]) -> Int {
        var columns = 0
        for scalar in line {
            if scalar == " " { columns += 1 } else if scalar == "\t" { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// A fence after the marks of the quotes and list items it is in, if the line is one.
    private static func fence(in line: [Unicode.Scalar]) -> (mark: Unicode.Scalar, length: Int, isBare: Bool)? {
        var index = 0
        var containers = 0
        while index < line.count, containers < 16 {
            let scalar = line[index]
            if scalar == " " || scalar == "\t" || scalar == ">" { index += 1; continue }
            // A list item's marker before the fence: `-`, `+`, `*`, or digits and `.` or `)`, then a space.
            var end = index
            if scalar == "-" || scalar == "+" || scalar == "*" {
                end = index + 1
            } else {
                while end < line.count, end - index < 9, line[end].properties.numericType == .decimal, line[end].isASCII { end += 1 }
                if end > index, end < line.count, line[end] == "." || line[end] == ")" { end += 1 } else { end = index }
            }
            guard end > index, end < line.count, line[end] == " " || line[end] == "\t" else { break }
            index = end
            containers += 1
        }
        guard index < line.count, line[index] == "`" || line[index] == "~" else { return nil }
        let mark = line[index]
        let length = line[index...].prefix { $0 == mark }.count
        guard length >= 3 else { return nil }
        let rest = line[(index + length)...]
        // A backtick fence's info string has no backtick.
        if mark == "`", rest.contains("`") { return nil }
        return (mark, length, rest.allSatisfy { $0 == " " || $0 == "\t" })
    }

    private static func startsHTML(_ line: [Unicode.Scalar]) -> Bool {
        guard indent(of: line) < 4, let start = line.firstIndex(where: { $0 != " " && $0 != "\t" }),
              line[start] == "<", start + 1 < line.count else { return false }
        let next = line[start + 1]
        return next == "/" || next == "!" || next == "?" || (next.isASCII && next.properties.isAlphabetic)
    }

    // MARK: - Inline text

    /// Copies a line of Markdown text, putting marks beside the emphasis runs that need one.
    private static func markText(_ line: [Unicode.Scalar], into output: inout String.UnicodeScalarView) -> Bool {
        var inserted = false
        var index = 0
        func copy(to end: Int) {
            output.append(contentsOf: line[index..<min(end, line.count)])
            index = min(end, line.count)
        }
        while index < line.count {
            let scalar = line[index]
            switch scalar {
            case "\\":
                copy(to: index + 2)
            case "`":
                // A code span, to the closing run of as many backticks; one left open keeps the rest of the line.
                let length = line[index...].prefix { $0 == "`" }.count
                var close = index + length
                var end = line.count
                while close < line.count {
                    let run = line[close...].prefix { $0 == "`" }.count
                    if run == length { end = close + run; break }
                    close += max(run, 1)
                }
                copy(to: end)
            case "<":
                // An autolink or HTML tag, to its end.
                if index + 1 < line.count, line[index + 1] == "/" || line[index + 1] == "!" || line[index + 1] == "?"
                    || (line[index + 1].isASCII && line[index + 1].properties.isAlphabetic),
                   let close = line[index...].firstIndex(of: ">") {
                    copy(to: close + 1)
                } else {
                    copy(to: index + 1)
                }
            case "]" where index + 1 < line.count && line[index + 1] == "(":
                // A link's destination and title, to the parenthesis that closes them.
                var depth = 0
                var end = line.count
                var cursor = index + 1
                while cursor < line.count {
                    if line[cursor] == "\\" { cursor += 2; continue }
                    if line[cursor] == "(" { depth += 1 } else if line[cursor] == ")" {
                        depth -= 1
                        if depth == 0 { end = cursor + 1; break }
                    }
                    cursor += 1
                }
                copy(to: end)
            case "*", "~":
                let length = line[index...].prefix { $0 == scalar }.count
                let end = index + length
                guard scalar == "*" || length >= 2 else { copy(to: end); continue }
                let before = index > 0 ? line[index - 1] : nil
                let after = end < line.count ? line[end] : nil
                if let before, let after, isCJK(before), isPunctuation(after) {
                    output.append(mark)
                    inserted = true
                    copy(to: end)
                } else if let before, let after, isPunctuation(before), isCJK(after) {
                    copy(to: end)
                    output.append(mark)
                    inserted = true
                } else {
                    copy(to: end)
                }
            default:
                if isAddressStart(line, at: index) {
                    copy(to: line[index...].firstIndex { $0 == " " || $0 == "\t" } ?? line.count)
                } else {
                    copy(to: index + 1)
                }
            }
        }
        return inserted
    }

    private static func isAddressStart(_ line: [Unicode.Scalar], at index: Int) -> Bool {
        guard line[index] == "h" || line[index] == "w" || line[index] == "H" || line[index] == "W" else { return false }
        if index > 0, line[index - 1].properties.isAlphabetic { return false }
        let rest = String(String.UnicodeScalarView(line[index..<min(line.count, index + 8)])).lowercased()
        return rest.hasPrefix("http://") || rest.hasPrefix("https://") || rest.hasPrefix("www.")
    }

    /// Punctuation or a symbol: what cmark reads as punctuation beside a delimiter run, or a mark for which
    /// a run reads the same either way.
    static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            return 33...47 ~= scalar.value || 58...64 ~= scalar.value || 91...96 ~= scalar.value || 123...126 ~= scalar.value
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// A Hangul, kana or Han character: the words written without a space before what follows.
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF, // Hangul
             0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F, // Kana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: // Han
            true
        default:
            false
        }
    }
}
