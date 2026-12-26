import Foundation
import UWP
import WinUI

@MainActor
final class SidebarFamilyCaret {
    let view = Button()
    private let mark = SidebarStyle.glyph("\u{E76C}", size: 8, color: WindowsTheme.secondaryText)
    private var isFolded: Bool?
    private var isNear = false

    static func title(isFolded: Bool) -> String {
        L10n.string(isFolded ? "Show nested sessions" : "Hide nested sessions")
    }

    init(onPress: @escaping @MainActor () -> Void) {
        ComposerParts.styleFlat(view, pointerOver: SidebarStyle.clear, pressed: SidebarStyle.clear)
        view.width = 18
        view.height = 22
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        view.margin = Thickness(left: 0, top: -3, right: 0, bottom: -3)
        view.verticalAlignment = .center
        view.isTabStop = false
        view.visibility = .collapsed
        mark.horizontalAlignment = .center
        view.content = mark
        try? AutomationProperties.setAccessibilityView(view, .raw)
        view.click.addHandler { _, _ in onPress() }
    }

    func show(isFolded next: Bool?) {
        guard next != isFolded else { return }
        isFolded = next
        if let next {
            SidebarStyle.showCaret(mark, isCollapsed: next, isHovering: true)
            try? ToolTipService.setToolTip(view, Self.title(isFolded: next))
        }
        place()
    }

    func show(isNear next: Bool) {
        guard next != isNear else { return }
        isNear = next
        place()
    }

    private func place() {
        view.visibility = isFolded == true || isFolded == false && isNear ? .visible : .collapsed
    }
}
