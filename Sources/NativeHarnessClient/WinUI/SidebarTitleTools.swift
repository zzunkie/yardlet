import Foundation
import UWP
import WinUI

@MainActor
final class SidebarTitleTools {
    struct Pair {
        let toggle: DesignTool
        let newTask: DesignTool

        @MainActor
        init(_ kind: WindowsDesignTool, open: @escaping @MainActor () -> Void) {
            toggle = DesignTool(kind, SidebarTitleButtons.toggleGlyph, name: L10n.string("Hide sidebar")) {}
            newTask = DesignTool(kind, ComposerParts.Glyph.edit, name: L10n.string("New task"), action: open)
        }
    }

    let inside: Pair
    private let outside: Pair
    private let search: DesignTool
    private let bell: FrameworkElement?
    private let insideRow = StackPanel()
    private let outsideRow = StackPanel()
    private let toggleGroup: DesignPanel
    private let newTaskGroup: DesignPanel

    init(bell: FrameworkElement, search open: @escaping @MainActor () -> Void, newTask: @escaping @MainActor () -> Void) {
        let bell = SidebarTitlePlace().hasBell ? bell : nil
        self.bell = bell
        inside = Pair(.sidebar, open: newTask)
        outside = Pair(.alone, open: newTask)
        search = DesignTool(.sidebar, "\u{E721}", name: L10n.string("Search"), action: open)
        toggleGroup = DesignTool.group([outside.toggle])
        newTaskGroup = DesignTool.group([outside.newTask])
        insideRow.spacing = Double(DesignTitleBarMetrics.insideToolGap)
        insideRow.horizontalAlignment = .right
        insideRow.margin = DesignParts.sides(0, 0, SidebarTitlePlace.trailing)
        for part in [search.view, bell, inside.newTask.view, inside.toggle.view] as [FrameworkElement?] {
            guard let part else { continue }
            insideRow.children.append(part)
        }
        outsideRow.spacing = TitleBarLook.toolGap
        outsideRow.horizontalAlignment = .left
        outsideRow.margin = DesignParts.sides(SidebarTitlePlace.designLead + TitleBarLook.toolGap, 0, 0)
        for part in [toggleGroup.view, newTaskGroup.view] { outsideRow.children.append(part) }
        for row in [insideRow, outsideRow] {
            row.orientation = .horizontal
            row.verticalAlignment = .center
            row.visibility = .collapsed
        }
    }

    var parts: [FrameworkElement] { [insideRow, outsideRow] }
    var toggles: [Button] { [inside.toggle.button, outside.toggle.button] }

    var buttons: [FrameworkElement] {
        [search.button] + [bell].compactMap { $0 }
            + [inside.newTask.button, inside.toggle.button, outside.toggle.button, outside.newTask.button]
    }

    var shown: [FrameworkElement] {
        if insideRow.visibility == .visible { return [insideRow] }
        return outsideRow.visibility == .visible ? [toggleGroup.view, newTaskGroup.view] : []
    }

    func show(_ place: SidebarTitlePlace) {
        let isInside = place.isOffered && place.isShown, isOutside = place.isOffered && !place.isShown
        if isInside { insideRow.visibility = .visible }
        if isOutside { outsideRow.visibility = .visible }
        if let bell { KeptKeyboard.show(bell, when: place.showsBell, or: isOutside ? outside.toggle.button : inside.toggle.button) }
        KeptKeyboard.show(inside.newTask.view, when: place.showsNewTask, or: inside.toggle.button)
        KeptKeyboard.show(newTaskGroup.view, when: place.showsNewTask, or: outside.toggle.button)
        KeptKeyboard.show(insideRow, when: isInside, or: isOutside ? outside.toggle.button : nil)
        KeptKeyboard.show(outsideRow, when: isOutside, or: isInside ? inside.toggle.button : nil)
    }

    func describe(toggle title: String, _ action: SidebarNewAction) {
        let words = action.title, hint = action == .task ? WindowsShortcut.newTask.named(words) : words
        for pair in [inside, outside] {
            try? AutomationProperties.setName(pair.toggle.button, title)
            try? ToolTipService.setToolTip(pair.toggle.button, WindowsShortcut.toggleSidebar.named(title))
            try? AutomationProperties.setName(pair.newTask.button, words)
            try? ToolTipService.setToolTip(pair.newTask.button, hint)
        }
        try? ToolTipService.setToolTip(search.button, WindowsShortcut.palette.named(L10n.string("Search")))
    }
}
