import Foundation

struct SidebarPlateLook: Equatable, Sendable {
    let inset: Double
    let radius: Double

    static let plain = SidebarPlateLook(inset: 0, radius: 0)
    static let design = SidebarPlateLook(inset: Double(DesignMetrics.sidebarInset), radius: Double(DesignMetrics.sidebarRadius))
    static var shown: SidebarPlateLook { NewDesign.shows(.sidebarTabs) ? design : plain }

    var isDesign: Bool { self != Self.plain }

    func inset(isInside: Bool) -> Double { isInside ? inset : 0 }

    func toolsHeight(inRow row: Double, isInside: Bool) -> Double { max(0, row - inset(isInside: isInside)) }

    func width(atPointer x: Double) -> Double { x - inset }

    func taken(byWidth width: Double) -> Double { width + inset }
}
