import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

enum NewTaskTitleForm: Equatable, Sendable {
    case large
    case small
    case two
    case three

    struct Widths: Equatable, Sendable {
        var before = 0.0
        var project = 0.0
        var after = 0.0
        var clear = 0.0

        var line: Double { before + project + after + clear }
    }

    var size: Double { self == .large ? 28 : 22 }

    static func fitting(large: Widths, small: Widths, in room: Double) -> NewTaskTitleForm {
        if large.line <= room { return .large }
        if small.line <= room || small.project == 0 { return .small }
        return small.after == 0 || small.line - small.before <= room ? .two : .three
    }
}

@MainActor
final class NewTaskTitle {
    let view = StackPanel()
    let computer = NewTaskHostPlace()
    var giveKeyboard: @MainActor () -> Void = {}
    private let title = Grid()
    private let destination = Grid()
    private let parent = Border()
    private var before: TextBlock?
    private var project: NewTaskProjectName?
    private var after: TextBlock?
    private var clear: Button?
    private var chip: Button?
    private var menus: [MenuFlyout] = []
    private var isWaiting: (@MainActor () -> Void)?
    private var widths: (large: NewTaskTitleForm.Widths, small: NewTaskTitleForm.Widths) = (.init(), .init())
    private var width: Double = 0
    private let isDesign: Bool

    init(isDesign: Bool = false) {
        self.isDesign = isDesign
        SidebarStyle.columns(title, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto,
                                     SidebarStyle.auto, SidebarStyle.star])
        MailParts.rows(title, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(title)
        view.children.append(computer.view)
        parent.horizontalAlignment = .center
        parent.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        parent.padding = Thickness(left: 10, top: 2, right: 4, bottom: 2)
        parent.maxWidth = 420
        parent.cornerRadius = ConversationStyle.corners(12)
        parent.background = WindowsTheme.subtleFill.brush
        parent.visibility = .collapsed
        view.children.append(parent)
        destination.horizontalAlignment = .center
        destination.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        view.children.append(destination)
        guard isDesign else { return }
        title.visibility = .collapsed
        parent.margin.top = 0
        destination.horizontalAlignment = .left
        destination.margin.top = 0
        destination.visibility = .collapsed
    }

    func showPlace(_ name: String, isChat: Bool, menu: @escaping @MainActor () -> MenuFlyout) {
        guard !menus.contains(where: \.isOpen) else {
            isWaiting = { [weak self] in self?.showPlace(name, isChat: isChat, menu: menu) }
            return
        }
        isWaiting = nil
        menus = []
        keepKeyboard(in: destination) {
            let control = NewTaskParts.destinationControl(name, isChat: isChat, menu: hold(menu()))
            chip = control
            destination.children.clear()
            destination.children.append(control)
            destination.visibility = .visible
        }
    }

    func show(_ kind: NewTaskHeroTitleKind, chip: (title: String, glyph: String)?,
              clear: @escaping @MainActor () -> Void, menu: @escaping @MainActor () -> MenuFlyout) {
        guard !menus.contains(where: \.isOpen) else {
            isWaiting = { [weak self] in self?.show(kind, chip: chip, clear: clear, menu: menu) }
            return
        }
        isWaiting = nil
        menus = []
        keepKeyboard(in: view) { draw(kind, chip: chip, clear: clear) { [weak self] in self?.hold(menu()) ?? menu() } }
    }

    private func keepKeyboard(in part: UIElement, _ change: () -> Void) {
        let kept = KeptKeyboard(in: part)
        change()
        guard let kept, !kept.stays(in: part) else { return }
        if kept.isByPointer { giveKeyboard() } else { kept.restore(in: part, or: chip ?? project?.view) }
    }

