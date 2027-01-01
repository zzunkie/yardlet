import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum ConnectorSetupParts {
    static func column(spacing: Double = 8, _ contents: [UIElement] = []) -> StackPanel {
        let column = StackPanel()
        column.spacing = spacing
        for content in contents { column.children.append(content) }
        return column
    }

    static func scrolling(_ scroller: ScrollViewer, above parts: [FrameworkElement], spacing: Double = 12) -> Grid {
        let grid = Grid()
        grid.verticalAlignment = .top
        MailParts.rows(grid, [SidebarStyle.star] + parts.map { _ in SidebarStyle.auto })
        grid.children.append(scroller)
        for (index, part) in parts.enumerated() {
            let own = part.margin
            part.margin = Thickness(left: own.left, top: own.top + spacing, right: own.right, bottom: own.bottom)
            try? Grid.setRow(part, Int32(index + 1))
            grid.children.append(part)
        }
        return grid
    }

    static func line(spacing: Double = 8, _ contents: [FrameworkElement]) -> StackPanel {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = spacing
        for content in contents {
            content.verticalAlignment = .center
            line.children.append(content)
        }
        return line
    }

    static func scrolling(_ content: FrameworkElement) -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.content = content
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        return scroller
    }

    static func pair(_ wide: ConnectorField, _ narrow: ConnectorField) -> Grid {
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.pixels(190)])
        row.children.append(wide.view)
        try? Grid.setColumn(narrow.view, 1)
        row.children.append(narrow.view)
        return row
    }

    static let onDone = ThemeColor(light: .gray(1), dark: .gray(1), design: \.main)

    static func seal() -> FontIcon {
        ComposerParts.glyph("\u{E930}", size: 14, color: SidebarStyle.green)
    }

    static func columns(_ contents: [FrameworkElement], count: Int = 3, spacing: Double = 10, rowSpacing: Double = 2) -> Grid {
        let grid = Grid()
        grid.columnSpacing = spacing
        grid.rowSpacing = rowSpacing
        SidebarStyle.columns(grid, Array(repeating: SidebarStyle.star, count: count))
        for index in 0..<(contents.count + count - 1) / count {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
            for (column, content) in contents.dropFirst(index * count).prefix(count).enumerated() {
                try? Grid.setRow(content, Int32(index))
                try? Grid.setColumn(content, Int32(column))
                grid.children.append(content)
            }
        }
        return grid
    }

    static func heading(_ words: String) -> TextBlock {
        let block = SettingsGroup.groupTitle(words, isFirst: true)
        block.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        return block
    }

    static func smallHeading(_ words: String) -> TextBlock {
        let block = SettingsGroup.prose(words)
        block.fontWeight = UWP.FontWeight(weight: 600)
        try? AutomationProperties.setHeadingLevel(block, .level3)
        return block
    }

    static func word(_ words: String = "") -> TextBlock {
        let block = SettingsGroup.text(words, selectable: true)
        block.fontWeight = UWP.FontWeight(weight: 500)
        block.textWrapping = .noWrap
        return block
    }

    static func short(_ words: String, isTitle: Bool = false) -> TextBlock {
        let block = SettingsGroup.text(words, isTitle: isTitle)
        shorten(block)
        return block
    }

    static func shorten(_ block: TextBlock) {
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        if !block.text.isEmpty { try? ToolTipService.setToolTip(block, WholeWords.plain(block.text)) }
    }

    static func problem(_ words: String = "") -> TextBlock {
        let block = SettingsGroup.prose(words)
        block.foreground = SidebarStyle.red.brush
        block.visibility = words.isEmpty ? .collapsed : .visible
        return block
    }

    static func show(_ words: String?, in block: TextBlock) {
        WholeWords.show(words ?? "", in: block)
        block.visibility = (words ?? "").isEmpty ? .collapsed : .visible
    }

    static func tell(_ words: String, in block: TextBlock) {
        show(words, in: block)
        try? block.updateLayout()
        try? block.startBringIntoView()
        if ScreenReader.isInFront(block) { ScreenReader.say(words, from: block) }
    }

    static let outside = "\u{E8A7}"

    static func titled(_ title: String, glyph: String) -> StackPanel {
        let mark = FontIcon()
        mark.glyph = glyph
        mark.fontSize = 10
        let words = TextBlock()
        words.text = title
        return line(spacing: 5, [mark, words])
    }

    static func button(_ title: String, glyph: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = SettingsGroup.button("", action: action)
        button.content = titled(title, glyph: glyph)
        try? AutomationProperties.setName(button, title)
        return button
    }

    static func back(_ action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.control(title: L10n.string("All services"), glyph: ConversationStyle.Glyph.chevronLeft) {
            $0.title.fontWeight = UWP.FontWeight(weight: 400)
        }
        button.horizontalAlignment = .left
        button.margin = Thickness(left: -7, top: 0, right: 0, bottom: 0)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func more(_ name: String) -> Button {
        ComposerParts.iconButton("\u{E712}", name: name, foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
    }

    static func copyButton(named name: String, _ words: @escaping @MainActor () -> String?) -> Button {
        let button = ComposerParts.iconButton(ConversationStyle.Glyph.copy, name: name, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: 6, side: 24)
        let mark = ComposerParts.glyph(ConversationStyle.Glyph.copy)
        button.content = mark
        let feedback = CopyFeedback(name, mark: mark)
        button.click.addHandler { sender, _ in
            if let words = words() { feedback.show(ConversationStyle.copy(words, tells: false), on: sender as? Button) }
        }
        return button
    }

    static func link(_ title: String, action: @escaping @MainActor () -> Void) -> HyperlinkButton {
        let button = HyperlinkButton()
        button.content = title
        button.fontSize = 12
        button.padding = Thickness(left: 0, top: 2, right: 0, bottom: 2)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func link(_ title: String, url: URL) -> HyperlinkButton {
        let button = link(title) { WindowsBrowser.openLink(url) }
        button.content = titled(title, glyph: outside)
        try? AutomationProperties.setName(button, title)
        HoverHint.show(url.absoluteString, on: button)
        return button
    }

    static func links(of preset: ConnectorPreset) -> StackPanel? {
        guard let links = ConnectorSetupGuide.guide(for: preset)?.links, !links.isEmpty else { return nil }
        return line(spacing: 14, links.map { link($0.title, url: $0.url) })
    }

    static func wordButton(_ title: String, weight: UInt16 = 400, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button)
        button.content = title
        button.fontSize = 12
        button.fontWeight = UWP.FontWeight(weight: weight)
        button.padding = Thickness(left: 6, top: 3, right: 6, bottom: 4)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func onEnter(_ field: WinUI.Control, _ perform: @escaping @MainActor () -> Bool) {
        field.keyDown.addHandler { _, args in
            guard let args, args.key == .enter, perform() else { return }
            args.handled = true
        }
    }

    static func compact(_ field: WinUI.Control) {
        field.fontSize = 13
        field.minHeight = 28
        field.padding = Thickness(left: 8, top: 4, right: 6, bottom: 4)
        if field is PasswordBox { _ = field.resources?.insert("TextControlThemeMinHeight", 28.0) }
        if field is ComboBox { _ = field.resources?.insert("ComboBoxMinHeight", 28.0) }
    }

    static func confirm(_ fields: [ConnectorField], with button: Button, _ action: @escaping @MainActor () -> Void) {
        for field in fields {
            field.onSubmit = { if button.isEnabled { action() } }
        }
    }

    static func info(_ words: String) -> Grid {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ComposerParts.glyph("\u{E946}", size: 14, color: WindowsTheme.accent)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        row.children.append(mark)
        let block = SettingsGroup.text(words)
        block.fontSize = 13
        block.foreground = WindowsTheme.text.brush
        try? Grid.setColumn(block, 1)
        row.children.append(block)
        return row
    }

    static func code(_ words: String) -> TextBlock {
        let block = SettingsGroup.text(words, selectable: true)
        block.fontFamily = ConversationStyle.codeFont()
        return block
    }

    static func ending(_ start: UIElement, _ controls: [FrameworkElement]) -> Grid {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(start)
        let line = self.line(controls)
        line.verticalAlignment = .center
        try? Grid.setColumn(line, 1)
        row.children.append(line)
        return row
    }

    static func enable(_ button: Button, _ isEnabled: Bool) {
        button.isEnabled = isEnabled
        button.opacity = isEnabled ? 1 : 0.5
    }

    static func enable(_ button: Button, _ isEnabled: Bool, during work: ConnectorWork, or next: WinUI.Control?) {
        PressUnderWay.show(work.isBusy, on: button)
        guard !work.isBusy else { return }
        if !isEnabled { handOn(from: button, to: next) }
        enable(button, isEnabled)
    }

    static func handOn(from part: UIElement, to next: WinUI.Control?) {
        if KeptKeyboard(in: part) != nil, WindowKeyboard.mayMove(in: part) { KeptKeyboard.handOn(from: part, to: next) }
    }

    static func show(_ element: UIElement, when isShown: Bool) {
        element.visibility = isShown ? .visible : .collapsed
        (element as? ProgressRing)?.isActive = isShown
    }

    static func check(_ title: String, isOn: Bool, name: String? = nil,
                      change: @escaping @MainActor (Bool) -> Void) -> CheckBox {
        let box = CheckBox()
        box.content = title
        box.fontSize = 12
        box.minWidth = 0
        box.minHeight = 24
        box.padding = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        box.verticalContentAlignment = .center
        box.isChecked = isOn
        try? AutomationProperties.setName(box, name ?? title)
        box.click.addHandler { sender, _ in change((sender as? CheckBox)?.isChecked == true) }
        return box
    }

    static func services(_ services: [LocalConnectorService], chosen: Set<LocalConnectorService>,
                         change: @escaping @MainActor (LocalConnectorService, Bool) -> Void) -> Grid {
        columns(services.map { service in
            check(service.shortName, isOn: chosen.contains(service), name: service.name) { change(service, $0) }
        })
    }

    static func dot(_ state: ConnectorSettingsState) -> Ellipse {
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.fill = ConnectorSettings.color(state).brush
        return dot
    }

    static func ring(_ size: Double = 16) -> ProgressRing {
        let ring = ProgressRing()
        ring.width = size
        ring.height = size
        ring.minWidth = size
        ring.minHeight = size
        ring.isActive = true
        return ring
    }

    static func card(_ contents: [UIElement], spacing: Double = 8) -> Border {
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(10)
        card.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        card.child = column(spacing: spacing, contents)
        return card
    }

    static func list(_ rows: [UIElement], inset: Double, sides: Double = 12, radius: Double = 12) -> Border {
        let group = SettingsGroup()
        group.view.padding = Thickness(left: sides, top: 0, right: sides, bottom: 0)
        group.view.cornerRadius = ConversationStyle.corners(radius)
        for row in rows { group.append(row, padding: 8, separatorInset: inset) }
        return group.view
    }

    static func fold(_ title: FrameworkElement, name: String, isOpen: Bool, note: UIElement? = nil, _ contents: UIElement,
                     onToggle: @escaping @MainActor (Bool) -> Void = { _ in }) -> StackPanel {
        let caret = ConversationStyle.caret(isOpen: isOpen, size: 10)
        caret.width = 12
        title.verticalAlignment = .center
        let head = ConversationStyle.marked(caret, title, spacing: 6)
        caret.verticalAlignment = .center
        show(contents, when: isOpen)
        let button = ConversationStyle.disclosure(head, name: name, isOpen: isOpen) { isOpen in
            caret.glyph = isOpen ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
            show(contents, when: isOpen)
            onToggle(isOpen)
        }
        button.margin = Thickness(left: -2, top: 0, right: 0, bottom: 0)
        let parts: [UIElement?] = [button, note, contents]
        return column(spacing: 6, parts.compactMap { $0 })
    }
}

@MainActor
final class ConnectorWork {
    let problem = ConnectorSetupParts.problem()
    let ring = ConnectorSetupParts.ring()
    var onChange: @MainActor () -> Void = {}
    private(set) var isBusy = false
    private(set) var isLeft = false
    private let late: ConnectorLateWords
    private var task: Task<Void, Never>?

    init(late: ConnectorLateWords = .shared) {
        self.late = late
        ConnectorSetupParts.show(ring, when: false)
        problem.verticalAlignment = .center
    }

    func run(for name: String? = nil, _ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        show(nil)
        update()
        task = Task {
            do {
                try await action()
            } catch is CancellationError {
            } catch {
                show(error.localizedDescription)
                if isLeft, let name { late.tell(name, error.localizedDescription) }
            }
            isBusy = false
            task = nil
            update()
            guard problem.visibility == .visible else { return }
            try? problem.updateLayout()
            try? problem.startBringIntoView()
        }
    }

    func cancel() {
        task?.cancel()
    }

    func leave() { isLeft = true }

    func show(_ words: String?) {
        ConnectorSetupParts.show(words, in: problem)
    }

    private func update() {
        ConnectorSetupParts.show(ring, when: isBusy)
        onChange()
    }
}

@MainActor
final class ConnectorStateLine {
    let view = StackPanel()
    private let dot = ConnectorSetupParts.dot(.notConnected)
    private let word = ConnectorSetupParts.word()
    private let detail = SettingsGroup.prose()

    init(name: String? = nil, service: String? = nil, startsWithName: Bool = false) {
        view.spacing = 2
        view.verticalAlignment = .center
        let title = name.map { ConnectorSetupParts.short($0, isTitle: true) }
        if startsWithName, let title {
            title.verticalAlignment = .center
            let parts: [FrameworkElement?] = [service.map { SettingsGroup.text($0) }, dot, word]
            let line = ConnectorSetupParts.ending(title, parts.compactMap { $0 })
            line.horizontalAlignment = .left
            view.children.append(line)
        } else {
            let parts: [FrameworkElement?] = [dot, title, word]
            view.children.append(ConnectorSetupParts.line(spacing: 6, parts.compactMap { $0 }))
        }
        view.children.append(detail)
    }

    func show(_ state: ConnectorSettingsState, note: String? = nil, countsTools: Bool = false) {
        dot.fill = ConnectorSettings.color(state).brush
        word.text = state.word
        if countsTools, case let .connected(tools) = state {
            word.text += " · " + L10n.counted(tools, "%lld tool", "%lld tools")
        }
        var words = note ?? ""
        detail.foreground = WindowsTheme.secondaryText.brush
        if case let .error(reason) = state {
            words = reason
            detail.foreground = SidebarStyle.red.brush
        }
        ConnectorSetupParts.show(words, in: detail)
    }
}
