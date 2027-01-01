import Foundation

struct ConversationMarkRows: Equatable {
    var count = 0
    var hasMore = false
    var rowHeight = Double(DesignMessageMarkMetrics.row)

    static let inset: Double = 7
    static let spare = 2

    var total: Int { count + (hasMore ? 1 : 0) }
    var height: Double { Double(total) * rowHeight + 2 * Self.inset }

    func place(of index: Int) -> Int { index + (hasMore ? 1 : 0) }
    func index(at place: Int) -> Int { place - (hasMore ? 1 : 0) }
    func top(of place: Int) -> Double { Self.inset + Double(place) * rowHeight }

    func drawn(from offset: Double, viewport: Double) -> Range<Int> {
        let first = Int(((offset - Self.inset) / rowHeight).rounded(.down)) - Self.spare
        let end = Int(((offset + viewport - Self.inset) / rowHeight).rounded(.up)) + Self.spare
        let start = min(max(0, first), total)
        return start..<min(max(start, end), total)
    }

    func offset(centering index: Int, viewport: Double) -> Double {
        let middle = top(of: place(of: index)) + rowHeight / 2
        return min(max(0, middle - viewport / 2), max(0, height - viewport))
    }

    static func added(above old: [ConversationMark], in new: [ConversationMark]) -> Int {
        old.first.flatMap { first in new.firstIndex { $0.id == first.id } } ?? 0
    }

    static func moved(_ choice: Int?, by added: Int, of count: Int) -> Int? {
        guard let choice, choice >= 0 else { return choice }
        return choice + added < count ? choice + added : nil
    }
}

struct ConversationMarkRoom: Equatable {
    var width: Double = 0
    var height: Double = 0

    @MainActor static let wideWidth = WindowsTheme.contentWidth - 2 * WindowsTheme.conversationInset + 100
    static let railWidth = Double(DesignMessageMarkMetrics.slot) + 2 * padding
    static let padding: Double = 4
    static let gap: Double = 10
    private static let edge: Double = 12

    @MainActor var leading: Double { width >= Self.wideWidth ? 10 : 4 }

    @MainActor func listWidth(_ scale: WindowsTextScale) -> Double {
        let wanted = scale.width(Double(DesignMessageMarkMetrics.listWidth), holding: Double(DesignTypeMetrics.control),
                                 atMost: 520)
        return max(0, min(wanted, width - leading - Self.railWidth - Self.gap - Self.edge))
    }

    func listHeight(rowHeight: Double, clearance: Double) -> Double {
        max(0, min(max(rowHeight * 3, height - 2 * clearance), height - 2 * Self.padding))
    }
}
