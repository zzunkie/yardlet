import Foundation
import UWP
import WinUI

@MainActor
final class BrowserPanelHead {
    struct Profile: Equatable {
        let title: String
        let glyph: String
        let help: String
    }

    let view = StackPanel()
    let agent = BrowserAgentSign()
    var menu: @MainActor () -> MenuFlyout = { MenuFlyout() }
    var profileItems: @MainActor () -> [MenuFlyoutItemBase] = { [] }
    var openOutside: @MainActor () -> Void = {}
    var openWindow: (@MainActor () -> Void)? {
        didSet { fit() }
    }
    private let more = BrowserPanelHead.button("\u{E712}", "Browser settings")
    private let outside = BrowserPanelHead.button("\u{E8A7}", "Open externally")
    private let apart = BrowserPanelHead.button("\u{E7C4}", "Open in Separate Window")
    private let pill = Border()
    private var pillWord: TextBlock?
    private var profile: Profile?
    private var width: Double = 0
    private static let openersWidth: Double = 400
    private static let namedWidth: Double = 560

    init() {
        view.orientation = .horizontal
        view.spacing = 4
        for part in [agent.view, pill, more, outside, apart] as [FrameworkElement] { view.children.append(part) }
        pill.visibility = .collapsed
        more.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            try? self.menu().showAt(self.more)
        }
        outside.click.addHandler { [weak self] _, _ in self?.openOutside() }
        apart.click.addHandler { [weak self] _, _ in self?.openWindow?() }
        fit()
    }

    func takeKeyboard() { _ = try? more.focus(.programmatic) }

    func fit(_ width: Double) {
        guard width != self.width else { return }
        self.width = width
        fit()
    }

    func show(profile next: Profile?, opensOutside: Bool) {
        outside.isEnabled = opensOutside
        guard next != profile else { return }
        profile = next
        pillWord = nil
        pill.child = next.map { button(for: $0) }
        pill.visibility = next == nil ? .collapsed : .visible
        fit()
    }

    private func fit() {
        agent.fit(width)
        let hasRoom = width >= Self.openersWidth
        outside.visibility = hasRoom ? .visible : .collapsed
        apart.visibility = hasRoom && openWindow != nil ? .visible : .collapsed
        pillWord?.visibility = width >= Self.namedWidth ? .visible : .collapsed
    }

    private func button(for profile: Profile) -> Button {
        let button = ComposerParts.control(title: profile.title, glyph: profile.glyph, chevron: true,
                                           name: L10n.format("Browser profile: %@", profile.title)) { self.pillWord = $0.title }
        try? ToolTipService.setToolTip(button, profile.help)
        button.click.addHandler { [weak self] sender, _ in
            guard let self, let button = sender as? Button else { return }
            let menu = MenuFlyout()
            for item in self.profileItems() { menu.items.append(item) }
            try? menu.showAt(button)
        }
        return button
    }

    private static func button(_ glyph: String, _ name: String) -> Button {
        ComposerParts.iconButton(glyph, name: L10n.string(name), size: 12, foreground: WindowsTheme.secondaryText, fill: nil,
                                 radius: 7)
    }
}
