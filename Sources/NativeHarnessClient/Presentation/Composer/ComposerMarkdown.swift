import Foundation

enum ComposerMarkdown {
    static let indentUnit = "  "

    struct LinePrefix: Equatable {
        enum Marker: Equatable {
            case bullet(Character)
            case ordered(Int, delimiter: Character)
            case quote
        }

        var indent: Int
        var marker: Marker
        var length: Int
        var isEmpty: Bool

        var isList: Bool {
            if case .quote = marker { return false }
            return true
        }

        var continued: String {
            let spaces = String(repeating: " ", count: indent)
            switch marker {
            case let .bullet(character): return spaces + String(character) + " "
            case let .ordered(number, delimiter): return spaces + "\(number + 1)\(delimiter) "
            case .quote: return spaces + "> "
            }
        }
    }

    static func prefix(of line: Substring) -> LinePrefix? {
        var indent = 0, offset = 0
        var index = line.startIndex
        while index < line.endIndex, line[index] == " " || line[index] == "\t" {
            indent += line[index] == "\t" ? indentUnit.count : 1
            offset += 1
            index = line.index(after: index)
        }
        guard index < line.endIndex else { return nil }
        let marker: LinePrefix.Marker
        let character = line[index]
        if character == "-" || character == "*" || character == "+" {
            marker = .bullet(character)
            index = line.index(after: index)
            offset += 1
        } else if character == ">" {
            marker = .quote
            index = line.index(after: index)
            offset += 1
        } else if character.isASCII, character.isNumber {
            var digits = ""
            while index < line.endIndex, line[index].isASCII, line[index].isNumber, digits.count < 9 {
                digits.append(line[index])
                index = line.index(after: index)
            }
            guard index < line.endIndex, line[index] == "." || line[index] == ")", let number = Int(digits) else {
                return nil
            }
            marker = .ordered(number, delimiter: line[index])
            offset += digits.count + 1
            index = line.index(after: index)
        } else {
            return nil
        }
        if index == line.endIndex {
            guard case .quote = marker else { return nil }
            return LinePrefix(indent: indent, marker: marker, length: offset, isEmpty: true)
        }
        guard line[index] == " " || line[index] == "\t" else { return nil }
        offset += 1
        index = line.index(after: index)
        let rest = line[index...]
        if case .bullet = marker, rest.allSatisfy({ $0 == character || $0 == " " }), rest.contains(character) {
            return nil
        }
        return LinePrefix(indent: indent, marker: marker, length: offset,
                          isEmpty: rest.allSatisfy { $0 == " " || $0 == "\t" })
    }

    struct Edit: Equatable {
        var range: NSRange
        var replacement: String
        var selection: NSRange

        func applied(to text: String) -> String {
            (text as NSString).replacingCharacters(in: range, with: replacement)
        }
    }

    static func newline(in text: String, selection: NSRange) -> Edit? {
        let string = text as NSString
        guard NSMaxRange(selection) <= string.length else { return nil }
        let line = string.lineRange(for: NSRange(location: selection.location, length: 0))
        let content = lineContent(line, in: string)
        guard NSMaxRange(selection) <= NSMaxRange(content),
              let prefix = prefix(of: Substring(string.substring(with: content))),
              selection.location >= content.location + prefix.length else { return nil }
        if prefix.isEmpty {
            if prefix.indent > 0, prefix.isList {
                return outdent(lines: [content], in: string, selection: selection)
            }
            return Edit(range: NSRange(location: content.location, length: content.length), replacement: "",
                        selection: NSRange(location: content.location, length: 0))
        }
        var insertion = "\n" + prefix.continued
        var range = selection
        if case let .ordered(number, delimiter) = prefix.marker {
            let following = renumbered(after: line, in: string, indent: prefix.indent, from: number + 2,
                                       delimiter: delimiter)
            if let following {
                insertion += string.substring(with: NSRange(location: NSMaxRange(selection),
                                                            length: following.range.location - NSMaxRange(selection)))
                insertion += following.text
                range = NSRange(location: selection.location, length: NSMaxRange(following.range) - selection.location)
            }
        }
        let caret = selection.location + 1 + (prefix.continued as NSString).length
        return Edit(range: range, replacement: insertion, selection: NSRange(location: caret, length: 0))
    }

