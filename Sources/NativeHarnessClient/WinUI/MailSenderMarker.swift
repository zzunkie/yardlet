import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailSenderMarker {
    private static let side: Double = 20

    let view = Grid()
    private let header: Button
    private let button: Button
    private var gap: Border?

    init(beside header: Button, press: @escaping @MainActor () -> Void) {
        self.header = header
        button = DesignParts.iconButton(MailParts.Glyph.star, name: L10n.string("Add to favorites"), side: Self.side, action: press)
        button.horizontalAlignment = .left
        button.verticalAlignment = .top
        button.visibility = .collapsed
        KeptKeyboard.name(button, "mail-sender-star")
        view.children.append(header)
        view.children.append(button)
    }

    func hole() -> Border {
        let hole = Border()
        hole.width = Self.side
        hole.height = Self.side
        hole.verticalAlignment = .center
        gap = hole
        return hole
    }

    func show(_ sender: MailMessageBlock.Sender?) {
        if sender == nil {
            gap = nil
            if header.isTabStop { ConnectorSetupParts.handOn(from: button, to: header) }
        }
        ConnectorSetupParts.show(button, when: sender != nil)
        guard let sender else { return }
        (button.content as? FontIcon)?.glyph = sender.isFavorite ? MailParts.Glyph.starred : MailParts.Glyph.star
        let name = sender.isFavorite ? L10n.format("Remove %@ from favorites", sender.person.name)
            : L10n.format("Add %@ to favorites", sender.person.name)
        try? AutomationProperties.setName(button, name)
        HoverHint.show(name, on: button)
    }

    func place() {
        guard let gap, let corner = try? gap.transformToVisual(view)?.transformPoint(Point(x: 0, y: 0)) else { return }
        let margin = DesignParts.sides(Double(corner.x).rounded(), Double(corner.y).rounded(), 0, 0)
        if button.margin != margin { button.margin = margin }
    }
}
