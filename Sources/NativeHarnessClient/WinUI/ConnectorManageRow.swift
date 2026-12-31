import Foundation
import UWP
import WinUI

@MainActor
final class ConnectorManageRow {
    let id: UUID
    let view = ConnectorSetupParts.column(spacing: 6)
    private let center: ConnectorCenter
    private let state: ConnectorStateLine
    private let onAct: @MainActor () -> Void
    private let disconnect = SettingsGroup.button(L10n.string("Disconnect")) {}
    private let remove = SettingsGroup.button(L10n.string("Remove…")) {}
    private let question: ConnectorQuestion
    private var record: ConnectorRecord?

    init(_ record: ConnectorRecord, name: String? = nil, service: String? = nil, startsWithName: Bool = false,
         center: ConnectorCenter, onAct: @escaping @MainActor () -> Void = {}) {
        id = record.id
        self.center = center
        self.onAct = onAct
        state = ConnectorStateLine(name: name, service: service, startsWithName: startsWithName)
        question = ConnectorQuestion(from: remove)
        view.children.append(ConnectorSetupParts.ending(state.view, [disconnect, remove]))
        view.children.append(question.view)
        KeyboardRest.prepare(view)
        disconnect.click.addHandler { [weak self] _, _ in self?.act { $0.disconnect($1) } }
        remove.click.addHandler { [weak self] _, _ in self?.ask() }
    }

    func show(_ record: ConnectorRecord, note: String? = nil, countsTools: Bool = false, isBusy: Bool = false) {
        self.record = record
        state.show(ConnectorSettingsState.make(record, in: center), note: note, countsTools: countsTools)
        let disconnects = ConnectorSettingsProjection.menu(record, in: center).contains(.disconnect)
        if isBusy, KeptKeyboard(in: view) != nil { KeyboardRest.take(in: view) }
        ConnectorSetupParts.show(remove, when: !isBusy)
        KeptKeyboard.show(disconnect, when: !isBusy && disconnects, or: remove)
        if !isBusy, KeyboardRest.has(view) { WindowKeyboard.give(to: remove) }
        if isBusy { question.close() }
        try? AutomationProperties.setName(disconnect, L10n.format("Disconnect %@", record.displayName))
        try? AutomationProperties.setName(remove, L10n.format("Remove %@", record.displayName))
    }

    private func act(_ change: @MainActor (ConnectorCenter, UUID) -> Void) {
        question.close()
        onAct()
        change(center, id)
    }

    private func ask() {
        guard let record else { return }
        question.ask(L10n.format("Remove %@?", record.displayName),
                     ConnectorSettingsProjection.removalMessage(record, in: center),
                     action: L10n.string("Remove")) { [weak self] in self?.act { $0.remove($1) } }
    }
}
