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
        // Gathered as scalars and made a string once: appending to a string's scalars piece by piece is not linear.
        var output: [Unicode.Scalar] = []
        output.reserveCapacity(source.unicodeScalars.underestimatedCount + 64)
        var inserted = false
        var fence: Fence?
        var inHTML = false
        var previous = (isBlank: true, isIndentedCode: false, quotes: 0)
        for line in lines(source) {
            let scalars = Array(source.unicodeScalars[line.text])
            let start = LineStart(scalars)
            let isBlank = scalars[start.content...].allSatisfy { $0 == " " || $0 == "\t" }
            // A new list item or quote starts its content afresh, as a blank line does.
            let startsBlock = previous.isBlank || start.hasListMarker || start.quotes > previous.quotes
            var verbatim = false
            var isIndentedCode = false
            if let open = fence {
                verbatim = true
                if start.quotes == open.quotes, !start.hasListMarker, start.indentAfterQuotes <= open.offset + 3,
                   let run = Self.fence(in: scalars[start.content...]), run.mark == open.mark, run.length >= open.length,
                   run.isBare {
                    fence = nil
                }
            } else if inHTML {
                verbatim = !isBlank
                inHTML = !isBlank
            } else if !isBlank, start.indent >= 4, startsBlock || previous.isIndentedCode {
                verbatim = true
                isIndentedCode = true
            } else if start.indent < 4, let run = Self.fence(in: scalars[start.content...]) {
                verbatim = true
                fence = Fence(mark: run.mark, length: run.length, quotes: start.quotes, offset: start.indentAfterQuotes)
            } else if start.indent < 4, startsHTML(scalars[start.content...], afterBlank: previous.isBlank) {
                verbatim = true
                inHTML = true
            }
            previous = (isBlank, isIndentedCode, start.quotes)
            if verbatim {
                output.append(contentsOf: scalars)
            } else {
                inserted = markText(scalars, into: &output) || inserted
            }
            output.append(contentsOf: source.unicodeScalars[line.ending])
        }
        return inserted ? (String(String.UnicodeScalarView(output)), true) : (source, false)
    }

    /// The text without the marks `prepare` put in.
    static func removingMarks(_ text: String) -> String {
        guard text.unicodeScalars.contains(mark) else { return text }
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

    private struct Fence {
        let mark: Unicode.Scalar
        let length: Int
        /// The quotes it is in, and how far after them it starts.
        let quotes: Int
        let offset: Int
    }

    /// Where a line's own content starts: after the marks of the quotes and list items that start on it.
    private struct LineStart {
        var quotes = 0
        var hasListMarker = false
        /// The columns of white space before the content after the quotes' marks, list markers included.
        var indentAfterQuotes = 0
        /// Where the content starts, and the columns of white space before it.
        var content = 0
        var indent = 0

        init(_ line: [Unicode.Scalar]) {
            var index = 0
            var afterQuotes = 0
            for _ in 0..<16 {
                let spaces = TranscriptCJKEmphasis.indent(of: line[index...])
                guard spaces < 4 else { break }
                let mark = index + line[index...].prefix { $0 == " " || $0 == "\t" }.count
                guard mark < line.count else { break }
                if line[mark] == ">" {
                    quotes += 1
                    index = mark + 1
                    if index < line.count, line[index] == " " { index += 1 }
                    afterQuotes = index
                    continue
                }
                guard let end = Self.listMarkerEnd(line, at: mark) else { break }
                hasListMarker = true
                let after = TranscriptCJKEmphasis.indent(of: line[end...])
                // Five spaces or more after a marker: one belongs to it, and the content is indented code.
                index = after >= 5 ? end + 1 : end + line[end...].prefix { $0 == " " || $0 == "\t" }.count
            }
            content = index
            indent = TranscriptCJKEmphasis.indent(of: line[index...])
            indentAfterQuotes = index - afterQuotes + indent
        }

        /// The end of a list item's marker at `index`: `-`, `+`, `*`, or up to nine digits and `.` or `)`, then
        /// white space or the line's end.
        private static func listMarkerEnd(_ line: [Unicode.Scalar], at index: Int) -> Int? {
            var end = index
            if line[index] == "-" || line[index] == "+" || line[index] == "*" {
                end = index + 1
            } else {
                while end < line.count, end - index < 9, ("0"..."9").contains(line[end]) { end += 1 }
                guard end > index, end < line.count, line[end] == "." || line[end] == ")" else { return nil }
                end += 1
            }
            guard end == line.count || line[end] == " " || line[end] == "\t" else { return nil }
            return end
        }
    }

    fileprivate static func indent(of line: ArraySlice<Unicode.Scalar>) -> Int {
        var columns = 0
        for scalar in line {
            if scalar == " " { columns += 1 } else if scalar == "\t" { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// The fence a line's content is, if it is one.
    private static func fence(in content: ArraySlice<Unicode.Scalar>) -> (mark: Unicode.Scalar, length: Int, isBare: Bool)? {
        guard let start = content.firstIndex(where: { $0 != " " && $0 != "\t" }),
              content[start] == "`" || content[start] == "~" else { return nil }
        let mark = content[start]
        let length = content[start...].prefix { $0 == mark }.count
        guard length >= 3 else { return nil }
        let rest = content[(start + length)...]
        // A backtick fence's info string has no backtick.
        if mark == "`", rest.contains("`") { return nil }
        return (mark, length, rest.allSatisfy { $0 == " " || $0 == "\t" })
    }

    private static let rawTags: Set<String> = ["script", "pre", "style", "textarea"]
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup",
        "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame",
        "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link",
        "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section",
        "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul"
    ]

    /// Whether a line's content starts an HTML block, as CommonMark starts one. A tag within a paragraph's words,
    /// or an autolink, is inline and `markText` passes over it.
    private static func startsHTML(_ content: ArraySlice<Unicode.Scalar>, afterBlank: Bool) -> Bool {
        guard let start = content.firstIndex(where: { $0 != " " && $0 != "\t" }), content[start] == "<" else { return false }
        let text = String(String.UnicodeScalarView(content[start...]))
        if text.hasPrefix("<!--") || text.hasPrefix("<?") || text.hasPrefix("<![CDATA[") { return true }
        if text.hasPrefix("<!"), text.dropFirst(2).first?.isLetter == true { return true }
        let isClosing = text.hasPrefix("</")
        let afterName = text.dropFirst(isClosing ? 2 : 1)
        let name = afterName.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard let first = name.first, first.isLetter else { return false }
        let next = afterName.dropFirst(name.count).first
        let lower = name.lowercased()
        if !isClosing, rawTags.contains(lower), next == nil || next == " " || next == "\t" || next == ">" { return true }
        if blockTags.contains(lower), next == nil || next == " " || next == "\t" || next == ">" || next == "/" { return true }
        // Any other tag starts a block only alone on its line, after a blank line.
        guard afterBlank, next == nil || next == " " || next == "\t" || next == ">" || next == "/",
              let close = text.firstIndex(of: ">") else { return false }
        return text[text.index(after: close)...].allSatisfy { $0 == " " || $0 == "\t" }
    }

    // MARK: - Inline text

    /// Copies a line of Markdown text, putting marks beside the emphasis runs that need one.
    private static func markText(_ line: [Unicode.Scalar], into output: inout [Unicode.Scalar]) -> Bool {
        var inserted = false
        var index = 0
        // The next `>` from where it was last looked for, or `Int.max` when there is none: each part of the line is
        // searched once.
        var angleClose = -1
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
                let isTag = index + 1 < line.count && (line[index + 1] == "/" || line[index + 1] == "!"
                    || line[index + 1] == "?" || (line[index + 1].isASCII && line[index + 1].properties.isAlphabetic))
                if isTag, angleClose != Int.max, angleClose < index {
                    angleClose = line[index...].firstIndex(of: ">") ?? Int.max
                }
                if isTag, angleClose != Int.max {
                    copy(to: angleClose + 1)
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
