import Foundation
import UWP
import WinUI

@MainActor
final class SettingsPageFrame {
    let view = Grid()
    private let page = Grid()
    private let title = TextBlock()
    private let body = Border()
    private let scroller = ScrollViewer()
    private let highlight = SettingsHighlight()

    init(notes: [UIElement] = []) {
        SidebarStyle.columns(view, [SidebarStyle.pixels(SettingsStyle.listWidth), SidebarStyle.star])
        let column = StackPanel()
        column.padding = Thickness(left: SettingsStyle.pageInset, top: SettingsStyle.pageInset,
                                   right: SettingsStyle.pageInset, bottom: 2 * SettingsStyle.pageInset)
        title.fontSize = SettingsStyle.titleFontSize
        title.lineHeight = SettingsStyle.titleHeight
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: SettingsStyle.headerSpacing)
        try? AutomationProperties.setHeadingLevel(title, .level1)
        for part in [title] + notes + [body] as [UIElement] { column.children.append(part) }
        page.maxWidth = 860
        page.children.append(column)
        page.children.append(highlight.layer)
        scroller.content = page
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setColumn(scroller, 1)
        view.children.append(scroller)
    }

    func add(_ navigation: SettingsNavigation) {
        view.children.insertAt(0, navigation.view)
    }

    var isEmpty: Bool { body.child == nil }

    func show(_ section: SettingsSection, panel: UIElement) {
        highlight.hide()
        title.text = section.title
        body.child = panel
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    func point(at place: FrameworkElement?) {
        guard let place else { return highlight.hide() }
        try? view.updateLayout()
        highlight.show(place, in: scroller)
    }
}
