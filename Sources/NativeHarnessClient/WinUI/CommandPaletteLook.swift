import Foundation

struct CommandPaletteLook: Equatable {
    let isDesign: Bool

    var width: Double { isDesign ? Double(DesignCommandPaletteMetrics.width) : 520 }
    var maximumHeight: Double { isDesign ? .infinity : 420 }
    var listMaximumHeight: Double? { isDesign ? Double(DesignCommandPaletteMetrics.listMaximumHeight) - 2 * listInset : nil }
    var listInset: Double { 8 }
    var side: Double { isDesign ? Double(DesignSpaceMetrics.s16) : 12 }
    var above: Double { isDesign ? Double(DesignCommandPaletteMetrics.above) : 12 }
    var radius: Double { isDesign ? Double(DesignCommandPaletteMetrics.radius) : 12 }

    var search: Double { isDesign ? Double(DesignCommandPaletteMetrics.search) : 52 }
    var searchText: Double { isDesign ? Double(DesignCommandPaletteMetrics.searchText) : 15 }
    var searchSide: Double { isDesign ? 18 : 14 }
    var searchGap: Double { isDesign ? 10 : 8 }
    var searchIcon: Double { isDesign ? 15 : 14 }

    var row: Double { isDesign ? Double(DesignCommandPaletteMetrics.row) : 36 }
    var rowIcon: Double { isDesign ? 18 : 22 }
    var nothing: Double { isDesign ? 27 : 0 }

    @MainActor
    var rows: ComposerListRows.Look { isDesign ? .designPalette : .palette }

    @MainActor
    var shadow: CardShadow.Look {
        guard isDesign else { return .raised }
        typealias Surface = DesignFloatingSurfaceMetrics
        return CardShadow.Look(edge: .none, soft: .init(light: Surface.shadowOpacity, dark: Surface.darkShadowOpacity,
                                                        blur: Float(2 * Surface.shadowRadius), drop: Float(Surface.shadowY)))
    }

    @MainActor
    func heading(of item: CommandPaletteItem, after previous: CommandPaletteItem?) -> String? {
        isDesign ? CommandPaletteSelection.heading(of: item, after: previous) : item.heading(after: previous)
    }

    func detail(of item: CommandPaletteItem) -> String? {
        guard item.isTask || item.isSetting else { return item.keys }
        guard isDesign, let date = item.date else { return item.subtitle }
        return L10n.format("%@ · %@", item.subtitle, MessageTimeText.day(date))
    }
}
