import Foundation
import UWP
import WinUI

@MainActor
final class YardletInstructionsSettings {
    let view = StackPanel()
    private let store: YardletInstructionsStore
    private let evaluation: RoutingEvaluationStore?
    private let editor = TextBox()
    private let log = QAEventLog.shared

    init(store: YardletInstructionsStore, evaluation: RoutingEvaluationStore?) {
        self.store = store
        self.evaluation = evaluation
        view.spacing = 12

        let setting = YardletSetting.yardletInstructions
        let toggle = SettingsGroup.toggle(named: setting.title)
        toggle.isOn = store.isEnabled
        toggle.toggled.addHandler { [weak self] sender, _ in
            guard let self, let toggle = sender as? ToggleSwitch else { return }
            self.store.isEnabled = toggle.isOn
            self.editor.opacity = toggle.isOn ? 1 : 0.6
            self.log.write("instructions: \(toggle.isOn ? "on" : "off")")
        }
        view.children.append(SettingsGroup([SettingsGroup.row(title: setting.title, description: setting.detail,
                                                              control: toggle).row]).view)

        editor.text = store.text
        editor.acceptsReturn = true
        editor.textWrapping = .wrap
        editor.minHeight = 240
        editor.fontSize = 13
        editor.opacity = store.isEnabled ? 1 : 0.6
        try? AutomationProperties.setName(editor, L10n.string("Yardlet Instructions"))
        editor.textChanged.addHandler { [weak self] _, _ in
            guard let self, self.store.text != self.editor.text else { return }
            self.store.text = self.editor.text
        }
        view.children.append(editor)

        if let evaluation { view.children.append(Self.evaluationGroup(evaluation)) }

        let unsupported = YardletInstructionsRoute.unsupportedHarnesses.map(\.displayName)
        if !unsupported.isEmpty {
            view.children.append(SettingsGroup.text(L10n.format("Not supported: %@", unsupported.joined(separator: ", "))))
        }
    }

    private static func evaluationGroup(_ evaluation: RoutingEvaluationStore) -> UIElement {
        let setting = YardletSetting.dailyEvaluation
        let toggle = SettingsGroup.toggle(named: setting.title)
        toggle.isOn = evaluation.isEnabled
        let words = [setting.detail, setting.note].compactMap { $0 }.joined(separator: "\n")
        let row = SettingsGroup.row(title: setting.title, description: words, control: toggle).row
        let content = StackPanel()
        content.spacing = 6
        content.children.append(row)
        let last = StackPanel()
        last.orientation = .horizontal
        last.spacing = 8
        content.children.append(last)
        func showLast() {
            last.children.clear()
            guard evaluation.isEnabled, let report = evaluation.lastReportURL, let date = evaluation.state.lastRunAt else {
                last.visibility = .collapsed
                return
            }
            last.visibility = .visible
            last.children.append(SettingsGroup.text(L10n.format("Last evaluation %@",
                                                                date.formatted(date: .abbreviated, time: .shortened))))
            let open = HyperlinkButton()
            open.content = L10n.string("Open Report")
            open.click.addHandler { _, _ in WindowsFileExplorer.reveal(report) }
            last.children.append(open)
        }
        showLast()
        toggle.toggled.addHandler { sender, _ in
            guard let toggle = sender as? ToggleSwitch else { return }
            evaluation.isEnabled = toggle.isOn
            showLast()
        }
        return SettingsGroup([content]).view
    }
}
