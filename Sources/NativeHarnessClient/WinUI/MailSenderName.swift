import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailSenderName {
    private static let side: Double = 5
    private static let above: Double = 2

    let view = Grid()
    private let header: Button
    private let button = Button()
    private let menu = MenuFlyout()
    private let toggle: @MainActor () -> Void
    private var name: FrameworkElement?
    private var sender: MailMessageBlock.Sender?

    init(beside header: Button, toggle: @escaping @MainActor () -> Void) {
        self.header = header
        self.toggle = toggle
        ComposerParts.styleFlat(button, radius: Double(DesignRadiusMetrics.row))
        button.padding = DesignParts.even(0)
        button.minWidth = 0
        button.minHeight = 0
        button.horizontalAlignment = .left
        button.verticalAlignment = .top
        button.visibility = .collapsed
        button.flyout = menu
        KeptKeyboard.name(button, "mail-sender")
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        view.children.append(header)
        view.children.append(button)
    }

    func follow(_ name: FrameworkElement) { self.name = name }

    func show(_ sender: MailMessageBlock.Sender?) {
        self.sender = sender
        if sender == nil {
            name = nil
            if header.isTabStop { ConnectorSetupParts.handOn(from: button, to: header) }
        }
        ConnectorSetupParts.show(button, when: sender != nil)
        guard let sender else { return }
        try? AutomationProperties.setName(button, sender.person.name)
    }

    func place() {
        guard let name, name.actualWidth > 0,
              let corner = try? name.transformToVisual(view)?.transformPoint(Point(x: 0, y: 0)) else { return }
        let margin = DesignParts.sides(Double(corner.x).rounded() - Self.side, Double(corner.y).rounded() - Self.above, 0, 0)
        if button.margin != margin { button.margin = margin }
        button.width = name.actualWidth.rounded(.up) + 2 * Self.side
        button.height = name.actualHeight.rounded(.up) + 2 * Self.above
    }

    private func fill() {
        menu.items.clear()
        guard let sender else { return }
        let title = L10n.string(sender.isFavorite ? "Remove from favorites" : "Add to favorites")
        menu.items.append(TaskActions.item(title) { [weak self] in self?.toggle() })
        DesignMenus.dress(menu, of: .mail)
    }
}
