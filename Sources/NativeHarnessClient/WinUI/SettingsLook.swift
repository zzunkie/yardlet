import Foundation

struct SettingsLook: Equatable {
    typealias Page = DesignSettingsMetrics

    static let shown = SettingsLook(isDesign: NewDesign.shows(.settingsLook))

    let isDesign: Bool

    var list: Double { isDesign ? Double(Page.list) : 220 }
    var listOutside: Double { isDesign ? Double(DesignMetrics.sidebarInset) : 0 }
    var listRadius: Double { isDesign ? Double(DesignMetrics.sidebarRadius) : 0 }
    var listInset: Double { isDesign ? Double(Page.listInset) : 12 }
    var row: Double { isDesign ? Double(Page.row) : 30 }
    var rowInset: Double { isDesign ? Double(Page.rowInset) : 8 }
    var rowRadius: Double { isDesign ? Double(DesignRadiusMetrics.row) : 8 }
    var iconWidth: Double { isDesign ? 20 : 18 }
    var iconGap: Double { isDesign ? 9 : 8 }
    var resultPadding: Double { isDesign ? 7 : 8 }
    var accountInset: Double { isDesign ? 5 : 4 }
    var accountMark: Double { isDesign ? 24 : 26 }
    var accountMarkWidth: Double { isDesign ? 28 : 30 }
    var accountGap: Double { isDesign ? 1 : 2 }

    var search: Double { isDesign ? Double(DesignMetrics.button) : 28 }
    var searchRadius: Double { isDesign ? search / 2 : 6 }
    var headControl: Double { isDesign ? Double(DesignMetrics.button) : 30 }
    var headSearchRadius: Double { isDesign ? headControl / 2 : 8 }

    var header: Double { isDesign ? Double(Page.header) : 0 }
    var listHead: Double { isDesign ? header - listOutside : 24 }
    var pageInset: Double { isDesign ? Double(Page.pageInset) : 20 }
    var pageAbove: Double { isDesign ? Double(Page.pageAbove) : 20 }
    var pageBelow: Double { isDesign ? Double(DesignSpaceMetrics.s32) : 40 }

    var groupGap: Double { isDesign ? Double(Page.groupGap) : 24 }
    var groupRadius: Double { isDesign ? Double(DesignRadiusMetrics.surface) : 12 }
    var titleLeading: Double { isDesign ? 2 : 0 }
    var rowPadding: Double { isDesign ? Double(Page.rowPaddingY) : 12 }
    var leastRow: Double { isDesign ? Double(DesignMetrics.settingsRow) : 0 }
    var controlGap: Double { isDesign ? 40 : 36 }

    func partGap(_ today: Double) -> Double { isDesign ? groupGap : today }
    func radius(_ today: Double) -> Double { isDesign ? groupRadius : today }
    func showsHeader(hasHead: Bool, isListAbove: Bool) -> Bool { hasHead || isDesign && !isListAbove }

    func roomForNote(_ scale: WindowsTextScale) -> Double? {
        guard isDesign else { return nil }
        let title = scale.height(18, holding: 13, around: 1), line = scale.height(16, holding: 12, around: 0)
        return title + 2 + line
    }
}

struct ThemeSwatchRoom: Equatable {
    static let gap = Double(DesignSpaceMetrics.s12)

    let columns: Int
    let width: Double

    init(width: Double, count: Int, scale: WindowsTextScale) {
        let least = scale.width(Double(DesignSettingsMetrics.swatchMinimumWidth), holding: 12)
        let most = scale.width(Double(DesignSettingsMetrics.swatchMaximumWidth), holding: 12)
        let fitting = Int(((max(width, 0) + Self.gap) / (least + Self.gap)).rounded(.down))
        columns = min(max(fitting, 1), max(count, 1))
        let share = (max(width, 0) - Double(max(fitting, 1) - 1) * Self.gap) / Double(max(fitting, 1))
        self.width = max(0, min(share, most)).rounded(.down)
    }
}
