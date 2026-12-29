import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskHarnessSettingsDialog {
    private static let width: Double = 620
    private static let height: Double = 400
    private let model: AppModel
    private let task: SessionRecord
    private let log: QAEventLog
    private let source: HarnessSettingsSource
    private let dialog = ContentDialog()
    private let progress = ConversationStyle.spinner(size: 14)
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh capabilities"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let sections = StackPanel()
    private let scroller = ScrollViewer()
    private let page = StackPanel()
    private let question = Border()
    private let messages = StackPanel()
    private let place = SettingsGroup.text("")
    private var section: HarnessSettingsSection
    private var content = HarnessSettingsSheetContent()
    private var drawn: Page?
    private var drawnSections: Sections?
    private var sectionButtons: [(section: HarnessSettingsSection, button: Button)] = []
    private var drawnMessages: [String] = []
    private var selectors: [String: (button: Button, title: TextBlock)] = [:]
    private var switches: [HarnessSwitchRow] = []
    private var isOpen = true
    private var generation = 0

    private struct Page: Equatable {
        var section: HarnessSettingsSection
        var controls: [HarnessSettingsControl] = []
        var notes: [String] = []
        var items: [HarnessSettingsListItem] = []
        var switchNote: String?
        var isLoading = false
    }

    private struct Sections: Equatable {
        var all: [HarnessSettingsSection]
        var shown: HarnessSettingsSection
    }

    private var actions: HarnessSettingsActions
    private var asker: String?

    init(model: AppModel, task: SessionRecord, section: HarnessSettingsSection = .controls, log: QAEventLog,
         fork: @escaping @MainActor () async -> Void) {
        self.model = model
        self.task = task
        self.section = section
        self.log = log
        source = HarnessSettingsSource(harness: task.harness)
        let dialog = dialog
        actions = HarnessSettingsActions(model: model, session: task, dismiss: { try? dialog.hide() })
        actions.fork = fork
    }

    func show(in owner: FrameworkElement) {
        let window = owner.xamlRoot?.size
        let width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        let frame = StackPanel()
        frame.spacing = 12
        frame.width = width
        frame.children.append(makeHeader())
        sections.orientation = .horizontal
        sections.spacing = 4
        try? AutomationProperties.setName(sections, L10n.string("Harness settings sections"))
        sections.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .left || args.key == .right else { return }
            args.handled = true
            self.moveSection(by: args.key == .left ? -1 : 1)
        }
        frame.children.append(sections)
        question.visibility = .collapsed
        frame.children.append(question)
        page.spacing = 12
        KeyboardRest.prepare(page)
        scroller.content = page
        scroller.height = min(Self.height, max(160, Double(window?.height ?? 0) - 330))
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        frame.children.append(scroller)
        messages.spacing = 5
        frame.children.append(messages)

        _ = dialog.resources?.insert("ContentDialogMaxWidth", width + 48)
        dialog.title = L10n.string("Harness settings")
        dialog.content = frame
        dialog.closeButtonText = L10n.string("Done")
        dialog.place(over: owner.xamlRoot)
        dialog.begins { [weak self] in
            guard let self, let shown = self.drawnSections, shown.all.count > 1 else { return }
            self.focus(shown.shown)
        }
        follow()
        log.write("harness settings: shown")
        let isLoaded = model.hasLoadedHarnessSettings(for: task)
        Task { await actions.open(source, sourceIsLoaded: isLoaded) }
        Task {
            _ = try? await dialog.showAsync()?.get()
            isOpen = false
            generation += 1
        }
    }

    private func makeHeader() -> Grid {
        let header = Grid()
        header.columnSpacing = 12
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let mark = HarnessIcon.element(for: task.harness, size: 20) {
            mark.verticalAlignment = .center
            header.children.append(mark)
        }
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(SettingsGroup.text(task.harness.displayName, isTitle: true))
        place.textWrapping = .noWrap
        place.textTrimming = .characterEllipsis
        words.children.append(place)
        try? Grid.setColumn(words, 1)
        header.children.append(words)
        try? Grid.setColumn(progress, 2)
        header.children.append(progress)
        refresh.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            Task { await self.actions.refresh(self.source) }
        }
        try? Grid.setColumn(refresh, 3)
        header.children.append(refresh)
        return header
    }

    private func follow() {
        guard isOpen else { return }
        generation += 1
        let reading = generation
        let current: SessionRecord
        (content, current) = withObservationTracking {
            (model.harnessSettings(for: task), model.current(task))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == reading else { return }
                self.follow()
            }
        }
        place.text = "\(current.title) · \(current.workspaceURL.lastPathComponent)"
        draw()
    }

    private func draw() {
        let visible = content.section(named: section.rawValue)
        ConnectorSetupParts.show(progress, when: content.isLoading)
        drawSections(Sections(all: content.sections, shown: visible))
        drawPage(visible)
        drawMessages()
    }

    private func drawSections(_ shown: Sections) {
        guard shown != drawnSections else { return }
        let isLate = drawnSections?.all.count == 1 && shown.all.count > 1 && refresh.focusState != .unfocused
        let takesFocus = drawnSections != nil && drawnSections?.shown != shown.shown || isLate
        drawnSections = shown
        sections.visibility = shown.all.count > 1 ? .visible : .collapsed
        sections.children.clear()
        sectionButtons = []
        for option in shown.all {
            let button = SidePanelParts.segment(option.title, isOn: option == shown.shown) { [weak self] in
                self?.open(option)
            }
            try? AutomationProperties.setHelpText(button, L10n.string("Use the left and right arrow keys to switch sections."))
            sections.children.append(button)
            sectionButtons.append((option, button))
        }
        if takesFocus { focus(shown.shown) }
    }

    private func focus(_ option: HarnessSettingsSection) {
        try? sections.updateLayout()
        if let button = sectionButtons.first(where: { $0.section == option })?.button { WindowKeyboard.give(to: button) }
    }

    private func moveSection(by offset: Int) {
        guard let shown = drawnSections else { return }
        let focused = sectionButtons.first { $0.button.focusState != .unfocused }?.section ?? shown.shown
        guard let id = CodexCapabilitySectionNavigationProjection.targetSectionID(
            in: shown.all.map(\.rawValue), focusedID: focused.rawValue, offset: offset
        ), let target = HarnessSettingsSection(rawValue: id) else { return }
        if target == section { focus(target) } else { open(target) }
    }

    private func open(_ option: HarnessSettingsSection) {
        guard option != section else { return }
        section = option
        ask(nil)
        draw()
    }

    private func drawPage(_ visible: HarnessSettingsSection) {
        var next = Page(section: visible)
        let items = visible == .skills ? content.skills ?? [] : visible == .plugins ? content.plugins ?? [] : []
        if visible == .controls {
            next.controls = content.controls.map(\.withoutCurrentChoice)
            next.notes = content.notes
        } else {
            next.items = items.map(\.withoutSwitchPosition)
            next.switchNote = content.switchNote
        }
        next.isLoading = content.isLoading && next.controls.isEmpty && next.items.isEmpty
        if next != drawn {
            let isNewSection = drawn?.section != visible
            drawn = next
            let held = KeptKeyboard(in: page)
            page.children.clear()
            selectors = [:]
            switches = []
            if visible == .controls { addControls(next) } else { addItems(items, in: next) }
            if let held { page.holdStill { if !held.returns(to: page) { KeyboardRest.take(in: page) } } }
            if isNewSection { _ = try? scroller.changeView(nil, 0, nil, true) }
            write(visible, items: items)
        }
        for control in content.controls {
            guard case let .selector(currentTitle, _) = control.kind, let selector = selectors[control.id] else { continue }
            selector.title.text = currentTitle
            ComposerParts.showValue(currentTitle, of: selector.button)
        }
        for (row, item) in zip(switches, items.filter { $0.switchState != nil }) { row.show(item.switchState?.isOn == true) }
    }

    private func addControls(_ shown: Page) {
        if shown.controls.isEmpty, !shown.isLoading {
            page.children.append(Self.empty(L10n.string("No live controls exposed"), glyph: "\u{E9E9}"))
        }
        if !shown.controls.isEmpty {
            page.children.append(SettingsGroup(content.controls.map(row)).view)
        }
        guard !shown.notes.isEmpty else { return }
        let notes = StackPanel()
        notes.spacing = 7
        notes.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        for note in shown.notes { notes.children.append(Self.note(note, glyph: ConversationStyle.Glyph.info)) }
        page.children.append(notes)
    }

    private func row(_ control: HarnessSettingsControl) -> UIElement {
        let button: Button
        switch control.kind {
        case let .selector(currentTitle, _):
            button = selector(control, currentTitle: currentTitle)
        case let .action(buttonTitle, command):
            button = ConversationStyle.grayButton(buttonTitle) { [weak self] in self?.perform(command) }
            button.fontSize = SettingsStyle.detailFontSize
            button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
            try? AutomationProperties.setName(button, control.title)
            try? AutomationProperties.setHelpText(button, control.description ?? "")
        }
        return SettingsGroup.row(title: control.title, description: control.description, control: button).row
    }

    private func selector(_ control: HarnessSettingsControl, currentTitle: String) -> Button {
        var label: ComposerParts.ControlLabel?
        let button = ComposerParts.control(title: currentTitle, chevron: true, tint: WindowsTheme.text, name: control.title) {
            label = $0
        }
        button.background = WindowsTheme.subtleFill.brush
        _ = button.resources?.insert("ButtonBackground", WindowsTheme.subtleFill.brush)
        label?.title.maxWidth = 220
        selectors[control.id] = label.map { (button, $0.title) }
        let menu = MenuFlyout()
        fill(menu, for: control.id)
        menu.opening.addHandler { [weak self] sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            self?.fill(menu, for: control.id)
        }
        button.flyout = menu
        return button
    }

    private func fill(_ menu: MenuFlyout, for id: String) {
        menu.items.clear()
        guard case let .selector(currentTitle, choices)? = content.controls.first(where: { $0.id == id })?.kind else { return }
        for choice in choices {
            if choice.startsGroup { menu.items.append(MenuFlyoutSeparator()) }
            let item = RadioMenuFlyoutItem()
            item.text = choice.title
            item.groupName = id
            item.isChecked = choice.title == currentTitle
            item.click.addHandler { [weak self] _, _ in
                if choice.confirmation == nil { self?.perform(choice.command) } else { self?.ask(choice, of: id) }
            }
            menu.items.append(item)
        }
    }

    private func ask(_ choice: HarnessSettingsChoice?, of control: String? = nil) {
        guard let choice, let confirmation = choice.confirmation else {
            KeptKeyboard.handOn(from: question, to: asker.flatMap { selectors[$0]?.button })
            asker = nil
            question.child = nil
            question.visibility = .collapsed
            return
        }
        asker = control
        let words = StackPanel()
        words.spacing = 6
        words.children.append(SettingsGroup.text(confirmation.title, isTitle: true))
        words.children.append(SettingsGroup.text(confirmation.message))
        let cancel = ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.ask(nil) }
        cancel.loaded.addHandler { sender, _ in _ = try? (sender as? Button)?.focus(.programmatic) }
        let confirm = ConversationStyle.grayButton(confirmation.confirm) { [weak self] in
            self?.ask(nil)
            self?.perform(choice.command)
        }
        let buttons = ConversationStyle.row([cancel, confirm], spacing: 8)
        buttons.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        words.children.append(buttons)
        question.padding = Thickness(left: 14, top: 12, right: 14, bottom: 12)
        question.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        question.background = ConversationStyle.orange.opacity(0.04).brush
        question.borderBrush = ConversationStyle.orange.opacity(0.2).brush
        question.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        question.child = words
        question.visibility = .visible
        try? AutomationProperties.setName(question, confirmation.title)
        log.write("harness settings: asks before \(QAEventLog.masked(choice.id))")
    }

    private func perform(_ command: HarnessSettingsCommand) {
        log.write("harness settings: \(QAEventLog.masked("\(command)"))")
        actions.perform(command)
    }

    private func addItems(_ items: [HarnessSettingsListItem], in shown: Page) {
        guard !items.isEmpty else {
            if !shown.isLoading {
                page.children.append(shown.section == .skills
                    ? Self.empty(L10n.string("No skills found"), glyph: "\u{E945}")
                    : Self.empty(L10n.string("No plugins found"), glyph: "\u{EA86}"))
            }
            return
        }
        if let note = shown.switchNote, items.contains(where: { $0.switchState != nil }) {
            page.children.append(Self.note(note, glyph: ConversationStyle.Glyph.info))
        }
        page.children.append(SettingsGroup(items.map(row)).view)
    }

    private func row(_ item: HarnessSettingsListItem) -> UIElement {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        let title = SettingsGroup.text(item.title, isTitle: true)
        words.children.append(item.badges.isEmpty ? title
            : ConversationStyle.row([title as UIElement] + item.badges.map(Self.badge), shortening: 0, spacing: 7))
        if let description = item.description { words.children.append(SettingsGroup.text(description)) }
        words.children.append(SettingsGroup.text(item.detail))
        row.children.append(words)
        if let state = item.switchState {
            let control = HarnessSwitchRow(name: item.title, isOn: state.isOn, hint: content.switchNote) { [weak self] isOn in
                self?.perform(.setSwitch(state.target, enabled: isOn))
            }
            switches.append(control)
            try? Grid.setColumn(control.toggle, 1)
            row.children.append(control.toggle)
        }
        return row
    }

    private static func badge(_ badge: HarnessSettingsListItem.Badge) -> UIElement {
        let tint = switch badge.tone {
        case .positive: ConversationStyle.green
        case .neutral: ConversationStyle.gray
        case .warning: ConversationStyle.orange
        }
        let words = SettingsGroup.text(badge.text)
        words.fontSize = 10
        words.fontWeight = UWP.FontWeight(weight: 600)
        words.foreground = tint.solid.brush
        let pill = Border()
        pill.padding = Thickness(left: 6, top: 1, right: 6, bottom: 2)
        pill.cornerRadius = ConversationStyle.corners(8)
        pill.background = tint.opacity(0.1).brush
        pill.verticalAlignment = .center
        pill.child = words
        return pill
    }

    private func drawMessages() {
        let shown = content.errors + [content.actionMessage ?? ""]
        guard shown != drawnMessages else { return }
        drawnMessages = shown
        messages.children.clear()
        for error in content.errors {
            messages.children.append(Self.note(error, glyph: ConversationStyle.Glyph.warning, isWarning: true))
        }
        if let message = content.actionMessage {
            messages.children.append(Self.note(message, glyph: ConversationStyle.Glyph.info))
        }
        messages.visibility = messages.children.size == 0 ? .collapsed : .visible
    }

    private static func note(_ words: String, glyph: String, isWarning: Bool = false) -> Grid {
        let color = isWarning ? ComposerParts.orange : WindowsTheme.secondaryText
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon(glyph, size: 12, brush: color.brush)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        line.children.append(mark)
        let block = isWarning ? SettingsGroup.prose(words) : SettingsGroup.text(words)
        block.foreground = color.brush
        try? Grid.setColumn(block, 1)
        line.children.append(block)
        return line
    }

    private static func empty(_ title: String, glyph: String) -> StackPanel {
        let empty = SidePanelParts.emptyState(title: title, detail: nil, glyph: glyph)
        empty.margin = Thickness(left: 16, top: 80, right: 16, bottom: 0)
        return empty
    }

    private func write(_ section: HarnessSettingsSection, items: [HarnessSettingsListItem]) {
        log.write("harness settings \(section.rawValue): " + (section == .controls
            ? content.controls.map(\.id).joined(separator: ", ")
            : "\(items.count) items, \(switches.count) switches"))
    }
}

@MainActor
private final class HarnessSwitchRow {
    let toggle: ToggleSwitch
    private var isOn: Bool

    init(name: String, isOn: Bool, hint: String?, change: @escaping @MainActor (Bool) -> Void) {
        self.isOn = isOn
        toggle = SettingsGroup.toggle(named: name)
        toggle.isOn = isOn
        toggle.verticalAlignment = .center
        if let hint { try? AutomationProperties.setHelpText(toggle, hint) }
        toggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.toggle.isOn != self.isOn else { return }
            self.isOn = self.toggle.isOn
            change(self.isOn)
        }
    }

    func show(_ isOn: Bool) {
        self.isOn = isOn
        if toggle.isOn != isOn { toggle.isOn = isOn }
    }
}

private extension HarnessSettingsControl {
    var withoutCurrentChoice: HarnessSettingsControl {
        guard case .selector = kind else { return self }
        return HarnessSettingsControl(id: id, title: title, description: description, systemImage: systemImage,
                                      kind: .selector(currentTitle: "", choices: []))
    }
}

private extension HarnessSettingsListItem {
    var withoutSwitchPosition: HarnessSettingsListItem {
        var item = self
        item.switchState = switchState.map { SwitchState(target: $0.target, isOn: false) }
        return item
    }
}
