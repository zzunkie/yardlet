import Foundation

struct RequestLook: Equatable {
    static let plain = RequestLook(isDesign: false)
    static let design = RequestLook(isDesign: true)
    static var current: RequestLook { NewDesign.shows(.requestCards) ? design : plain }

    static var plan: RequestLook { NewDesign.shows(.planCard) ? design : plain }

    let isDesign: Bool

    var radius: Double { isDesign ? Double(DesignRadiusMetrics.composer) : 12 }
    var answeredRadius: Double { isDesign ? Double(DesignRadiusMetrics.surface) : 12 }
    var edgesBehind: Int { isDesign ? 0 : 2 }

    var padding: Double { Double(DesignRequestMetrics.padding) }
    var gap: Double { Double(DesignRequestMetrics.gap) }
    var icon: Double { Double(DesignRequestMetrics.icon) }

    var optionRadius: Double { isDesign ? Double(DesignRequestMetrics.optionRadius) : 8 }
    var optionSpacing: Double { isDesign ? 2 : 4 }

    func leastOption(hasDetail: Bool) -> Double {
        guard isDesign else { return 0 }
        return Double(hasDetail ? DesignRequestMetrics.detailOption : DesignRequestMetrics.option)
    }

    func optionWeight(isPicked: Bool) -> UInt16 { isDesign || isPicked ? 500 : 400 }

    @MainActor
    var shadow: CardShadow.Look {
        guard isDesign else { return .request }
        typealias Surface = DesignFloatingSurfaceMetrics
        return CardShadow.Look(edge: .none, soft: .init(light: Surface.shadowOpacity, dark: Surface.darkShadowOpacity,
                                                        blur: Float(2 * Surface.shadowRadius), drop: Float(Surface.shadowY)))
    }

    @MainActor var fill: ThemeColor { isDesign ? WindowsTheme.raised : WindowsTheme.requestPanelFill }
}
