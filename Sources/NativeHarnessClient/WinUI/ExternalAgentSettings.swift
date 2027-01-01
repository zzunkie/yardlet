import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletAgentTools

@MainActor
final class ExternalAgentSettings {
    let view = StackPanel()
    private let bridge: ExternalAgentBridge
    private let log = QAEventLog.shared
    private var clientName = "Claude Desktop"
    private var nameField: TextBox?
    private var toggle: ToggleSwitch?
    private var generation = 0
    private var showsCommand: @MainActor () -> Void = {}

    init(bridge: ExternalAgentBridge) {
        self.bridge = bridge
        follow()
    }

    private func copyButton(_ title: String,
                            words: @escaping @MainActor (ExternalAgentBridge, String) -> String) -> Button {
        SettingsGroup.button(title) { [weak self] in
            guard let self, let name = ExternalAgentToolCatalog.clientName(self.nameField?.text ?? self.clientName)
            else { return }
            ConversationStyle.copy(words(self.bridge, name))
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (isOn, problem) = withObservationTracking { (bridge.isOn, bridge.problem) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(isOn: isOn, problem: problem)
    }

    private func draw(isOn: Bool, problem: String?) {
        let kept = KeptKeyboard(in: view)
        view.children.clear()
        let title = SettingsGroup.groupTitle(L10n.string("External agents"))
        title.margin = Thickness(left: SettingsStyle.titleLeading, top: SettingsStyle.look.partGap(16), right: 0,
                                 bottom: SettingsStyle.groupTitleSpacing)
        view.children.append(title)
        let group = SettingsGroup()
        group.append(switchRow(isOn: isOn))
        if isOn {
            group.append(nameRow())
            group.append(commandRow())
            group.append(tokenRow())
        }
        if let problem {
            let line = SettingsGroup.text(L10n.format("The bridge couldn't start: %@", problem))
            line.foreground = ComposerParts.orange.brush
            group.append(line)
        }
        view.children.append(group.view)
        try? view.updateLayout()
        kept?.restore(in: view, or: toggle)
        log.write("settings external agents: \(isOn ? "on" : "off")\(problem == nil ? "" : ", with a problem")")
    }

    private func switchRow(isOn: Bool) -> UIElement {
        let title = L10n.string("Let agents on this PC use Yardlet")
        let toggle = SettingsGroup.toggle(named: title)
        toggle.isOn = isOn
        self.toggle = toggle
        toggle.toggled.addHandler { [weak self] sender, _ in
            guard let self, let toggle = sender as? ToggleSwitch else { return }
            self.bridge.setOn(toggle.isOn)
        }
        return SettingsGroup.row(
            title: title,
            description: L10n.string("Agents such as Claude Desktop, Hermes or OpenClaw can list and read your tasks through MCP. Starting a task or sending a message waits until you allow it once."),
            control: toggle).row
    }

    private func nameRow() -> UIElement {
        let field = TextBox()
        nameField = field
        DroppedWords.take(on: field)
        field.text = clientName
        field.width = 160
        ConnectorSetupParts.compact(field)
        field.placeholderText = L10n.string("Agent name")
        try? AutomationProperties.setName(field, L10n.string("Agent name"))
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let self, let field = sender as? TextBox else { return }
            self.clientName = field.text
            self.showsCommand()
        }
        return SettingsGroup.row(title: L10n.string("Agent name"),
                                 description: L10n.string("Shown on the approval card. Give each agent its own name."),
                                 control: field).row
    }

    private func commandRow() -> UIElement {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let command = SettingsGroup.text("", selectable: true)
        command.fontFamily = ConversationStyle.codeFont()
        let warning = SettingsGroup.text(L10n.format("Use 1 to %lld English letters, digits, spaces or - _ . ( ).",
                                                     Int64(ExternalAgentToolCatalog.maximumNameLength)))
        warning.foreground = ComposerParts.orange.brush
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(SettingsGroup.text(L10n.string("MCP command"), isTitle: true))
        words.children.append(command)
        words.children.append(warning)
        row.children.append(words)
        let copies = [copyButton(L10n.string("Copy command")) { $0.command(client: $1) },
                      copyButton(L10n.string("Copy JSON")) { $0.configuration(client: $1) }]
        let buttons = ConnectorSetupParts.line(copies)
        buttons.verticalAlignment = .center
        try? Grid.setColumn(buttons, 1)
        row.children.append(buttons)
        SettingsGroup.wrapControl(of: row)
        showsCommand = { [weak self] in
            guard let self else { return }
            let name = ExternalAgentToolCatalog.clientName(self.clientName)
            command.text = name.map { self.bridge.command(client: $0) } ?? ""
            command.visibility = name == nil ? .collapsed : .visible
            warning.visibility = name == nil ? .visible : .collapsed
            for copy in copies { copy.isEnabled = name != nil }
        }
        showsCommand()
        return row
    }

    private func tokenRow() -> UIElement {
        let rotate = SettingsGroup.button(L10n.string("Rotate token")) { [weak self] in
            self?.bridge.rotateToken()
            self?.log.write("external agent token rotated")
        }
        return SettingsGroup.row(
            title: L10n.string("Access token"),
            description: L10n.format("Saved in %@, readable only by you. Rotate it if another app may have read it.",
                                     bridge.environment.directory.nativePath),
            control: rotate).row
    }
}
