import Foundation

enum DisplayScale {
    nonisolated static func usable(_ raw: Double) -> Double? {
        raw.isFinite && raw > 0 ? raw : nil
    }

    nonisolated static func atLeastOne(_ raw: Double) -> Double {
        usable(raw).map { max($0, 1) } ?? 1
    }

    nonisolated static func pixel(_ value: Double) -> Int32? {
        guard value.isFinite, value >= Double(Int32.min), value <= Double(Int32.max) else { return nil }
        return Int32(value)
    }
}

struct TitleBarRow: Equatable {
    static let plain: Double = 48
    static let aboveTabs: Double = 6
    static let tallButtons: Double = 44
    static let slackOfLines: Double = 3

    var tabHeight: Double?
    var look = TitleBarLook.shown

    var height: Double {
        if look.isDesign { return max(look.bar, (tabHeight ?? 0) + 2 * look.trackInset) }
        return tabHeight.map { $0 + Self.aboveTabs } ?? Self.plain
    }

    func holdsTwoLines(_ scale: WindowsTextScale) -> Bool {
        (scale.size(12) + scale.size(11)) * 4 / 3 - Self.slackOfLines <= height
    }

    func holdsTallButtons(zoom: Double) -> Bool { height * zoom >= Self.tallButtons }
}

struct TitleBarLayout: Equatable {
    static let maximumEdge: Double = 1_000

    private(set) var leading: Double = 0
    private(set) var trailing: Double = 0

    nonisolated static func trailing(rightInset: Int32, scale: Double) -> Double? {
        guard let scale = DisplayScale.usable(scale) else { return nil }
        return edge(Double(rightInset) / max(scale, 1))
    }

    nonisolated static func edge(_ value: Double) -> Double? {
        value.isFinite && value >= 0 && value <= maximumEdge ? value : nil
    }

    @discardableResult
    mutating func take(rightInset: Int32, scale: Double, zoom: Double = 1) -> Bool {
        guard let zoom = DisplayScale.usable(zoom),
              let inset = Self.trailing(rightInset: rightInset, scale: scale).flatMap({ Self.edge($0 / zoom) })
        else { return false }
        trailing = inset
        return true
    }

    @discardableResult
    mutating func take(leading value: Double) -> Bool {
        guard let edge = Self.edge(value) else { return false }
        leading = edge
        return true
    }
}
