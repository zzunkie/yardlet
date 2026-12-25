import Foundation
import UWP
import WinUI

@MainActor
enum ProjectInstructions {
    static func section(_ store: YardletInstructionsStore, for project: Foundation.UUID) -> UIElement {
        let title = SettingsGroup.text(L10n.string("Yardlet Instructions"))
        title.verticalAlignment = .center
        let editor = TextBox(), frame = Border()
        let isOff = store.isDisabled(forProject: project)
        let off = ConnectorSetupParts.check(L10n.string("Turn off in this project"), isOn: isOff) { isOff in
            store.setDisabled(isOff, forProject: project)
            frame.opacity = opacity(store, project)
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
        editor.text = store.projectText(for: project)
        frame.height = 110
        frame.padding = Thickness(left: 8, top: 6, right: 8, bottom: 6)
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.opacity = opacity(store, project)
        frame.child = editor
        try? AutomationProperties.setName(editor, L10n.string("Project Yardlet instructions"))
        editor.textChanged.addHandler { sender, _ in
            guard let words = (sender as? TextBox)?.text else { return }
            store.setProjectText(YardletInstructionsSettings.normalizedNewlines(words), for: project)
        }

        let section = StackPanel()
        section.spacing = 6
        section.children.append(head)
        section.children.append(frame)
        section.children.append(SettingsGroup.text(L10n.string(
            "Added after the global Yardlet instructions in this project's tasks. Turned off here, its tasks receive neither.")))
        return section
    }

    private static func opacity(_ store: YardletInstructionsStore, _ project: Foundation.UUID) -> Double {
        store.isEnabled && !store.isDisabled(forProject: project) ? 1 : 0.6
    }
}
