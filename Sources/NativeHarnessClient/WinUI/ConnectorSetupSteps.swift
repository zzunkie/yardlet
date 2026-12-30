import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorSetupSteps {
    let view = StackPanel()
    private let heading: TextBlock
    private let progress = SettingsGroup.text("")
    private let list = StackPanel()
    private let lead: FrameworkElement?
    private let make: @MainActor () -> ConnectorSetupAssistant?
    private let contents: [ConnectorSetupAssistant.StepID: FrameworkElement]
    private let canMark: @MainActor (ConnectorSetupAssistant.StepID) -> Bool
    private let hides: @MainActor (ConnectorSetupAssistant.StepID) -> Bool
    private var rows: [Row] = []

    init(title: String, lead: FrameworkElement? = nil, contents: [ConnectorSetupAssistant.StepID: FrameworkElement],
         canMark: @escaping @MainActor (ConnectorSetupAssistant.StepID) -> Bool,
         hides: @escaping @MainActor (ConnectorSetupAssistant.StepID) -> Bool = { _ in false },
         make: @escaping @MainActor () -> ConnectorSetupAssistant?) {
        self.lead = lead
        self.make = make
        self.contents = contents
        self.canMark = canMark
        self.hides = hides
        heading = ConnectorSetupParts.heading(title)
        view.spacing = 8
        progress.fontWeight = UWP.FontWeight(weight: 500)
        view.children.append(ConnectorSetupParts.ending(heading, [progress]))
        let card = ConnectorSetupParts.card([lead, list].compactMap { $0 }, spacing: 0)
        card.padding = Thickness(left: 12, top: 4, right: 12, bottom: 4)
        view.children.append(card)
    }

    var title: String {
        get { heading.text }
        set { heading.text = newValue }
    }

    static var opened: Set<ConnectorSetupAssistant.StepID> { ConnectorSetupProgress.decode(saved) }

    private static var saved: String {
        get { ShownPreferences.shared.openedSetupSteps }
        set { ShownPreferences.shared.set(newValue, for: ConnectorSetupProgress.key) }
    }

    func refresh() {
        guard let assistant = make() else { return }
        let shown = assistant.steps.enumerated().filter { !hides($0.element.id) }
        if rows.map(\.id) != shown.map(\.element.id) { rebuild(shown.map(\.element.id)) }
        let done = assistant.isComplete ? L10n.string("All set")
            : L10n.format("%lld of %lld done", Int64(assistant.doneCount), Int64(assistant.steps.count))
        WholeWords.show(done, in: progress)
        progress.foreground = (assistant.isComplete ? SidebarStyle.green : WindowsTheme.secondaryText).brush
        for (row, (index, step)) in zip(rows, shown) {
            row.show(step, number: index + 1, isCurrent: assistant.current == step.id, canMark: canMark(step.id))
        }
        for (index, row) in rows.enumerated() { row.showSeparator(index > 0 || lead?.visibility == .visible) }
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
        private static var circleSize: Double { TextScale.shared.value.height(18, holding: 10, around: 2) }
        private let separator = Border()
        private let line = Grid()
        private let marker = Button()
        private let circle = Border()
        private let number = TextBlock()
        private let title = SettingsGroup.text("", isTitle: true)
        private let detail = SettingsGroup.text("")
        private let opener = ConversationStyle.compactButton()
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
            separator.margin = Thickness(left: Self.circleSize + 10, top: 0, right: 0, bottom: 0)
            view.children.append(separator)
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            line.columnSpacing = 10
            line.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
            view.children.append(line)
            circle.width = Self.circleSize
            circle.height = Self.circleSize
            circle.cornerRadius = ConversationStyle.corners(Self.circleSize / 2)
            circle.borderBrush = WindowsTheme.separator.brush
            number.fontSize = 10
            ConversationStyle.steadyDigits(number)
            number.fontWeight = UWP.FontWeight(weight: 700)
            number.horizontalAlignment = .center
            number.verticalAlignment = .center
            circle.child = number
            ComposerParts.styleFlat(marker, radius: Self.circleSize / 2)
            marker.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            marker.verticalAlignment = .top
            marker.content = circle
            marker.click.addHandler { _, _ in onToggle() }
            line.children.append(marker)

            opener.visibility = .collapsed
            opener.verticalAlignment = .top
            opener.margin = Thickness(left: 0, top: -3, right: 0, bottom: -4)
            opener.click.addHandler { [weak self] _, _ in
                guard let link = self?.step?.link else { return }
                onOpen()
                WindowsBrowser.openLink(link.url)
            }
            let top = Grid()
            top.columnSpacing = 8
            SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
            top.children.append(title)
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
            let line: Double = step.isDone || isCurrent ? 0 : 1
            circle.background = step.isDone || isCurrent ? fill.brush : WindowsTheme.elevated.brush
            circle.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
            number.text = step.isDone ? "✓" : "\(place)"
            let ink = step.isDone ? ComposerParts.white : isCurrent ? WindowsTheme.onAccent : WindowsTheme.secondaryText
            number.foreground = ink.brush
            marker.isHitTestVisible = canMark
            marker.isTabStop = canMark
            let marking = step.isDone ? L10n.string("Mark as not done") : L10n.string("Mark as done")
            try? AutomationProperties.setName(marker, marking + ", " + step.title)
            if earlier?.isDone != step.isDone { try? ToolTipService.setToolTip(marker, marking) }
            WholeWords.show(step.title, in: title)
            title.fontWeight = UWP.FontWeight(weight: isCurrent ? 600 : 500)
            title.foreground = (step.isDone && !isCurrent ? WindowsTheme.secondaryText : WindowsTheme.text).brush
            WholeWords.show(step.detail ?? "", in: detail)
            detail.visibility = step.detail != nil && isOpen ? .visible : .collapsed
            if earlier?.link != step.link { showLink(step) }
            copies.visibility = step.copies.isEmpty || !isOpen ? .collapsed : .visible
            if earlier?.copies.map(\.label) != step.copies.map(\.label) {
                copies.children.clear()
                for label in step.copies.map(\.label) { copies.children.append(copyButton(label)) }
            }
            if earlier?.copies != step.copies {
                for (index, copy) in step.copies.enumerated() {
                    guard let button = copies.children.getAt(UInt32(index)) as? Button else { continue }
                    try? ToolTipService.setToolTip(button, copy.value.count > 120 ? copy.value.prefix(120) + "…" : copy.value)
                }
            }
            try? AutomationProperties.setName(view, "\(step.title), \(step.isDone ? L10n.string("Done") : L10n.string("Not done"))")
        }

        private func showLink(_ step: ConnectorSetupAssistant.Step) {
            ConnectorSetupParts.show(opener, when: step.link != nil)
            guard let link = step.link else { return }
            opener.content = ConnectorSetupParts.titled(link.title, glyph: ConnectorSetupParts.outside)
            try? AutomationProperties.setName(opener, "\(link.title), \(step.title)")
            try? ToolTipService.setToolTip(opener, link.url.absoluteString)
        }

        private func copyButton(_ label: String) -> Button {
            let mark = ConversationStyle.icon(ConversationStyle.Glyph.copy, size: 10)
            let words = ComposerParts.label(label, size: 12, color: WindowsTheme.text, weight: 400)
            let button = ConversationStyle.compactButton()
            button.content = ConnectorSetupParts.line(spacing: 5, [mark, words])
            try? AutomationProperties.setName(button, L10n.format("Copy %@", label))
            button.click.addHandler { [weak self] _, _ in
                guard let value = self?.step?.copies.first(where: { $0.label == label })?.value,
                      ConversationStyle.copy(value) else { return }
                mark.glyph = ConversationStyle.Glyph.check
                words.text = L10n.string("Copied")
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    mark.glyph = ConversationStyle.Glyph.copy
                    words.text = label
                }
            }
            return button
        }
    }
}
