import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class YardletInstructionsSettings {
    let view = StackPanel()
    private let source: Source
    private let toggle: ToggleSwitch
    private let editor = TextBox()
    private let editorCard = Border()
    private let evaluationToggle: ToggleSwitch
    private let note = ConnectorSetupParts.problem()
    private let last = StackPanel()
    private(set) var places: [String: FrameworkElement] = [:]
    private var shownReport: URL?
    private var drawn: Shown?
    private var heard = ""
    private let log = QAEventLog.shared

    struct Shown: Equatable {
        var isEnabled: Bool
        var text: String
        var evaluates: Bool
        var lastRunAt: Date?
        var report: URL?
        var isEditable = true
        var note: String?
    }

    struct Source {
        var state: @MainActor () -> Shown
        var setEnabled: @MainActor (Bool) -> Void
        var setText: @MainActor (String) -> Void
        var setEvaluates: (@MainActor (Bool) -> Void)?

        @MainActor
        static func app(_ store: YardletInstructionsStore, evaluation: RoutingEvaluationStore?) -> Self {
            var source = Self(state: { state(of: store, evaluation) }, setEnabled: { store.isEnabled = $0 },
                              setText: { store.text = $0 })
            if let evaluation { source.setEvaluates = { evaluation.isEnabled = $0 } }
            return source
        }

        @MainActor
        private static func state(of store: YardletInstructionsStore, _ evaluation: RoutingEvaluationStore?) -> Shown {
            let report = evaluation?.lastReportURL
            return Shown(isEnabled: store.isEnabled, text: store.text, evaluates: evaluation?.isEnabled ?? false,
                         lastRunAt: report == nil ? nil : evaluation?.state.lastRunAt, report: report)
        }
    }

    static func normalizedNewlines(_ text: String) -> String {
        TypedText.withNewlines(text)
    }

    static func replaces(_ typed: String, heard: String, with shown: String) -> Bool {
        typed == heard && typed != normalizedNewlines(shown)
    }

    convenience init(store: YardletInstructionsStore, evaluation: RoutingEvaluationStore?) {
        self.init(.app(store, evaluation: evaluation))
    }

    init(_ source: Source) {
        self.source = source
        view.spacing = SettingsStyle.groupSpacing

        let setting = YardletSetting.yardletInstructions
        toggle = SettingsGroup.toggle(named: setting.title)
        evaluationToggle = SettingsGroup.toggle(named: YardletSetting.dailyEvaluation.title)
        toggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.source.state().isEnabled != self.toggle.isOn else { return }
            self.source.setEnabled(self.toggle.isOn)
            self.log.write("instructions: \(self.toggle.isOn ? "on" : "off")")
        }
        let group = SettingsGroup()
        places[setting.id] = group.append(SettingsGroup.row(title: setting.title, description: setting.detail,
                                                            control: toggle).row)
        view.children.append(group.view)

        editor.acceptsReturn = true
        HeldKeys.repeats(in: editor)
        editor.textWrapping = .wrap
        editor.minHeight = 220
        editor.fontSize = 13
        fitEditor()
        TextScale.shared.follow(self) { [weak self] in self?.fitEditor() }
        try? ScrollViewer.setVerticalScrollBarVisibility(editor, .auto)
        ComposerParts.styleBare(editor)
        try? AutomationProperties.setName(editor, L10n.string("Yardlet Instructions"))
        DroppedWords.take(on: editor)
        editor.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let text = Self.normalizedNewlines(self.editor.text)
            guard self.heard != text else { return }
            self.heard = text
            self.source.setText(text)
        }
        editor.gotFocus.addHandler { [weak self] _, _ in
            self?.editorCard.borderBrush = WindowsTheme.strongSeparator.brush
        }
        editor.lostFocus.addHandler { [weak self] _, _ in
            self?.editorCard.borderBrush = WindowsTheme.separator.brush
        }
        editorCard.background = WindowsTheme.elevated.brush
        editorCard.borderBrush = WindowsTheme.separator.brush
        editorCard.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        editorCard.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        editorCard.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        editorCard.child = editor
        view.children.append(editorCard)
        note.foreground = ComposerParts.orange.brush
        view.children.append(note)

        if source.setEvaluates != nil { view.children.append(evaluationGroup()) }

        let unsupported = YardletInstructionsRoute.unsupportedHarnesses.map(\.displayName)
        if !unsupported.isEmpty {
            view.children.append(SettingsGroup.text(L10n.format("Not supported: %@", unsupported.joined(separator: ", "))))
        }
        follow()
    }

    private func fitEditor() { editor.maxHeight = (480 * TextScale.shared.value.ratio(13)).rounded() }

    private func follow() {
        let shown = withObservationTracking {
            source.state()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        draw(shown)
    }

    func refresh() { draw(source.state()) }

    private func draw(_ shown: Shown) {
        if toggle.isOn != shown.isEnabled { toggle.isOn = shown.isEnabled }
        editorCard.opacity = shown.isEnabled ? 1 : 0.6
        if drawn?.note != shown.note { ConnectorSetupParts.show(shown.note, in: note) }
        if toggle.isEnabled != shown.isEditable { toggle.isEnabled = shown.isEditable }
        if editor.isReadOnly == shown.isEditable { editor.isReadOnly = !shown.isEditable }
        if evaluationToggle.isEnabled != shown.isEditable { evaluationToggle.isEnabled = shown.isEditable }
        if Self.replaces(Self.normalizedNewlines(editor.text), heard: heard, with: shown.text) {
            editor.text = shown.text
            heard = Self.normalizedNewlines(editor.text)
        }
        if evaluationToggle.isOn != shown.evaluates { evaluationToggle.isOn = shown.evaluates }
        if drawn.map({ ($0.evaluates, $0.lastRunAt, $0.report) != (shown.evaluates, shown.lastRunAt, shown.report) }) ?? true {
            showLast(shown)
        }
        drawn = shown
    }

    private func evaluationGroup() -> UIElement {
        let setting = YardletSetting.dailyEvaluation
        let words = [setting.detail, setting.note].compactMap { $0 }.joined(separator: "\n")
        let row = SettingsGroup.row(title: setting.title, description: words, control: evaluationToggle).row
        evaluationToggle.verticalAlignment = .top
        let content = StackPanel()
        content.spacing = 4
        content.children.append(row)
        last.orientation = .horizontal
        last.spacing = 6
        content.children.append(last)
        evaluationToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.source.state().evaluates != self.evaluationToggle.isOn else { return }
            self.source.setEvaluates?(self.evaluationToggle.isOn)
        }
        let group = SettingsGroup()
        places[setting.id] = group.append(content)
        return group.view
    }

    private func showLast(_ shown: Shown) {
        KeptKeyboard.keep(in: last, or: evaluationToggle) { drawLast(shown) }
    }

    private func drawLast(_ shown: Shown) {
        last.children.clear()
        shownReport = shown.report
        guard shown.evaluates, let date = shown.lastRunAt else {
            last.visibility = .collapsed
            return
        }
        last.visibility = .visible
        last.children.append(SettingsGroup.text(L10n.format("Last evaluation %@",
                                                            date.formatted(date: .abbreviated, time: .shortened))))
        guard shown.report != nil else { return }
        last.children.append(SettingsGroup.link(L10n.string("Open Report")) { [weak self] in
            guard let report = self?.shownReport else { return }
            WindowsFileExplorer.open(report) { WindowsFileExplorer.reveal(report) }
        })
    }
}
