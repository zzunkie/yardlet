import Foundation

enum TranscriptTableWidths {
    static let columnSpacing: CGFloat = 18
    static let rowSpacing: CGFloat = 8
    static let minimumColumn: CGFloat = 120
    static let widestScrollingColumn: CGFloat = 280

    static func spacing(_ columns: Int) -> CGFloat {
        CGFloat(max(0, columns - 1)) * columnSpacing
    }

    static func fits(content: [CGFloat], available: CGFloat, minimum: CGFloat = minimumColumn) -> Bool {
        content.reduce(0) { $0 + min($1, minimum) } <= available
    }

    static func scrolling(content: [CGFloat], words: [CGFloat], widest: CGFloat = widestScrollingColumn) -> [CGFloat] {
        zip(content, words).map { min($0, max($1, widest)) }
    }

    static func fitting(content: [CGFloat], words: [CGFloat], available: CGFloat,
                        minimum: CGFloat = minimumColumn) -> [CGFloat] {
        guard content.reduce(0, +) > available else { return content }
        let whole = zip(content, words).map { min($0, max($1, minimum)) }
        if whole.reduce(0, +) <= available { return level(from: whole, to: content, filling: available) }
        let narrowest = content.map { min($0, minimum) }
        guard narrowest.reduce(0, +) < available else { return narrowest }
        return level(from: narrowest, to: content, filling: available)
    }

    private static func level(from floors: [CGFloat], to ceilings: [CGFloat], filling total: CGFloat) -> [CGFloat] {
        func widths(at level: CGFloat) -> [CGFloat] {
            zip(floors, ceilings).map { floor, ceiling in min(ceiling, max(floor, level)) }
        }
        var low: CGFloat = 0
        var high = ceilings.max() ?? 0
        for _ in 0..<32 {
            let middle = (low + high) / 2
            if widths(at: middle).reduce(0, +) > total { high = middle } else { low = middle }
        }
        return widths(at: low)
    }
}
