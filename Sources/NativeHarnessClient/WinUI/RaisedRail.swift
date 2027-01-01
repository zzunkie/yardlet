import Foundation
import UWP
import WinUI

@MainActor
final class RaisedRail {
    static let inset: Double = 8

    let view = Grid()
    var onDismiss: @MainActor () -> Void = {}
    private let slot = Border()
    private let shadow = CardShadow(cornerRadius: WindowsTheme.panelCornerRadius, fill: WindowsTheme.elevated)
    private static let outline = ThemeColor(light: .ink(0.095), dark: .paper(0.18), design: \.edge)

    init(holdsCard: Bool = false) {
        let behind = Border()
        behind.background = SidebarStyle.clear
        behind.tapped.addHandler { [weak self] _, args in
            args?.handled = true
            self?.onDismiss()
        }
        view.children.append(behind)
        let card = Grid()
        card.width = Double(SessionRailPlacement.width)
        card.horizontalAlignment = .right
        view.visibility = .collapsed
        guard !holdsCard else {
            card.children.append(slot)
            view.children.append(card)
            return
        }
        card.margin = Thickness(left: 0, top: Self.inset, right: Self.inset, bottom: Self.inset)
        shadow.isRaised = true
        card.children.append(shadow.view)
        slot.background = WindowsTheme.elevated.brush
        slot.borderBrush = Self.outline.brush
        slot.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        slot.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        card.children.append(slot)
        view.children.append(card)
    }

    func show(_ content: UIElement?) {
        slot.child = content
        view.visibility = content == nil ? .collapsed : .visible
    }
}
