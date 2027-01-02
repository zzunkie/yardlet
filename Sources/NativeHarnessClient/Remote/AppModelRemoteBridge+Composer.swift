import Foundation
import Observation
import YardletRemote

extension AppModelRemoteBridge {
    func composerState(taskID: String) async -> Result<RemoteComposerState, RemoteError> {
        guard let session = session(taskID), let state = watchComposer(of: session.id) else {
            return .failure(RemoteError(.notFound))
        }
        if let model, state.connectors?.contains(where: { $0.state == "pending" }) == true {
            Task { await model.refreshMCPServers(for: session) }
        }
        return .success(state)
    }

    func watchComposer(of id: UUID) -> RemoteComposerState? {
        guard let model else { return nil }
        let read = { [weak self] in
            self?.listedSession(id).map { Self.readComposerState(session: $0, model: model) }
        }
        let state: RemoteComposerState?
        if watchesComposer.contains(id) {
            state = read()
        } else {
            watchesComposer.insert(id)
            state = withObservationTracking(read) { [weak self] in
                Task { @MainActor in self?.composerMayHaveChanged(id) }
            }
        }
        let answered = answeredComposer[id]
        answeredComposer[id] = state
        if let answered, answered != state { changeHandler?(.composerState(id.uuidString)) }
        return state
    }

    private func composerMayHaveChanged(_ id: UUID) {
        watchesComposer.remove(id)
        guard answeredComposer[id] != nil else { return }
        guard watched.contains(id) else {
            answeredComposer[id] = nil
            return
        }
        _ = watchComposer(of: id)
    }

    private static func readComposerState(session: SessionRecord, model: AppModel) -> RemoteComposerState {
        let list = model.composerConnectorList(for: session, slot: Self.composerOptions(of: session, in: model).connectors)
        let rows = list?.rows.map { row in
            RemoteComposerConnector(id: row.id, name: row.name, state: String(describing: row.state),
                toolCount: row.toolCount, source: row.source == .yardlet ? "yardlet" : "session",
                connectorID: row.connectorID?.uuidString, presetID: row.presetID)
        }
        let draft = model.composerDrafts.tasks.draft(for: session.id)
        let enabled = NextMessageSuggestionPreference.isOn()
        let suggestion = enabled && session.status != .running && session.status != .waitingForApproval
            ? draft.nextMessageSuggestion : nil
        return RemoteComposerState(nextMessageSuggestion: RemoteText.short(suggestion, RemoteText.userLimit),
            queuePaused: model.followUps.isPaused(session.id), connectors: rows,
            toolListFollowsNextTurn: list?.toolListFollowsNextTurn ?? false,
            notice: RemoteText.short(draft.notice, RemoteText.errorLimit),
            harnessSwitch: NewDesign.isOn && !model.store.isTemporary(session.id) ? switchState(of: session, in: model) : nil)
    }

    func composerAction(taskID: String, action: String, itemID: String?, value: String?) async -> Result<RemoteComposerState, RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        guard !model.isHeld(session, by: TaskBlocker.holdingOffActions) else {
            return .failure(RemoteError(.busy, "The task is changing on the \(HostWords.kind)", reason: .changing))
        }
        switch action {
        case "connector":
            guard let itemID, let id = UUID(uuidString: itemID), let center = model.connectorCenter,
                  value == "on" || value == "off",
                  case let .success(state) = await composerState(taskID: taskID),
                  state.connectors?.contains(where: { $0.connectorID == itemID && $0.state != "harnessHasIt" }) == true else {
                return .failure(RemoteError(.notAllowed))
            }
            center.setConnector(id, on: value == "on", inTask: session.id)
        case "pause":
            guard FollowUpPolicy(harness: session.harness) != nil else { return .failure(RemoteError(.notAllowed)) }
            model.followUps.pause(session.id)
        case "resume": model.resumeQueue(for: session)
        case "moveUp", "moveDown", "retry", "edit":
            guard let itemID, itemID.hasPrefix("queued:"),
                  let id = UUID(uuidString: String(itemID.dropFirst("queued:".count))),
                  let item = model.followUps.item(id, in: session.id), !model.followUps.isClaimed(id),
                  let index = model.followUps.queue(for: session.id).firstIndex(where: { $0.id == id }) else {
                return .failure(RemoteError(.notFound))
            }
            guard !item.isNotFromPerson, item.state != .sent else { return .failure(RemoteError(.notAllowed)) }
            if action == "edit" {
                guard item.draft.text.count <= RemoteText.userLimit, DiffCommentPrompt.parse(item.draft.text) == nil,
                      let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      value.count <= RemoteProtocol.maxMessageCharacters, TaskMessage.parse(value) == nil,
                      model.followUps.editText(id, in: session.id, text: value) else { return .failure(RemoteError(.notAllowed)) }
            }
            else if action == "retry" { model.retryQueued(id, for: session) }
            else { model.moveQueued(id, in: session, to: index + (action == "moveUp" ? -1 : 1)) }
        default: return .failure(RemoteError(.notAllowed))
        }
        return await composerState(taskID: taskID)
    }
}
