import AppKit
import SwiftUI

struct TranscriptTableLayout: Layout {
    let columns: Int
    var maximumColumnWidth: CGFloat?
    var minimumColumnWidth = TranscriptTableWidths.minimumColumn
    private let columnSpacing = TranscriptTableWidths.columnSpacing
    private let rowSpacing = TranscriptTableWidths.rowSpacing

    struct LongestWord: LayoutValueKey {
        static let defaultValue: CGFloat = 0
    }

    struct Measurements {
        let widths: [CGFloat]
        let heights: [CGFloat]
    }

    struct Cache {
        var columns: (content: [CGFloat], words: [CGFloat])?
        var measurements: [CGFloat?: Measurements] = [:]
        var heights: [Int: [CGFloat: CGFloat]] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let sizes = measure(subviews, width: proposal.width, cache: &cache)
        return CGSize(
            width: sizes.widths.reduce(0, +) + spacing(sizes.widths.count),
            height: sizes.heights.reduce(0, +) + CGFloat(max(0, sizes.heights.count - 1)) * rowSpacing
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let sizes = measure(subviews, width: proposal.width, cache: &cache)
        guard columns > 0 else { return }
        var y = bounds.minY
        for row in sizes.heights.indices {
            var x = bounds.minX
            for column in sizes.widths.indices {
                let index = row * columns + column
                if subviews.indices.contains(index) {
                    subviews[index].place(
                        at: CGPoint(x: x, y: y), anchor: .topLeading,
                        proposal: ProposedViewSize(width: sizes.widths[column], height: sizes.heights[row])
                    )
                }
                x += sizes.widths[column] + columnSpacing
            }
            y += sizes.heights[row] + rowSpacing
        }
    }

    private func spacing(_ count: Int) -> CGFloat {
        TranscriptTableWidths.spacing(count)
    }

    private func measure(_ subviews: Subviews, width: CGFloat?, cache: inout Cache) -> Measurements {
        guard columns > 0, !subviews.isEmpty else { return Measurements(widths: [], heights: []) }
        if let measured = cache.measurements[width] { return measured }
        let content: [CGFloat], words: [CGFloat]
        if let columns = cache.columns {
            (content, words) = columns
        } else {
            var widest = Array(repeating: CGFloat.zero, count: columns)
            var longest = Array(repeating: CGFloat.zero, count: columns)
            for index in subviews.indices {
                widest[index % columns] = max(widest[index % columns], subviews[index].sizeThatFits(.unspecified).width)
                longest[index % columns] = max(longest[index % columns], subviews[index][LongestWord.self])
            }
            (content, words) = (widest, longest)
            cache.columns = (widest, longest)
        }
        let widths = if let width {
            TranscriptTableWidths.fitting(content: content, words: words, available: width - spacing(columns),
                                          minimum: minimumColumnWidth)
        } else if let maximumColumnWidth {
            TranscriptTableWidths.scrolling(content: content, words: words, widest: maximumColumnWidth)
        } else {
            content.map { min($0, minimumColumnWidth) }
        }
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for index in subviews.indices {
            let cellWidth = widths[index % columns]
            let height = cache.heights[index]?[cellWidth] ?? {
                let height = subviews[index].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
                if cache.heights[index]?.count ?? 0 >= 8 { cache.heights[index] = [:] }
                cache.heights[index, default: [:]][cellWidth] = height
                return height
            }()
            heights[index / columns] = max(heights[index / columns], height)
        }
        let measured = Measurements(widths: widths, heights: heights)
        if cache.measurements.count >= 8 { cache.measurements.removeAll() }
        cache.measurements[width] = measured
        return measured
    }

    static func longestWord(in text: AttributedString, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let string = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let runWeight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : weight
            var font = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: size, weight: runWeight)
                : NSFont.systemFont(ofSize: size, weight: runWeight)
            if intent.contains(.emphasized) {
                font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? font
            }
            string.append(NSAttributedString(string: String(text[run.range].characters), attributes: [.font: font]))
        }
        let characters = string.string as NSString
        guard characters.length > 0 else { return 0 }
        let line = CTLineCreateWithAttributedString(string)
        var longest: CGFloat = 0
        var start: Int?
        for index in 0...characters.length {
            let isSpace = index == characters.length
                || (UnicodeScalar(characters.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false)
            if isSpace, let wordStart = start {
                longest = max(longest, CTLineGetOffsetForStringIndex(line, index, nil)
                    - CTLineGetOffsetForStringIndex(line, wordStart, nil))
                start = nil
            } else if !isSpace, start == nil {
                start = index
            }
        }
        return ceil(longest) + 1
    }
}
