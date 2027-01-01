import Foundation
import UWP
import WinUI

@MainActor
final class RailInfoCard {
    static let around = Thickness(left: Double(DesignFloatingCardMetrics.before), top: Double(DesignSpaceMetrics.s12),
                                  right: Double(DesignSpaceMetrics.s12), bottom: Double(DesignSpaceMetrics.s12))
    private static let radius = Double(DesignMetrics.floatingRadius)

    let view = Grid()
    let scroller = ScrollViewer()
    let stack = StackPanel()
    private let plate = CardShadow(cornerRadius: RailInfoCard.radius, fill: WindowsTheme.raised, look: RailInfoCard.shadow)

    static var shadow: CardShadow.Look {
        typealias Plate = DesignFloatingPlateMetrics
        return CardShadow.Look(edge: .none, soft: .init(light: Plate.shadowOpacity, dark: Plate.darkShadowOpacity,
                                                        blur: Float(2 * Plate.shadowRadius), drop: Float(Plate.shadowY)))
    }

    init() {
        view.margin = Self.around
        view.verticalAlignment = .top
        view.children.append(plate.view)
        let card = Border()
        card.background = WindowsTheme.raised.brush
        card.borderBrush = WindowsTheme.edge.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(Self.radius)
        let side = Double(DesignFloatingCardMetrics.paddingX), above = Double(DesignFloatingCardMetrics.paddingY)
        stack.margin = Thickness(left: side, top: above, right: side, bottom: above)
        scroller.content = stack
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        card.child = scroller
        view.children.append(card)
    }
}
