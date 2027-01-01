import Foundation
import UWP
import WinUI

struct SidebarTitlePlace: Equatable {
    static let buttonSize: Double = 30
    static let leading: Double = 8
    static let trailing: Double = 7
    static var spacing: Double { NewDesign.isOn ? 2 : 6 }
    static var buttonHeight: Double { NewDesign.isOn ? 28 : buttonSize }
    static let hiddenWidth: Double = 154

    var sidebarWidth = DesktopSidebarWidth.standard
    var isShown = true
    var isOffered = true
    var offersNewTask = true
    var namesHost = false

    var width: Double {
        if isOffered, !isShown, !namesHost { return Self.hiddenWidth }
        guard isOffered, isShown, sidebarWidth.isFinite, sidebarWidth > 0 else { return DesktopSidebarWidth.standard }
        return sidebarWidth
    }

    var showsToggle: Bool { isOffered }
    var showsBell: Bool { isOffered && isShown }
    var showsNewTask: Bool { isOffered && offersNewTask }

    var brandLeading: Double { showsToggle ? Self.leading + Self.buttonSize + Self.spacing : 16 }

    var brandWidth: Double {
        let buttons = Double([showsBell, showsNewTask].filter(\.self).count)
        let room = buttons == 0 ? 12 : Self.trailing + buttons * (Self.buttonSize + Self.spacing)
        return max(0, width - brandLeading - room)
    }
}

@MainActor
final class SidebarTitleButtons {
    let view = Grid()
    private let toggle = SidebarTitleButtons.button("\u{E90C}", L10n.string("Hide sidebar"))
    private let newTask = SidebarTitleButtons.button(ComposerParts.Glyph.edit, L10n.string("New task"))
    private let bell: FrameworkElement
    private weak var splitter: SidebarSplitter?
    private var place: SidebarTitlePlace?
    private let keepsKeyboard = NewDesign.shows(.windowRoom)

    init(bell: FrameworkElement, splitter: SidebarSplitter, newTask open: @escaping @MainActor () -> Void) {
        self.bell = bell
        self.splitter = splitter
        view.height = WindowChrome.titleBarHeight
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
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
        WindowsShortcutPreferences.follow { [weak self] in
            self?.describe()
            return self != nil
        }
    }

    var interactive: [FrameworkElement] { [toggle, bell, newTask] }

    func show(_ next: SidebarTitlePlace) {
        guard next != place else { return }
        let before = place
        place = next
        view.width = next.width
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
        try? AutomationProperties.setName(toggle, title)
        try? ToolTipService.setToolTip(toggle, WindowsShortcut.toggleSidebar.named(title))
        try? ToolTipService.setToolTip(newTask, WindowsShortcut.newTask.named(L10n.string("New task")))
    }

    static func button(_ glyph: String, _ name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 14, foreground: WindowsTheme.text, fill: nil,
                                              radius: NewDesign.isOn ? 9 : SidebarTitlePlace.buttonSize / 2,
                                              side: SidebarTitlePlace.buttonSize)
        if NewDesign.isOn {
            button.minHeight = SidebarTitlePlace.buttonHeight
            button.width = SidebarTitlePlace.buttonSize
            button.height = SidebarTitlePlace.buttonHeight
        }
        return button
    }
}
