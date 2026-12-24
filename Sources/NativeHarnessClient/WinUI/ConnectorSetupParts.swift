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
        let block = SettingsGroup.text(words)
        block.fontWeight = UWP.FontWeight(weight: 600)
        try? AutomationProperties.setHeadingLevel(block, .level3)
        return block
    }

    static func word(_ words: String = "") -> TextBlock {
        let block = SettingsGroup.text(words)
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
        if !block.text.isEmpty { try? ToolTipService.setToolTip(block, block.text) }
    }

    static func problem(_ words: String = "") -> TextBlock {
        let block = SettingsGroup.text(words)
        block.foreground = SidebarStyle.red.brush
        block.isTextSelectionEnabled = true
        block.visibility = words.isEmpty ? .collapsed : .visible
        return block
    }

    static func show(_ words: String?, in block: TextBlock) {
        block.text = words ?? ""
        block.visibility = (words ?? "").isEmpty ? .collapsed : .visible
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
                                              fill: nil, radius: 6)
        button.width = 24
        button.height = 24
        button.click.addHandler { _, _ in
            if let words = words() { ConversationStyle.copy(words) }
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
        try? ToolTipService.setToolTip(button, url.absoluteString)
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
        let block = SettingsGroup.text(words)
        block.fontFamily = ConversationStyle.codeFont()
        block.isTextSelectionEnabled = true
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

    static func show(_ element: UIElement, when isShown: Bool) {
        element.visibility = isShown ? .visible : .collapsed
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

    init() {
        ConnectorSetupParts.show(ring, when: false)
        problem.verticalAlignment = .center
    }

    func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        show(nil)
        update()
        Task {
            do {
                try await action()
            } catch is CancellationError {
            } catch {
                show(error.localizedDescription)
            }
            isBusy = false
            update()
            guard problem.visibility == .visible else { return }
            try? problem.updateLayout()
            try? problem.startBringIntoView()
        }
    }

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
    private let detail = SettingsGroup.text("")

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
        detail.isTextSelectionEnabled = true
        view.children.append(detail)
    }

    func show(_ state: ConnectorSettingsState, note: String? = nil, countsTools: Bool = false) {
        dot.fill = ConnectorSettings.color(state).brush
        word.text = state.word
        if countsTools, case let .connected(tools) = state {
            word.text += " · " + L10n.format("%lld tools", Int64(tools))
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

@MainActor
final class ConnectorField {
    let view = StackPanel()
    var onChange: @MainActor () -> Void = {}
    var onSubmit: (@MainActor () -> Void)?
    private let open: TextBox?
    private let secret: PasswordBox?
    private let problem = ConnectorSetupParts.problem()
    private let validate: @MainActor (String) -> ConnectorSetupAssistant.Validation

    init(_ title: String, isSecret: Bool = false, placeholder: String = "",
         validate: @escaping @MainActor (String) -> ConnectorSetupAssistant.Validation = { _ in .valid }) {
        self.validate = validate
        view.spacing = 3
        if isSecret {
            let field = PasswordBox()
            field.header = title
            secret = field
            open = nil
            view.children.append(field)
            try? AutomationProperties.setName(field, title)
        } else {
            let field = TextBox()
            field.header = title
            field.placeholderText = placeholder
            open = field
            secret = nil
            view.children.append(field)
            try? AutomationProperties.setName(field, title)
        }
        view.children.append(problem)
        open?.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        secret?.passwordChanged.addHandler { [weak self] _, _ in self?.changed() }
        for field in [open, secret] as [WinUI.Control?] {
            if let field { ConnectorSetupParts.onEnter(field) { [weak self] in self?.submit() == true } }
        }
    }

    var text: String {
        get { open?.text ?? secret?.password ?? "" }
        set {
            open?.text = newValue
            secret?.password = newValue
        }
    }

    var isEnabled = true {
        didSet {
            open?.isEnabled = isEnabled
            secret?.isEnabled = isEnabled
        }
    }

    var validation: ConnectorSetupAssistant.Validation { validate(text) }
    var isValid: Bool { validation.isValid }

    func focusWhenShown() {
        view.loaded.addHandler { [weak self] _, _ in
            _ = try? self?.open?.focus(.programmatic)
        }
    }

    private func changed() {
        ConnectorSetupParts.show(validation.message, in: problem)
        onChange()
    }

    private func submit() -> Bool {
        guard let onSubmit else { return false }
        changed()
        onSubmit()
        return true
    }
}

@MainActor
final class ConnectorSetupSteps {
    let view = StackPanel()
    private let heading: TextBlock
    private let progress = SettingsGroup.text("")
    private let list = StackPanel()
    private let make: @MainActor () -> ConnectorSetupAssistant?
    private let contents: [ConnectorSetupAssistant.StepID: FrameworkElement]
    private let canMark: @MainActor (ConnectorSetupAssistant.StepID) -> Bool
    private let hides: @MainActor (ConnectorSetupAssistant.StepID) -> Bool
    private var rows: [Row] = []

    init(title: String, contents: [ConnectorSetupAssistant.StepID: FrameworkElement],
         canMark: @escaping @MainActor (ConnectorSetupAssistant.StepID) -> Bool,
         hides: @escaping @MainActor (ConnectorSetupAssistant.StepID) -> Bool = { _ in false },
         make: @escaping @MainActor () -> ConnectorSetupAssistant?) {
        self.make = make
        self.contents = contents
        self.canMark = canMark
        self.hides = hides
        heading = ConnectorSetupParts.heading(title)
        view.spacing = 8
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.children.append(heading)
        progress.verticalAlignment = .center
        try? Grid.setColumn(progress, 1)
        header.children.append(progress)
        view.children.append(header)
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(10)
        card.padding = Thickness(left: 12, top: 4, right: 12, bottom: 4)
        card.child = list
        view.children.append(card)
    }

    var title: String {
        get { heading.text }
        set { heading.text = newValue }
    }

    static var opened: Set<ConnectorSetupAssistant.StepID> { ConnectorSetupProgress.decode(saved) }

    private static var saved: String {
        get { UserDefaults.yardlet.string(forKey: ConnectorSetupProgress.key) ?? "" }
        set { UserDefaults.yardlet.set(newValue, forKey: ConnectorSetupProgress.key) }
    }

    func refresh() {
        guard let assistant = make() else { return }
        let shown = assistant.steps.enumerated().filter { !hides($0.element.id) }
        if rows.map(\.id) != shown.map(\.element.id) { rebuild(shown.map(\.element.id)) }
        progress.text = assistant.isComplete ? L10n.string("All set")
            : L10n.format("%lld of %lld done", Int64(assistant.doneCount), Int64(assistant.steps.count))
        progress.foreground = (assistant.isComplete ? SidebarStyle.green : WindowsTheme.secondaryText).brush
        for (row, (index, step)) in zip(rows, shown) {
            row.show(step, number: index + 1, isCurrent: assistant.current == step.id, canMark: canMark(step.id))
        }
    }

    private func rebuild(_ ids: [ConnectorSetupAssistant.StepID]) {
        let gone = rows.filter { !ids.contains($0.id) }
        var kept = Dictionary(uniqueKeysWithValues: rows.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        for row in gone {
            var index: UInt32 = 0
            if list.children.indexOf(row.view, &index) { list.children.removeAt(index) }
            row.release()
        }
        rows = ids.enumerated().map { index, id in
            if let row = kept.removeValue(forKey: id) { return row }
            let row = Row(id: id, content: contents[id], onOpen: { [weak self] in self?.mark(id) },
                          onToggle: { [weak self] in self?.save(ConnectorSetupProgress.toggled(id, in: Self.saved)) })
            list.children.insertAt(UInt32(index), row.view)
            return row
        }
        for (index, row) in rows.enumerated() { row.showSeparator(index > 0) }
    }

    func mark(_ id: ConnectorSetupAssistant.StepID) {
        save(ConnectorSetupProgress.marked(id, in: Self.saved))
    }

    func forgetMailSteps() {
        save(ConnectorSetupProgress.withoutMailSteps(Self.saved))
    }

    private func save(_ steps: String) {
        Self.saved = steps
        refresh()
    }

    @MainActor
    private final class Row {
        let id: ConnectorSetupAssistant.StepID
        let view = StackPanel()
        private let separator = Border()
        private let line = Grid()
        private let marker = Button()
        private let circle = Border()
        private let number = TextBlock()
        private let title = SettingsGroup.text("", isTitle: true)
        private let detail = SettingsGroup.text("")
        private let opener = Button()
        private let copies = StackPanel()
        private let body = StackPanel()
        private let content: FrameworkElement?
        private var step: ConnectorSetupAssistant.Step?

        init(id: ConnectorSetupAssistant.StepID, content: FrameworkElement?, onOpen: @escaping @MainActor () -> Void,
             onToggle: @escaping @MainActor () -> Void) {
            self.id = id
            self.content = content
            separator.height = 1
            separator.background = WindowsTheme.separator.brush
            separator.margin = Thickness(left: 30, top: 0, right: 0, bottom: 0)
            view.children.append(separator)
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            line.columnSpacing = 10
            line.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
            view.children.append(line)
            circle.width = 20
            circle.height = 20
            circle.cornerRadius = ConversationStyle.corners(10)
            circle.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            number.fontSize = 11
            number.fontWeight = UWP.FontWeight(weight: 700)
            number.horizontalAlignment = .center
            number.verticalAlignment = .center
            circle.child = number
            ComposerParts.styleFlat(marker, radius: 10)
            marker.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            marker.verticalAlignment = .top
            marker.content = circle
            marker.click.addHandler { _, _ in onToggle() }
            line.children.append(marker)

            let top = Grid()
            top.columnSpacing = 8
            SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
            title.verticalAlignment = .center
            top.children.append(title)
            opener.visibility = .collapsed
            opener.click.addHandler { [weak self] _, _ in
                guard let link = self?.step?.link else { return }
                onOpen()
                WindowsBrowser.openLink(link.url)
            }
            try? Grid.setColumn(opener, 1)
            top.children.append(opener)
            body.spacing = 6
            body.children.append(top)
            body.children.append(detail)
            copies.orientation = .horizontal
            copies.spacing = 6
            body.children.append(copies)
            if let content { body.children.append(content) }
            try? Grid.setColumn(body, 1)
            line.children.append(body)
        }

        func showSeparator(_ isShown: Bool) {
            ConnectorSetupParts.show(separator, when: isShown)
        }

        func release() {
            guard let content else { return }
            var index: UInt32 = 0
            if body.children.indexOf(content, &index) { body.children.removeAt(index) }
        }

        func show(_ step: ConnectorSetupAssistant.Step, number place: Int, isCurrent: Bool, canMark: Bool) {
            let earlier = self.step
            self.step = step
            let isOpen = !step.isDone || isCurrent
            let fill = step.isDone ? SidebarStyle.green : WindowsTheme.accent
            circle.background = step.isDone || isCurrent ? fill.brush : WindowsTheme.elevated.brush
            circle.borderBrush = (step.isDone || isCurrent ? fill : WindowsTheme.separator).brush
            number.text = step.isDone ? "✓" : "\(place)"
            number.foreground = step.isDone || isCurrent ? WindowsTheme.onAccent.brush : WindowsTheme.secondaryText.brush
            marker.isHitTestVisible = canMark
            marker.isTabStop = canMark
            try? AutomationProperties.setName(marker, (step.isDone ? L10n.string("Mark as not done") : L10n.string("Mark as done"))
                + ", " + step.title)
            title.text = step.title
            title.foreground = (step.isDone && !isCurrent ? WindowsTheme.secondaryText : WindowsTheme.text).brush
            detail.text = step.detail ?? ""
            detail.visibility = step.detail != nil && isOpen ? .visible : .collapsed
            opener.content = step.link?.title ?? ""
            opener.visibility = step.link == nil ? .collapsed : .visible
            try? AutomationProperties.setName(opener, step.link.map { "\($0.title), \(step.title)" } ?? "")
            copies.visibility = step.copies.isEmpty || !isOpen ? .collapsed : .visible
            if earlier?.copies.map(\.label) != step.copies.map(\.label) { drawCopies(step.copies.map(\.label)) }
            try? AutomationProperties.setName(view, "\(step.title), \(step.isDone ? L10n.string("Done") : L10n.string("Not done"))")
        }

        private func drawCopies(_ labels: [String]) {
            copies.children.clear()
            for label in labels {
                let button = SettingsGroup.button(L10n.format("Copy %@", label)) { [weak self] in
                    guard let value = self?.step?.copies.first(where: { $0.label == label })?.value else { return }
                    ConversationStyle.copy(value)
                }
                button.fontSize = 12
                copies.children.append(button)
            }
        }
    }
}
