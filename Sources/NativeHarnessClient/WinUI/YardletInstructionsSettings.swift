import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class YardletInstructionsSettings {
    let view = StackPanel()
    private let store: YardletInstructionsStore
    private let evaluation: RoutingEvaluationStore?
    private let toggle: ToggleSwitch
    private let editor = TextBox()
    private let evaluationToggle: ToggleSwitch
    private let last = StackPanel()
    private(set) var places: [String: FrameworkElement] = [:]
    private var shownReport: URL?
    private var drawn: Shown?
    private let log = QAEventLog.shared

    private struct Shown: Equatable {
        var isEnabled: Bool
        var text: String
        var evaluates: Bool
        var lastRunAt: Date?
        var report: URL?
    }

    static func normalizedNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    init(store: YardletInstructionsStore, evaluation: RoutingEvaluationStore?) {
        self.store = store
        self.evaluation = evaluation
        view.spacing = 12

        let setting = YardletSetting.yardletInstructions
        toggle = SettingsGroup.toggle(named: setting.title)
        evaluationToggle = SettingsGroup.toggle(named: YardletSetting.dailyEvaluation.title)
        toggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.store.isEnabled != self.toggle.isOn else { return }
            self.store.isEnabled = self.toggle.isOn
            self.log.write("instructions: \(self.toggle.isOn ? "on" : "off")")
        }
        let group = SettingsGroup()
        places[setting.id] = group.append(SettingsGroup.row(title: setting.title, description: setting.detail,
                                                            control: toggle).row)
        view.children.append(group.view)

        editor.acceptsReturn = true
        editor.textWrapping = .wrap
        editor.minHeight = 240
        editor.fontSize = 13
        try? AutomationProperties.setName(editor, L10n.string("Yardlet Instructions"))
        editor.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let text = Self.normalizedNewlines(self.editor.text)
            guard self.store.text != text else { return }
            self.store.text = text
        }
        view.children.append(editor)

        if evaluation != nil { view.children.append(evaluationGroup()) }

        let unsupported = YardletInstructionsRoute.unsupportedHarnesses.map(\.displayName)
        if !unsupported.isEmpty {
            view.children.append(SettingsGroup.text(L10n.format("Not supported: %@", unsupported.joined(separator: ", "))))
        }
        follow()
    }

    private func follow() {
        let shown = withObservationTracking {
            Shown(isEnabled: store.isEnabled, text: store.text, evaluates: evaluation?.isEnabled ?? false,
                  lastRunAt: evaluation?.state.lastRunAt, report: evaluation?.lastReportURL)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        if toggle.isOn != shown.isEnabled { toggle.isOn = shown.isEnabled }
        editor.opacity = shown.isEnabled ? 1 : 0.6
        if Self.normalizedNewlines(editor.text) != shown.text { editor.text = shown.text }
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
        let content = StackPanel()
        content.spacing = 6
        content.children.append(row)
        last.orientation = .horizontal
        last.spacing = 8
        content.children.append(last)
        evaluationToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, let evaluation = self.evaluation, evaluation.isEnabled != self.evaluationToggle.isOn else { return }
            evaluation.isEnabled = self.evaluationToggle.isOn
        }
        let group = SettingsGroup()
        places[setting.id] = group.append(content)
        return group.view
    }

    private func showLast(_ shown: Shown) {
        last.children.clear()
        guard shown.evaluates, let report = shown.report, let date = shown.lastRunAt else {
            shownReport = nil
            last.visibility = .collapsed
            return
        }
        shownReport = report
        last.visibility = .visible
        last.children.append(SettingsGroup.text(L10n.format("Last evaluation %@",
                                                            date.formatted(date: .abbreviated, time: .shortened))))
        let open = HyperlinkButton()
        open.content = L10n.string("Open Report")
        open.click.addHandler { [weak self] _, _ in
            guard let report = self?.shownReport else { return }
            if !WindowsFileExplorer.open(report) { WindowsFileExplorer.reveal(report) }
        }
        last.children.append(open)
    }
}
