import Foundation
import YardletRemote

extension AppModelRemoteBridge {
    func harnessSwitch(taskID: String, _ action: RemoteHarnessSwitchAction,
                       mayElevate: Bool) async -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        guard let model, NewDesign.isOn else { return .failure(RemoteError(.notAllowed)) }
        guard let id = session(taskID)?.id, let record = model.store.session(id), !model.store.isTemporary(id) else {
            return .failure(RemoteError(.notFound))
        }
        var returned: String?
        do {
            switch action {
            case let .readPreview(switchID): return Self.switchPreview(switchID, of: record)
            case let .readMark(markID): return Self.markPreview(markID, of: record)
            case let .choose(harness):
                try await chooseSwitch(HarnessKind(rawValue: harness), for: record, in: model, mayElevate: mayElevate)
            case let .cancel(switchID):
                try await cancelSwitch(switchID, of: record, in: model, mayElevate: mayElevate)
            case let .setMode(mode, switchID):
                try await setSwitchMode(mode, switchID, of: record, in: model)
            case let .resolve(decision, switchID):
                returned = try await resolveSwitch(decision, switchID, of: record, in: model, mayElevate: mayElevate)
            }
        } catch {
            return .failure(Self.switchRefusal(error))
        }
        return await composerState(taskID: taskID).map { RemoteHarnessSwitchAnswer(state: $0, returnedMessage: returned) }
    }

    private func chooseSwitch(_ harness: HarnessKind, for record: SessionRecord, in model: AppModel,
                              mayElevate: Bool) async throws {
        if let unsettled = model.harnessSwitchUnsettled(record.id) { throw unsettled }
        guard let choice = Self.switchState(of: record, in: model).choice(of: harness) else {
            throw RemoteError(.notAllowed, "The \(HostWords.kind) doesn't offer this harness", reason: .harness)
        }
        switch choice.blocker {
        case RemoteHarnessSwitchBlocker.notInstalled?:
            throw RemoteError(.notAllowed, "The \(HostWords.kind) doesn't have this harness", reason: .harness)
        case RemoteHarnessSwitchBlocker.signIn?:
            throw RemoteError(.notAllowed, "The harness needs a sign-in on the \(HostWords.kind)", reason: .signIn)
        case RemoteHarnessSwitchBlocker.limit?:
            throw RemoteError(.notAllowed, "The harness's account reached its limit", reason: .account)
        default:
            break
        }
        try await model.chooseHarnessForNextMessage(harness, in: record.id, mayElevate: mayElevate)
    }

    private func cancelSwitch(_ switchID: String, of record: SessionRecord, in model: AppModel, mayElevate: Bool) async throws {
        let state = try Self.switchState(switchID, of: record, in: model)
        switch state.stage {
        case RemoteHarnessSwitchStage.planned:
            model.endPlannedHarnessSwitch(record.id)
        case RemoteHarnessSwitchStage.prepared:
            try await model.chooseHarnessForNextMessage(HarnessKind(rawValue: state.originHarness), in: record.id,
                                                        mayElevate: mayElevate)
        default:
            throw HarnessSwitchError.alreadySwitching
        }
    }

    private func setSwitchMode(_ mode: RemoteHarnessSwitchMode, _ switchID: String, of record: SessionRecord,
                               in model: AppModel) async throws {
        let state = try Self.switchState(switchID, of: record, in: model)
        guard state.stage == RemoteHarnessSwitchStage.prepared, state.carry != nil,
              let wanted = HarnessSwitchContextMode(rawValue: mode.rawValue) else { throw HarnessSwitchError.alreadySwitching }
        try await model.chooseHarnessSwitchMode(wanted, for: record.id).value
        guard let pending = model.store.session(record.id)?.sessionChain?.pending, Self.switchID(pending) == switchID,
              pending.carry?.mode == wanted else { throw HarnessSwitchError.alreadySwitching }
    }

    private func resolveSwitch(_ decision: RemoteHarnessSwitchAction.Decision, _ switchID: String, of record: SessionRecord,
                               in model: AppModel, mayElevate: Bool) async throws -> String? {
        guard let pending = record.sessionChain?.pending, pending.phase == .uncertain,
              Self.switchID(pending) == switchID else { throw RemoteError(.requestNotFound) }
        switch decision {
        case .keep:
            await model.keepHarnessSwitch(record.id)
        case .undo:
            guard mayElevate || !model.harnessSwitchGoesBackToFullAccess(record) else { throw HarnessSwitchError.needsFullAccess }
            await model.undoHarnessSwitch(record.id)
        }
        guard model.store.session(record.id)?.sessionChain?.pending?.phase != .uncertain else {
            throw RemoteError(.unavailable, "The \(HostWords.kind) couldn't save the answer")
        }
        return decision == .undo ? pending.send?.messageText : nil
    }

    private static func switchState(_ switchID: String, of record: SessionRecord, in model: AppModel) throws -> RemoteHarnessSwitchState {
        let state = switchState(of: record, in: model)
        guard state.id == switchID else { throw RemoteError(.requestNotFound, "That switch is no longer waiting") }
        return state
    }

    private static func switchRefusal(_ error: any Error) -> RemoteError {
        if let refusal = error as? RemoteError { return refusal }
        switch error as? HarnessSwitchError {
        case .needsFullAccess?: return needsTerminal
        case .busy?, .planned?, .alreadySwitching?, .deliveryUnknown?, .alreadyDelivered?:
            return RemoteError(.busy, "The task is changing on the \(HostWords.kind)", reason: .changing)
        case .sameHarness?: return RemoteError(.notAllowed, "The task already uses this harness", reason: .harness)
        case .modeNotSaved?, nil: return RemoteError(.unavailable, error.localizedDescription, reason: .failed)
        }
    }

    private static func switchPreview(_ switchID: String, of record: SessionRecord) -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        guard let pending = record.sessionChain?.pending, self.switchID(pending) == switchID else {
            return .failure(RemoteError(.requestNotFound))
        }
        return .success(RemoteHarnessSwitchAnswer(preview: RemoteHarnessSwitchPreview(
            id: switchID, mode: pending.carry?.mode.rawValue, text: pending.context)))
    }

    private static func markPreview(_ markID: String, of record: SessionRecord) -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        guard let mark = HarnessSwitchMark.marks(in: record.sessionChain).first(where: { $0.id == markID }) else {
            return .failure(RemoteError(.requestNotFound))
        }
        return .success(RemoteHarnessSwitchAnswer(preview: RemoteHarnessSwitchPreview(id: markID, text: mark.handoff ?? "")))
    }
}