    private func hold(_ menu: MenuFlyout) -> MenuFlyout {
        menus.append(menu)
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in
                guard let self, !self.menus.contains(where: \.isOpen) else { return }
                self.isWaiting?()
            }
        }
        return menu
    }

    private func draw(_ kind: NewTaskHeroTitleKind, chip: (title: String, glyph: String)?,
                      clear: @escaping @MainActor () -> Void, menu: @MainActor () -> MenuFlyout) {
        let parts = kind.parts
        title.children.clear()
        before = parts.before.isEmpty ? nil : Self.text(parts.before)
        project = parts.project.map { NewTaskProjectName(Self.text($0), value: $0, menu: menu()) }
        after = parts.after.isEmpty ? nil : Self.text(parts.after)
        if let words = before ?? after { try? AutomationProperties.setHeadingLevel(words, .level1) }
        self.clear = parts.project == nil ? nil : Self.clearButton(clear)
        for part in [before, project?.view, after, self.clear] as [FrameworkElement?] {
            if let part { title.children.append(part) }
        }
        try? AutomationProperties.setName(title, kind.sentence)
        widths = (measured(.large), measured(.small))
        fit(width: width)

        destination.children.clear()
        self.chip = nil
        if let chip {
            let control = ComposerParts.control(title: chip.title, glyph: chip.glyph, chevron: true,
                                                name: L10n.string("Project"))
            control.flyout = menu()
            self.chip = control
            destination.children.append(control)
            destination.visibility = .visible
        } else {
            destination.visibility = .collapsed
        }
    }

    func showParent(_ name: String?, onClear: @escaping @MainActor () -> Void) {
        keepKeyboard(in: parent) { drawParent(name, onClear: onClear) }
    }

    private func drawParent(_ name: String?, onClear: @escaping @MainActor () -> Void) {
        parent.visibility = name == nil ? .collapsed : .visible
        guard let name else { return }
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let arrow = SidebarStyle.label("\u{21B3}", size: 12)
        row.children.append(arrow)
        let words = SidebarStyle.label(L10n.format("Nested under %@", name), size: 12)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let clear = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Clear parent task"), size: 9,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 8, side: 18)
        clear.click.addHandler { _, _ in onClear() }
        try? Grid.setColumn(clear, 2)
        row.children.append(clear)
        parent.child = row
    }

    func fit(width: Double) {
        self.width = width
        guard width > 0 else { return }
        let room = min(width - 2 * Double(NewTaskHomeLayout.inset), Double(NewTaskHomeLayout.composerWidth))
        let form = NewTaskTitleForm.fitting(large: widths.large, small: widths.small, in: room)
        resize(form.size)
        let clearRoom = clear.map { TextScale.shared.value.room($0.minWidth, holding: 11) + $0.margin.left } ?? 0
        place(before, row: 0, column: form == .two || form == .three ? nil : 1, room: room)
        place(project?.view, row: form == .two || form == .three ? 1 : 0, column: form == .three ? nil : 2, room: room)
        project?.words.maxWidth = max(0, form == .three ? room : room - clearRoom)
        let last = form == .three ? 2 : form == .two ? 1 : 0
        place(after, row: last, column: 3, room: room - clearRoom)
        place(clear, row: last, column: 4, room: nil)
    }

    private func place(_ part: FrameworkElement?, row: Int, column: Int?, room: Double?) {
        guard let part else { return }
        try? Grid.setRow(part, Int32(row))
        try? Grid.setColumn(part, Int32(column ?? 0))
        try? Grid.setColumnSpan(part, column == nil ? 6 : 1)
        part.horizontalAlignment = column == nil ? .center : .stretch
        part.margin.top = row == 0 ? 0 : 2
        if let room { part.maxWidth = max(0, room) }
    }

    private func resize(_ size: Double) {
        for text in [before, after].compactMap({ $0 }) where text.fontSize != size { text.fontSize = size }
        project?.resize(size)
        let side: Double = size == NewTaskTitleForm.large.size ? 20 : 18
        clear?.minWidth = side
        clear?.minHeight = side
    }

    private func measured(_ form: NewTaskTitleForm) -> NewTaskTitleForm.Widths {
        resize(form.size)
        func width(_ text: TextBlock?) -> Double {
            text?.maxWidth = .infinity
            return text.map(HomeRows.width) ?? 0
        }
        return .init(before: width(before), project: width(project?.words), after: width(after),
                     clear: clear.map { TextScale.shared.value.room($0.minWidth, holding: 11) + $0.margin.left } ?? 0)
    }

    private static func clearButton(_ clear: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Switch to chat"), size: 11,
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 10)
        button.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        button.click.addHandler { _, _ in clear() }
        return button
    }

    private static func text(_ words: String) -> TextBlock {
        let shown = words.last?.isWhitespace == true ? words + "\u{2060}" : words
        return ComposerParts.label(shown, size: NewTaskTitleForm.large.size, color: WindowsTheme.text, weight: 600)
    }
}

@MainActor
private final class NewTaskProjectName {
    let view = Button()
    let words: TextBlock
    private let dots = WinUI.Rectangle()

    init(_ words: TextBlock, value: String, menu: MenuFlyout) {
        self.words = words
        ComposerParts.styleFlat(view, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear, radius: 0)
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        dots.stroke = WindowsTheme.secondaryText.brush
        dots.strokeDashCap = .round
        dots.opacity = 0.6
        dots.verticalAlignment = .bottom
        dots.isHitTestVisible = false
        let content = Grid()
        content.children.append(words)
        content.children.append(dots)
        view.content = content
        view.flyout = menu
        try? AutomationProperties.setName(view, L10n.string("Project"))
        try? AutomationProperties.setItemStatus(view, value)
        try? ToolTipService.setToolTip(view, L10n.string("Project"))
    }

    func resize(_ size: Double) {
        guard words.fontSize != size || dots.strokeDashArray == nil else { return }
        words.fontSize = size
        let line = max(1, size / 18)
        let dashes = DoubleCollection()
        dashes.append(1)
        dashes.append(max(3, size / 7) / line)
        dots.strokeDashArray = dashes
        dots.strokeThickness = line
        dots.height = 4 * line
        dots.margin = Thickness(left: 0, top: 0, right: 0, bottom: -max(2, size * 0.08) - 3 * line)
        let top = RectangleGeometry()
        top.rect = WindowsFoundation.Rect(x: 0, y: 0, width: 4000, height: Float(line))
        dots.clip = top
    }
}
