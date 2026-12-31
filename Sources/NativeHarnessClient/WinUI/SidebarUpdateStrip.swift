import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class SidebarUpdateStrip {
    private static let height = 32.0
    let view = Border()
    private let read: () -> MenuBarMenu.UpdateLine?
    private let onRestart: () -> Void
    private var shown: MenuBarMenu.UpdateLine?
    private var place = NewPlace()

    init(read: @escaping () -> MenuBarMenu.UpdateLine?, onRestart: @escaping () -> Void) {
        self.read = read
        self.onRestart = onRestart
        view.margin = Thickness(left: SidebarStyle.rowInset, top: 2, right: SidebarStyle.rowInset, bottom: 4)
        SidebarStyle.least(Self.height, of: view)
        view.cornerRadius = ConversationStyle.corners(SidebarStyle.rowCornerRadius)
        view.background = WindowsTheme.hoverFill.brush
        view.visibility = .collapsed
        KeyboardRest.prepare(view)
        follow()
    }

    private func follow() {
        let line = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard line != shown else { return }
        shown = line
        place.appear()
        if line == .waiting, KeptKeyboard(in: view.child) != nil { KeyboardRest.take(in: view) }
        KeptKeyboard.keep(in: view) { view.child = line.map { $0 == .waiting ? waiting($0) : ready($0) } }
        view.visibility = line == nil ? .collapsed : .visible
        guard KeyboardRest.has(view), let button = view.child as? Button else { return }
        try? button.updateLayout()
        WindowKeyboard.give(to: button)
    }

    private func waiting(_ line: MenuBarMenu.UpdateLine) -> FrameworkElement {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 6
        row.margin = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        let clock = SidebarStyle.glyph("\u{E823}", size: 11, color: WindowsTheme.tertiaryText)
        clock.verticalAlignment = .center
        row.children.append(clock)
        let title = SidebarStyle.label(line.title, size: SidebarStyle.titleFontSize)
        row.children.append(title)
        HoverHint.show(line.help, on: title, over: view)
        return row
    }

    private func ready(_ line: MenuBarMenu.UpdateLine) -> FrameworkElement {
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.verticalAlignment = .stretch
        button.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let title = SidebarStyle.label(line.title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
        title.fontWeight = UWP.FontWeight(weight: 500)
        title.textTrimming = .characterEllipsis
        title.verticalAlignment = .center
        row.children.append(title)
        let arrow = SidebarStyle.glyph("\u{E72A}", size: 10, color: WindowsTheme.tertiaryText)
        arrow.verticalAlignment = .center
        try? Grid.setColumn(arrow, 1)
        row.children.append(arrow)
        button.content = row
        button.pointerEntered.addHandler { _, _ in arrow.foreground = WindowsTheme.secondaryText.brush }
        button.pointerExited.addHandler { _, _ in arrow.foreground = WindowsTheme.tertiaryText.brush }
        try? AutomationProperties.setName(button, line.title)
        KeptKeyboard.name(button, "restart to update")
        HoverHint.show(line.help, on: button, over: view)
        button.click.addHandler { [weak self] _, _ in
            if self?.place.takesPress == true { self?.onRestart() }
        }
        return button
    }
}
