import Foundation

struct ComposerLook: Equatable {
    static let shown = ComposerLook(isDesign: NewDesign.shows(.composer))
    static let spaceAbove: Double = 6
    static let trayInset: Double = 12

    let isDesign: Bool

    var radius: Double { isDesign ? Double(DesignRadiusMetrics.composer) : 14 }
    var controlRadius: Double { isDesign ? Double(DesignRadiusMetrics.control) : 6 }

    var sendRadius: Double { isDesign ? Double(DesignIconButtonMetrics.size) / 2 : 6 }
    var stopSide: Double { isDesign ? 30 : 28 }
    var stopGlyph: Double { isDesign ? 10.5 : 11 }
    var stopMargin: Double { (28 - stopSide) / 2 }

    var trayTuck: Double {
        max(22, Self.spaceAbove + Self.cornerDepth(radius: radius, at: Self.trayInset).rounded(.up))
    }

    static func cornerDepth(radius: Double, at inset: Double) -> Double {
        guard inset < radius else { return 0 }
        let side = radius - inset
        return radius - (radius * radius - side * side).squareRoot()
    }

    static func focusOpacity(over edge: Double) -> Double {
        1 - (1 - edge) * (1 - DesignComposerMetrics.focusOpacity)
    }
}

struct ComposerControlLook: Equatable {
    var height: Double
    var side: Double
    var radius: Double
    var gap: Double
    var chevron: Double
    var detailMark: String

    var isCapsule: Bool { 2 * radius >= height }

    static func plain(_ look: ComposerLook) -> Self {
        Self(height: 24, side: 7, radius: look.controlRadius, gap: 5, chevron: 8, detailMark: "· ")
    }

    static func place(_ look: ComposerLook) -> Self {
        var place = plain(look)
        if look.isDesign { place.detailMark = "" }
        return place
    }

    static func model(_ look: ComposerLook) -> Self {
        guard look.isDesign else { return plain(look) }
        let height = Double(DesignMetrics.small)
        return Self(height: height, side: Double(DesignComposerMetrics.chipSide), radius: height / 2, gap: 6, chevron: 8.5,
                    detailMark: "")
    }
}

struct ComposerModelWords: Equatable {
    var title: String
    var detail: String?
    var value: String

    init(_ menu: ComposerModelMenu, isDesign: Bool, isNewTask: Bool) {
        guard isDesign else {
            title = menu.triggerTitle
            detail = menu.triggerDetail
            value = [menu.triggerTitle, menu.triggerDetail].compactMap(\.self).joined(separator: ", ")
            return
        }
        title = menu.model.map(ProviderCapabilityAccessibility.selectedChoiceName(for:))
            ?? L10n.string(isNewTask ? "Default model" : "Model")
        detail = menu.effort.map(ProviderCapabilityAccessibility.selectedChoiceName(for:))
        value = menu.accessibilityValue.isEmpty ? title : menu.accessibilityValue
    }
}