extension AppModelRemoteBridge {
    static func switchID(_ pending: PendingHarnessSwitch) -> String {
        "\(pending.targetEntryID.uuidString)-\(RemoteJSON.milliseconds(pending.preparedAt))"
    }

    static func switchState(of record: SessionRecord, in model: AppModel) -> RemoteHarnessSwitchState {
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        let state = HarnessHandoffState.make(
            record: record, planned: draft.plannedSwitch,
            negotiatedImageInput: model.providerCapabilitiesBySessionID[record.id]?.acceptsImageInput)
        return RemoteHarnessSwitchState(
            stage: RemoteHarnessSwitchWire.name(of: state.stage),
            id: record.sessionChain?.pending.map(switchID) ?? (state.stage == .planned ? "planned-\(state.target.rawValue)" : nil),
            originHarness: state.origin.rawValue, originName: state.origin.displayName,
            targetHarness: state.target.rawValue, targetName: state.target.displayName,
            isReturn: state.isReturn ? true : nil,
            failed: state.stage == .planned && draft.plannedSwitchFailed ? true : nil,
            carry: state.carry.map(RemoteHarnessSwitchCarry.init), choices: switchChoices(of: record, state: state, in: model))
    }

    private static func switchChoices(of record: SessionRecord, state: HarnessHandoffState,
                                      in model: AppModel) -> [RemoteHarnessSwitchChoice] {
        let installed = Set(model.runtimeSelections.newTaskDescriptors.map(\.id))
        let offered = model.harnessSwitchChoices(for: record, state: state).map { choice in
            RemoteHarnessSwitchChoice(choice, leaving: record.harness, installed: installed) {
                model.harnessSwitchRunsWithoutAsking(choice.harness, in: record)
            }
        }
        let named = Set(offered.map(\.harness))
        let missing = HarnessCatalog.builtIns.filter {
            $0.isPrimaryCodingHarness && !$0.isLegacy && !installed.contains($0.id) && !named.contains($0.id.rawValue)
        }
        return offered + missing.map {
            RemoteHarnessSwitchChoice(harness: $0.id.rawValue, harnessName: $0.displayName,
                                      blocker: RemoteHarnessSwitchBlocker.notInstalled)
        }
    }

    func withSwitchMarks(_ conversation: RemoteConversation, presentation: ConversationPresentation, of session: SessionRecord,
                         in model: AppModel) -> RemoteConversation {
        guard NewDesign.isOn else { return conversation }
        let marks = HarnessSwitchMark.marks(in: session.sessionChain)
        guard !marks.isEmpty else { return conversation }
        let placed = HarnessSwitchMark.placements(marks, in: presentation.turns, codexTurnIDs: {
            Set(Self.codexState(of: session, in: model)?.thread?.turns.map(\.id) ?? [])
        })
        guard !placed.isEmpty else { return conversation }
        var conversation = conversation
        for index in conversation.turns.indices {
            guard let mark = placed[conversation.turns[index].id],
                  let heading = conversation.turns[index].items.firstIndex(where: { $0.kind == .turn }) else { continue }
            conversation.turns[index].items[heading].switchMark = RemoteHarnessSwitchMark(mark)
        }
        return conversation
    }
}
