import Foundation

struct MarkdownRichBlock: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case table(headers: [String], rows: [[String]])
        case math(expression: String)
        case mermaid(source: String)
        case html(source: String)
    }

    let id: Int
    let range: NSRange
    let kind: Kind
}

enum MarkdownRichBlocks {
    static func blocks(in text: String) -> [MarkdownRichBlock] {
        let lines = lineSpans(in: text)
        guard !lines.isEmpty else { return [] }
        var result: [MarkdownRichBlock] = []
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = trimmed.hasPrefix("```") ? "```" : "~~~"
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                let start = index
                var end = index + 1
                while end < lines.count {
                    if lines[end].text.trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        break
                    }
                    end += 1
                }
                if end < lines.count {
                    if lang == "mermaid" {
                        let body = lines[(start + 1)..<end].map(\.text).joined(separator: "\n")
                        let range = spanRange(lines, start: start, end: end)
                        result.append(MarkdownRichBlock(id: range.location, range: range, kind: .mermaid(source: body)))
                    }
                    index = end + 1
                    continue
                }
                index += 1
                continue
            }

            if trimmed.hasPrefix("$$") {
                if trimmed.count > 4, trimmed.hasSuffix("$$") {
                    let expr = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                    let range = lines[index].range
                    result.append(MarkdownRichBlock(id: range.location, range: range, kind: .math(expression: expr)))
                    index += 1
                    continue
                }
                var end = index + 1
                while end < lines.count, !lines[end].text.trimmingCharacters(in: .whitespaces).hasPrefix("$$") {
                    end += 1
                }
                if end < lines.count {
                    let body = lines[(index + 1)..<end].map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    let range = spanRange(lines, start: index, end: end)
                    result.append(MarkdownRichBlock(id: range.location, range: range, kind: .math(expression: body)))
                    index = end + 1
                    continue
                }
            }

            if index + 1 < lines.count,
               let headers = tableCells(in: lines[index].text),
               isTableDelimiter(lines[index + 1].text, columnCount: headers.count) {
                var rows: [[String]] = []
                var end = index + 1
                while end + 1 < lines.count, let cells = tableCells(in: lines[end + 1].text) {
                    rows.append(padded(cells, to: headers.count))
                    end += 1
                }
                let range = spanRange(lines, start: index, end: end)
                result.append(MarkdownRichBlock(id: range.location, range: range, kind: .table(headers: headers, rows: rows)))
                index = end + 1
                continue
            }

            if let htmlEnd = htmlBlockEnd(in: lines, startingAt: index) {
                let source = lines[index...htmlEnd].map(\.text).joined(separator: "\n")
                let range = spanRange(lines, start: index, end: htmlEnd)
                result.append(MarkdownRichBlock(id: range.location, range: range, kind: .html(source: source)))
                index = htmlEnd + 1
                continue
            }

            index += 1
        }
        return result
    }

    private struct LineSpan {
        let range: NSRange
        let text: String
    }

    private static func lineSpans(in text: String) -> [LineSpan] {
        let ns = text as NSString
        var spans: [LineSpan] = []
        var location = 0
        while location < ns.length {
            var end = 0
            var contentsEnd = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            spans.append(LineSpan(range: range, text: ns.substring(with: range)))
            guard end > location else { break }
            location = end
        }
        return spans
    }

    private static func spanRange(_ lines: [LineSpan], start: Int, end: Int) -> NSRange {
        let begin = lines[start].range.location
        let finish = NSMaxRange(lines[end].range)
        return NSRange(location: begin, length: max(0, finish - begin))
    }

    private static func tableCells(in line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var inner = trimmed
        if inner.hasPrefix("|") { inner.removeFirst() }
        if inner.hasSuffix("|"), !inner.hasSuffix("\\|") { inner.removeLast() }
        let parts = inner.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        return parts.count >= 2 ? parts : nil
    }

    private static func isTableDelimiter(_ line: String, columnCount: Int) -> Bool {
        guard let cells = tableCells(in: line), cells.count == columnCount else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.trimmingCharacters(in: .whitespaces)
            guard !stripped.isEmpty else { return false }
            let core = stripped.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return core.count >= 1 && core.allSatisfy { $0 == "-" }
        }
    }

    private static func padded(_ cells: [String], to count: Int) -> [String] {
        if cells.count >= count { return Array(cells.prefix(count)) }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private static let htmlBlockTags: Set<String> = [
        "div", "table", "details", "section", "article", "aside", "figure", "blockquote", "p", "ul", "ol", "pre", "dl", "hr"
    ]

    private static func htmlBlockEnd(in lines: [LineSpan], startingAt start: Int) -> Int? {
        let trimmed = lines[start].text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<"), !trimmed.hasPrefix("<!--"), !trimmed.hasPrefix("</"),
              let tag = openingTagName(in: trimmed), htmlBlockTags.contains(tag) else { return nil }
        if trimmed.contains("</\(tag)>") || trimmed.hasSuffix("/>") || tag == "hr" {
            return start
        }
        var end = start + 1
        while end < lines.count {
            let line = lines[end].text.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return end - 1 }
            if line.lowercased().contains("</\(tag)>") { return end }
            end += 1
        }
        return lines.count - 1
    }

    private static func openingTagName(in trimmed: String) -> String? {
        let after = trimmed.dropFirst()
        let name = after.prefix { $0.isLetter || $0.isNumber }
        guard !name.isEmpty else { return nil }
        let rest = after.dropFirst(name.count)
        guard let next = rest.first, next == ">" || next == " " || next == "/" || next == "\t" else { return nil }
        return name.lowercased()
    }
}