    private static func renumbered(after line: NSRange, in string: NSString, indent: Int, from start: Int,
                                   delimiter: Character) -> (range: NSRange, text: String)? {
        var location = NSMaxRange(line)
        var number = start
        var text = ""
        var end = location
        var changed = false
        while location < string.length {
            let next = string.lineRange(for: NSRange(location: location, length: 0))
            let content = lineContent(next, in: string)
            let lineText = string.substring(with: next)
            guard let prefix = prefix(of: Substring(string.substring(with: content))) else { break }
            if prefix.indent > indent {
                text += lineText
            } else if prefix.indent == indent, case let .ordered(old, mark) = prefix.marker, mark == delimiter {
                let spaces = String(repeating: " ", count: indent)
                let rest = (lineText as NSString).substring(from: prefix.length)
                text += spaces + "\(number)\(delimiter) " + rest
                changed = changed || old != number
                number += 1
            } else {
                break
            }
            end = NSMaxRange(next)
            location = end
        }
        guard changed else { return nil }
        return (NSRange(location: NSMaxRange(line), length: end - NSMaxRange(line)), text)
    }

    static func indent(in text: String, selection: NSRange, outdent: Bool) -> Edit? {
        let string = text as NSString
        guard NSMaxRange(selection) <= string.length else { return nil }
        let lines = selectedLines(selection, in: string)
        if lines.count == 1 {
            guard let prefix = prefix(of: Substring(string.substring(with: lines[0]))), prefix.isList else {
                return nil
            }
        }
        return outdent ? self.outdent(lines: lines, in: string, selection: selection)
            : self.indent(lines: lines, in: string, selection: selection)
    }

    private static func indent(lines: [NSRange], in string: NSString, selection: NSRange) -> Edit? {
        let unit = (indentUnit as NSString).length
        let first = lines[0].location
        let range = NSRange(location: first, length: NSMaxRange(lines[lines.count - 1]) - first)
        var text = ""
        var start = selection.location, end = NSMaxRange(selection)
        var changed = false
        for (index, line) in lines.enumerated() {
            if index > 0 { text += string.substring(with: NSRange(location: NSMaxRange(lines[index - 1]),
                                                                  length: line.location - NSMaxRange(lines[index - 1]))) }
            let content = string.substring(with: line)
            if lines.count > 1, content.allSatisfy({ $0 == " " || $0 == "\t" }) {
                text += content
                continue
            }
            text += indentUnit + content
            changed = true
            if line.location <= selection.location { start += unit }
            if line.location <= NSMaxRange(selection) { end += unit }
        }
        guard changed else { return nil }
        if selection.length == 0 { end = start }
        return Edit(range: range, replacement: text, selection: NSRange(location: start, length: end - start))
    }

    private static func outdent(lines: [NSRange], in string: NSString, selection: NSRange) -> Edit? {
        let first = lines[0].location
        let range = NSRange(location: first, length: NSMaxRange(lines[lines.count - 1]) - first)
        var text = ""
        var changed = false
        for (index, line) in lines.enumerated() {
            if index > 0 { text += string.substring(with: NSRange(location: NSMaxRange(lines[index - 1]),
                                                                  length: line.location - NSMaxRange(lines[index - 1]))) }
            let content = string.substring(with: line) as NSString
            let removed = outdentWidth(of: content)
            changed = changed || removed > 0
            text += content.substring(from: removed)
        }
        guard changed else { return nil }
        let start = shifted(selection.location, lines: lines, in: string)
        let end = selection.length == 0 ? start : shifted(NSMaxRange(selection), lines: lines, in: string)
        return Edit(range: range, replacement: text, selection: NSRange(location: start, length: end - start))
    }

    private static func outdentWidth(of content: NSString) -> Int {
        var removed = 0
        while removed < (indentUnit as NSString).length, removed < content.length {
            let character = content.character(at: removed)
            if character == 0x20 { removed += 1 } else if character == 0x09 { return removed + 1 } else { break }
        }
        return removed
    }

