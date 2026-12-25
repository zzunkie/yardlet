import AppKit

enum FoldedLines {
    static let rowUnits = 1_000

    static func rowStarts(in text: NSString, line: NSRange) -> [Int] {
        var starts = [line.location]
        let end = NSMaxRange(line)
        var next = line.location + rowUnits
        while next < end {
            var start = text.rangeOfComposedCharacterSequence(at: next).location
            if start <= starts[starts.count - 1] { start = UTF16.isTrailSurrogate(text.character(at: next)) ? next - 1 : next }
            if isLineBreak(text.character(at: start)) { break }
            starts.append(start)
            next = start + rowUnits
        }
        return starts
    }

    static func rowStarts(in text: NSString, paragraphStarts paragraphs: [Int]) -> [Int] {
        var starts: [Int] = []
        starts.reserveCapacity(paragraphs.count)
        for (index, start) in paragraphs.enumerated() {
            let end = index + 1 < paragraphs.count ? paragraphs[index + 1] : text.length
            if end - start <= rowUnits {
                starts.append(start)
            } else {
                starts.append(contentsOf: rowStarts(in: text, line: NSRange(location: start, length: end - start)))
            }
        }
        return starts
    }

    static func index(of offset: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    static func isLineBreak(_ unit: unichar) -> Bool { unit == 10 || unit == 13 || unit == 0x2029 }
}

private final class FoldedRowParagraph: NSTextParagraph {
    private let content: NSTextRange?
    private let separator: NSTextRange?

    init(_ text: NSAttributedString, in manager: NSTextContentManager, range: NSTextRange, contentEnd: any NSTextLocation) {
        content = NSTextRange(location: range.location, end: contentEnd)
        separator = NSTextRange(location: contentEnd, end: range.endLocation)
        super.init(attributedString: text)
        textContentManager = manager
        elementRange = range
    }

    override var paragraphContentRange: NSTextRange? { content }
    override var paragraphSeparatorRange: NSTextRange? { separator }
}

final class FoldedLineContentStorage: NSTextContentStorage {
    struct Row {
        let range: NSRange
        let index: Int
        let line: NSRange
    }

    private var folded: (line: NSRange, rows: [Int])?
    private var elements: [Int: FoldedRowParagraph] = [:]

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions, range newCharRange: NSRange,
                                 changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        let changesText = editMask.contains(.editedCharacters)
        if changesText { folded = nil }
        let dropped = elements.filter { start, element in
            let row = NSRange(location: start, length: element.attributedString.length)
            return changesText ? max(NSMaxRange(row), start + FoldedLines.rowUnits) >= invalidatedCharRange.location
                : NSIntersectionRange(row, invalidatedCharRange).length > 0
        }
        for start in dropped.keys { elements[start] = nil }
        withExtendedLifetime(dropped) {
            super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                                 invalidatedRange: invalidatedCharRange)
            guard changesText, !dropped.isEmpty else { return }
            let editEnd = NSMaxRange(newCharRange) - delta
            var lower = newCharRange.location, upper = NSMaxRange(newCharRange)
            for (offset, element) in dropped {
                let end = offset + element.attributedString.length
                lower = min(lower, offset)
                upper = max(upper, end >= editEnd ? end + delta : min(end, newCharRange.location))
            }
            let start = documentRange.location
            guard lower < upper, let from = location(start, offsetBy: lower), let to = location(start, offsetBy: upper),
                  let range = NSTextRange(location: from, end: to) else { return }
            for layout in textLayoutManagers { layout.invalidateLayout(for: range) }
        }
    }

    func row(at offset: Int) -> Row? {
        guard let text = textStorage?.mutableString, offset >= 0, offset < text.length else { return nil }
        if folded.map({ NSLocationInRange(offset, $0.line) }) != true {
            let line = text.paragraphRange(for: NSRange(location: offset, length: 0))
            guard line.length > FoldedLines.rowUnits else { return Row(range: line, index: 0, line: line) }
            folded = (line, FoldedLines.rowStarts(in: text, line: line))
        }
        guard let (line, rows) = folded else { return nil }
        let index = FoldedLines.index(of: offset, in: rows)
        let end = index + 1 < rows.count ? rows[index + 1] : NSMaxRange(line)
        return Row(range: NSRange(location: rows[index], length: end - rows[index]), index: index, line: line)
    }

    override func enumerateTextElements(from textLocation: (any NSTextLocation)?, options: NSTextContentManager.EnumerationOptions = [],
                                        using block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        guard let storage = textStorage, storage.length > 0 else {
            return super.enumerateTextElements(from: textLocation, options: options, using: block)
        }
        let start = documentRange.location
        let isReverse = options.contains(.reverse)
        var offset = textLocation.map { self.offset(from: start, to: $0) } ?? (isReverse ? storage.length : 0)
        var isStopped = false
        while !isStopped, let row = row(at: isReverse ? offset - 1 : offset) {
            let next = isReverse ? row.range.location : NSMaxRange(row.range)
            if row.range == row.line {
                let from = location(start, offsetBy: isReverse ? NSMaxRange(row.range) : row.range.location)
                _ = super.enumerateTextElements(from: from, options: options) { element in
                    isStopped = !block(element)
                    return false
                }
            } else {
                guard let element = element(for: row, in: storage, from: start) else { break }
                isStopped = !block(element)
            }
            offset = next
        }
        return location(start, offsetBy: offset)
    }

    private func element(for row: Row, in storage: NSTextStorage, from start: any NSTextLocation) -> NSTextElement? {
        if let kept = elements[row.range.location], kept.attributedString.length == row.range.length {
            return Unmanaged.passRetained(kept).autorelease().takeUnretainedValue()
        }
        var contentEnd = NSMaxRange(row.range)
        if contentEnd == NSMaxRange(row.line) {
            while contentEnd > row.range.location, FoldedLines.isLineBreak(storage.mutableString.character(at: contentEnd - 1)) {
                contentEnd -= 1
            }
        }
        guard let from = location(start, offsetBy: row.range.location),
              let to = location(start, offsetBy: NSMaxRange(row.range)),
              let content = location(start, offsetBy: contentEnd),
              let range = NSTextRange(location: from, end: to) else { return nil }
        let element = FoldedRowParagraph(storage.attributedSubstring(from: row.range), in: self, range: range, contentEnd: content)
        elements[row.range.location] = element
        return Unmanaged.passRetained(element).autorelease().takeUnretainedValue()
    }
}
