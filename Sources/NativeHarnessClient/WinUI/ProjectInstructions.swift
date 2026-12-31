import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class ProjectInstructions {
    let view = StackPanel()
    private let store: YardletInstructionsStore
    private let project: Foundation.UUID
    private let editor = TextBox()
    private let frame = Border()
    private let off: CheckBox
    private var heard = ""

    init(_ store: YardletInstructionsStore, for project: Foundation.UUID) {
        self.store = store
        self.project = project
        let title = SettingsGroup.text(L10n.string("Yardlet Instructions"))
        title.verticalAlignment = .center
        off = ConnectorSetupParts.check(L10n.string("Turn off in this project"), isOn: store.isDisabled(forProject: project)) { isOff in
            store.setDisabled(isOff, forProject: project)
            QAEventLog.shared.write("project instructions: \(isOff ? "off" : "on")")
        }
        let head = Grid()
        head.columnSpacing = 8
        SidebarStyle.columns(head, [SidebarStyle.star, SidebarStyle.auto])
        head.children.append(title)
        try? Grid.setColumn(off, 1)
        head.children.append(off)

        ComposerParts.styleBare(editor)
        editor.acceptsReturn = true
        HeldKeys.repeats(in: editor)
        editor.textWrapping = .wrap
        editor.fontSize = 12
        frame.height = 110
        frame.padding = Thickness(left: 8, top: 6, right: 8, bottom: 6)
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.child = editor
        try? AutomationProperties.setName(editor, L10n.string("Project Yardlet instructions"))
        editor.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        DroppedWords.take(on: editor)

        view.spacing = 6
        view.children.append(head)
        view.children.append(frame)
        view.children.append(SettingsGroup.text(L10n.string(
            "Added after the global Yardlet instructions in this project's tasks. Turned off here, its tasks receive neither.")))
        follow()
    }

    private func typed() {
        let words = YardletInstructionsSettings.normalizedNewlines(editor.text)
        guard heard != words else { return }
        heard = words
        store.setProjectText(words, for: project)
    }

    private func follow() {
        let (words, isOff, isEnabled) = withObservationTracking {
            (store.projectText(for: project), store.isDisabled(forProject: project), store.isEnabled)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        frame.opacity = isEnabled && !isOff ? 1 : 0.6
        if (off.isChecked == true) != isOff { off.isChecked = isOff }
        if YardletInstructionsSettings.replaces(YardletInstructionsSettings.normalizedNewlines(editor.text), heard: heard, with: words) {
            editor.text = words
            heard = YardletInstructionsSettings.normalizedNewlines(editor.text)
        }
    }
}