    private static func shifted(_ location: Int, lines: [NSRange], in string: NSString) -> Int {
        var result = location
        for line in lines where line.location < location {
            let removed = outdentWidth(of: string.substring(with: line) as NSString)
            result -= min(removed, location - line.location)
        }
        return result
    }

    static func deleteBackward(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let string = text as NSString
        guard selection.location <= string.length else { return nil }
        let line = string.lineRange(for: NSRange(location: selection.location, length: 0))
        let content = lineContent(line, in: string)
        guard let prefix = prefix(of: Substring(string.substring(with: content))),
              selection.location == content.location + prefix.length else { return nil }
        if prefix.indent > 0, prefix.isList {
            return outdent(lines: [content], in: string, selection: selection)
        }
        let spaces = (string.substring(with: content) as NSString).substring(to: prefix.length)
            .prefix { $0 == " " || $0 == "\t" }
        let removed = NSRange(location: content.location + (String(spaces) as NSString).length,
                              length: prefix.length - (String(spaces) as NSString).length)
        return Edit(range: removed, replacement: "", selection: NSRange(location: removed.location, length: 0))
    }

    enum InlineMark: String, CaseIterable {
        case bold = "**"
        case italic = "*"
        case code = "`"
    }

    static func toggle(_ mark: InlineMark, in text: String, selection: NSRange) -> Edit {
        let string = text as NSString
        let marker = mark.rawValue
        let width = (marker as NSString).length
        let selected = string.substring(with: selection)
        if selection.length >= 2 * width, selected.hasPrefix(marker), selected.hasSuffix(marker),
           isExactly(mark, inner: (selected as NSString).substring(with: NSRange(location: width,
                                                                                  length: selection.length - 2 * width))) {
            let inner = (selected as NSString).substring(with: NSRange(location: width, length: selection.length - 2 * width))
            return Edit(range: selection, replacement: inner,
                        selection: NSRange(location: selection.location, length: (inner as NSString).length))
        }
        if mark == .italic {
            let left = stars(endingAt: selection.location, in: string)
            let right = stars(startingAt: NSMaxRange(selection), in: string)
            if left % 2 == 1, right % 2 == 1 {
                return Edit(range: NSRange(location: selection.location - 1, length: selection.length + 2),
                            replacement: selected, selection: NSRange(location: selection.location - 1, length: selection.length))
            }
            return Edit(range: selection, replacement: marker + selected + marker,
                        selection: NSRange(location: selection.location + width, length: selection.length))
        }
        let before = NSRange(location: selection.location - width, length: width)
        let after = NSRange(location: NSMaxRange(selection), length: width)
        if before.location >= 0, NSMaxRange(after) <= string.length,
           string.substring(with: before) == marker, string.substring(with: after) == marker {
            return Edit(range: NSRange(location: before.location, length: NSMaxRange(after) - before.location),
                        replacement: selected, selection: NSRange(location: before.location, length: selection.length))
        }
        return Edit(range: selection, replacement: marker + selected + marker,
                    selection: NSRange(location: selection.location + width, length: selection.length))
    }

    private static func stars(endingAt location: Int, in string: NSString) -> Int {
        var count = 0
        while location - count > 0, string.character(at: location - count - 1) == 0x2A { count += 1 }
        return count
    }

    private static func stars(startingAt location: Int, in string: NSString) -> Int {
        var count = 0
        while location + count < string.length, string.character(at: location + count) == 0x2A { count += 1 }
        return count
    }

    private static func isExactly(_ mark: InlineMark, inner: String) -> Bool {
        guard mark == .italic else { return true }
        return !(inner.hasPrefix("*") && inner.hasSuffix("*"))
    }

    static func lineContent(_ line: NSRange, in string: NSString) -> NSRange {
        var end = NSMaxRange(line)
        while end > line.location {
            let character = string.character(at: end - 1)
            guard character == 0x0A || character == 0x0D else { break }
            end -= 1
        }
        return NSRange(location: line.location, length: end - line.location)
    }

    static func selectedLines(_ selection: NSRange, in string: NSString) -> [NSRange] {
        var lines: [NSRange] = []
        var location = selection.location
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        repeat {
            let line = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
            lines.append(lineContent(line, in: string))
            location = NSMaxRange(line)
        } while location <= end && location < string.length
        return lines
    }
}
