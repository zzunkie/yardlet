import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorProgramPage: ConnectorServicePage {
    let view = StackPanel()
    private let center: ConnectorCenter
    private let draft: ConnectorProgramDraft
    private let onAdded: @MainActor () -> Void
    private let command = ConnectorSetupParts.code("")
    private let work = ConnectorWork()
    private var runs: Button?
    private var values: [String: String]
    private var fields: [ConnectorField] = []
    private static var labelWidth: Double { TextScale.shared.value.width(190, holding: 12, atMost: 240) }

    init(center: ConnectorCenter, draft: ConnectorProgramDraft, onCancel: @escaping @MainActor () -> Void,
         onAdded: @escaping @MainActor () -> Void) {
        self.center = center
        self.draft = draft
        self.onAdded = onAdded
        values = draft.initialValues
        view.spacing = 16
        let trust = SettingsGroup.text(ConnectorProgramWords.trust)
        trust.fontSize = 13
        trust.foreground = WindowsTheme.text.brush
        view.children.append(trust)

        let card = Border()
        card.background = WindowsTheme.subtleFill.brush
        card.cornerRadius = ConversationStyle.corners(8)
        card.padding = Thickness(left: 10, top: 8, right: 10, bottom: 8)
        command.fontSize = 13
        command.foreground = WindowsTheme.text.brush
        card.child = command
        view.children.append(ConnectorSetupParts.column(spacing: 6, [
            ConnectorSetupParts.smallHeading(L10n.string("What runs")), card
        ]))

        if !draft.inputs.isEmpty {
            let entries = draft.inputs.map(entry)
            view.children.append(ConnectorSetupParts.column(spacing: 10, [
                ConnectorSetupParts.smallHeading(L10n.string("Values it needs"))
            ] + entries + [SettingsGroup.text(ConnectorProgramWords.valuesKept)]))
        }
        view.children.append(SettingsGroup.text(ConnectorProgramWords.lifetime(draft.runtime)))

        let run = ConversationStyle.prominentButton(ConnectorProgramWords.run) { [weak self] in self?.run() }
        runs = run
        ConnectorSetupParts.confirm(fields, with: run) { [weak self] in self?.run() }
        work.onChange = { [weak self] in self?.update() }
        view.children.append(ConnectorSetupParts.ending(work.problem, [
            work.ring, SettingsGroup.button(L10n.string("Cancel"), action: onCancel), run
        ]))
        update()
    }

    static func subtitle(_ draft: ConnectorProgramDraft) -> FrameworkElement {
        let origin = MiddleLabel(L10n.format("From %@", draft.origin), size: 12, weight: 400).view
        origin.maxWidth = 400
        guard let repository = draft.repository else { return origin }
        return ConnectorSetupParts.line(spacing: 8, [origin, ConnectorSetupParts.link(L10n.string("Source"), url: repository)])
    }

    static func icons(_ draft: ConnectorProgramDraft) -> ConnectorIconSources {
        guard case .registry(let entry, _) = draft.source else { return .none }
        return .make(serverURL: entry.website, serverIcons: entry.icons, preset: nil)
    }

    func refresh() {}

    private func entry(_ input: MCPRegistryEntry.Input) -> UIElement {
        let field = ConnectorField(input.isRequired ? input.name : L10n.format("%@ (optional)", input.name),
                                   isSecret: input.isSecret, label: .beside(Self.labelWidth, isCode: true))
        field.text = values[input.name] ?? ""
        let index = fields.count
        field.onChange = { [weak self] in
            guard let self else { return }
            self.values[input.name] = self.fields[index].text
            self.update()
        }
        if !input.summary.isEmpty {
            let summary = SettingsGroup.text(input.summary)
            summary.foreground = WindowsTheme.tertiaryText.brush
            summary.maxLines = 2
            summary.textTrimming = .characterEllipsis
            summary.margin = Thickness(left: Self.labelWidth + 8, top: 0, right: 0, bottom: 0)
            try? ToolTipService.setToolTip(summary, input.summary)
            field.view.children.append(summary)
        }
        fields.append(field)
        return field.view
    }

    func leave() { work.leave() }

    private func update() {
        command.text = draft.commandLine(values)
        if let runs { ConnectorSetupParts.enable(runs, draft.isReady(values), during: work, or: fields.first?.input) }
    }

    private func run() {
        guard !work.isBusy else { return }
        for field in fields { field.onChange() }
        guard draft.isReady(values) else { return }
        let (program, spec) = draft.plan(values)
        QAEventLog.shared.write("connector program: \(program.runtime.rawValue)")
        work.run(for: draft.name) { [weak self] in
            guard let self else { return }
            _ = try await self.center.addProgram(name: self.draft.name, program: program, spec: spec)
            if !self.work.isLeft { self.onAdded() }
        }
    }
}
