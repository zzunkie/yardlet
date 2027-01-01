import Foundation
import UWP
import WinUI

struct SidebarTitlePlace: Equatable {
    static let buttonSize: Double = 30
    static let leading: Double = 8
    static let trailing: Double = 7
    static let spacing: Double = 6
    static let hiddenWidth: Double = 154
    static let designLead = Double(DesignSpaceMetrics.s4)
    static let designHiddenWidth = Double(DesignTitleBarMetrics.collapsedWidth(lead: DesignSpaceMetrics.s4, scale: 1))
    private static let brandLead: Double = 16

    var sidebarWidth = DesktopSidebarWidth.standard
    var isShown = true
    var isOffered = true
    var offersNewTask = true
    var namesHost = false
    var isDesign = NewDesign.shows(.titleBar)
    var hasActivityTab = NewDesign.shows(.sidebarTabs)

    var width: Double {
        if isOffered, !isShown, !namesHost { return isDesign ? Self.designHiddenWidth : Self.hiddenWidth }
        guard isOffered, isShown, sidebarWidth.isFinite, sidebarWidth > 0 else { return DesktopSidebarWidth.standard }
        return sidebarWidth
    }

    var showsToggle: Bool { isOffered }
    var hasBell: Bool { !(isDesign && hasActivityTab) }
    var showsBell: Bool { isOffered && isShown && hasBell }
    var showsSearch: Bool { isDesign && isOffered && isShown }
    var showsNewTask: Bool { isOffered && offersNewTask }

    var brandLeading: Double {
        if isDesign { return isOffered && !isShown ? Self.designHiddenWidth : Self.brandLead }
        return showsToggle ? Self.leading + Self.buttonSize + Self.spacing : Self.brandLead
    }

    var brandWidth: Double {
        if isDesign { return max(0, width - brandLeading - designToolsRoom) }
        let buttons = Double([showsBell, showsNewTask].filter(\.self).count)
        let room = buttons == 0 ? 12 : Self.trailing + buttons * (Self.buttonSize + Self.spacing)
        return max(0, width - brandLeading - room)
    }

    private var designToolsRoom: Double {
        guard isOffered, isShown else { return 12 }
        let count = Double([showsSearch, showsBell, showsNewTask, showsToggle].filter(\.self).count)
        return Double(DesignSpaceMetrics.s8) + count * Double(DesignSidebarToolMetrics.width)
            + (count - 1) * Double(DesignTitleBarMetrics.insideToolGap) + Self.trailing
    }
}

@MainActor
final class SidebarTitleButtons {
    static let toggleGlyph = "\u{E90C}"

    let view = Grid()
    private let toggle: Button
    private let newTask: Button
    private let design: SidebarTitleTools?
    private let bell: FrameworkElement
    private weak var splitter: SidebarSplitter?
    private var place: SidebarTitlePlace?
    private let keepsKeyboard = NewDesign.shows(.windowRoom)
    var newAction = SidebarNewAction.task {
        didSet { if newAction != oldValue { describe() } }
    }

    init(bell: FrameworkElement, splitter: SidebarSplitter, search: @escaping @MainActor () -> Void,
         newTask open: @escaping @MainActor () -> Void) {
        let design = TitleBarLook.shown.isDesign ? SidebarTitleTools(bell: bell, search: search, newTask: open) : nil
        self.design = design
        toggle = design?.inside.toggle.button ?? Self.button(Self.toggleGlyph, L10n.string("Hide sidebar"))
        newTask = design?.inside.newTask.button ?? Self.button(ComposerParts.Glyph.edit, L10n.string("New task"))
        self.bell = bell
        self.splitter = splitter
        view.height = WindowChrome.titleBarHeight
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        if let design {
            for part in design.parts { view.children.append(part) }
            for button in design.toggles { button.click.addHandler { [weak self] _, _ in self?.splitter?.toggle() } }
        } else {
            placePlain(open)
        }
        WindowsShortcutPreferences.follow { [weak self] in
            self?.describe()
            return self != nil
        }
    }

    private func placePlain(_ open: @escaping @MainActor () -> Void) {
        toggle.horizontalAlignment = .left
        toggle.margin = Thickness(left: SidebarTitlePlace.leading, top: 0, right: 0, bottom: 0)
        toggle.click.addHandler { [weak self] _, _ in self?.splitter?.toggle() }
        view.children.append(toggle)
        newTask.click.addHandler { _, _ in open() }
        let end = StackPanel()
        end.orientation = .horizontal
        end.spacing = SidebarTitlePlace.spacing
        end.horizontalAlignment = .right
        end.verticalAlignment = .center
        end.margin = Thickness(left: 0, top: 0, right: SidebarTitlePlace.trailing, bottom: 0)
        end.children.append(bell)
        end.children.append(newTask)
        view.children.append(end)
    }

    var interactive: [FrameworkElement] { design?.shown ?? all }
    var all: [FrameworkElement] { design?.buttons ?? [toggle, bell, newTask] }

    func show(_ next: SidebarTitlePlace) {
        guard next != place else { return }
        let before = place
        place = next
        view.width = next.width
        if let design {
            design.show(next)
            if before?.isShown != next.isShown { describe() }
            return
        }
        toggle.visibility = next.showsToggle ? .visible : .collapsed
        if keepsKeyboard, before?.showsBell == true, !next.showsBell, bell.focusState != .unfocused {
            _ = try? toggle.focus(.programmatic)
        }
        bell.visibility = next.showsBell ? .visible : .collapsed
        newTask.visibility = next.showsNewTask ? .visible : .collapsed
        if before?.isShown != next.isShown { describe() }
    }

    private func describe() {
        let title = L10n.string(place?.isShown == false ? "Show sidebar" : "Hide sidebar")
        if let design { return design.describe(toggle: title, newAction) }
        try? AutomationProperties.setName(toggle, title)
        try? ToolTipService.setToolTip(toggle, WindowsShortcut.toggleSidebar.named(title))
        try? ToolTipService.setToolTip(newTask, WindowsShortcut.newTask.named(L10n.string("New task")))
    }

    static func button(_ glyph: String, _ name: String) -> Button {
        let isDesign = TitleBarLook.shown.isDesign, side = SidebarTitlePlace.buttonSize
        let radius = isDesign ? WindowsDesignTool.sidebar.radius(height: side) : side / 2
        let button = ComposerParts.iconButton(glyph, name: name, size: 14, foreground: WindowsTheme.text, fill: nil,
                                              radius: radius, side: side)
        if isDesign { button.minHeight = WindowsDesignTool.sidebar.height }
        return button
    }
}
