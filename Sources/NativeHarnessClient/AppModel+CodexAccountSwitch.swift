import Foundation

extension AppModel {
    func continueCodexTask(_ source: SessionRecord, on target: ProviderConnection) async throws -> SessionRecord {
        guard source.harness == .codex, TaskAccountSwitch.allows(target, for: source) else {
            throw ProviderConnectionError.invalidBinding
        }
        let binding = TaskAccountSwitch.binding(for: target)
        let id = source.id
        let selection = store.selectedSessionID
        let blockers = TaskBlocker.accountMoveWaits(heldMessagesGoAfter: true).filter { $0 != .accountSwitch }
        func ready() -> Bool {
            guard let current = matchingSession(source), !store.isTemporary(id),
                  !isHeld(current, by: blockers), current.additionalRoots == source.additionalRoots,
                  current.projectID == source.projectID else { return false }
            if let binding {
                return connections.connections.contains(binding) && !connections.isMovingAway(binding)
            }
            return true
        }
        guard ready(), beginAccountSwitch(of: id) else { throw ProviderConnectionError.invalidBinding }
        defer { endAccountSwitch(of: id) }
        let choice = connections.choice(for: .codex, connection: binding)
        await connections.check(choice, policy: .refresh, runtimeSelections: runtimeSelections)
        let checked = connections.choice(for: .codex, connection: binding)
        if checked.snapshot?.state == .signedOut { throw ProviderConnectionError.signedOut }
        guard checked.snapshot?.state == .signedIn else {
            throw HarnessAdapterError.invalidProviderEvent(checked.status)
        }
        guard checked.canSelect, ready() else { throw ProviderConnectionError.invalidBinding }
        let context = try await codexContinuationContext(source)
        guard ready() else { throw ProviderConnectionError.invalidBinding }
        let child = try await store.createSession(
            harness: .codex, workspaceURL: source.workspaceURL, runtimeExecutableURL: runtime(of: source),
            title: L10n.format("Continuation of %@", source.title), titleOrigin: .automatic,
            selectsSession: false, inheritedContext: context, providerOptions: source.providerOptions,
            connection: binding, projectID: source.projectID, additionalRoots: source.additionalRoots,
            isMovedToChats: source.isMovedToChats, parentTaskID: id)
        guard ready() else {
            try await discardSession(id: child.id)
            throw ProviderConnectionError.invalidBinding
        }
        if let context {
            mutateTranscript(for: child.id, publishImmediately: true) {
                $0 = TranscriptBuilder(entries: context.readingEntries)
            }
        }
        if let draft = composerDrafts.tasks.existingDraft(for: id) {
            let next = composerDrafts.tasks.draft(for: child.id)
            next.text = draft.text
            next.attachments = draft.attachments
        }
        let paused = followUps.isPaused(id)
        for item in followUps.queue(for: id) where item.state == .pending {
            followUps.append(item, to: child.id)
            followUps.remove(item.id, from: id)
        }
        if paused { followUps.pause(child.id) }
        if store.selectedSessionID == selection, selection == id || selection == nil {
            store.selectedSessionID = child.id
        }
        scheduleFollowUpDrain(for: child.id)
        return child
    }

    private func codexContinuationContext(_ source: SessionRecord) async throws -> SideChatContext? {
        let id = source.id
        var state = codexPresentationBySessionID[id]
        if let runtime = attachedRuntime(for: id), let provider = runtime.adapter as? any CodexPresentationProviding {
            state = try await provider.presentationState(for: runtime.handle)
        } else if let threadID = source.providerSessionID, let reader = await detachedCodexThreadReader(for: source) {
            if let fresh = try? await reader.readThreadPresentation(threadID: threadID, newestTurns: CodexThreadPaging.newestTurns) {
                state = fresh
            }
        }
        var entries = heldTranscript(of: id) ?? []
        if let state, let thread = state.thread {
            guard thread.id == source.providerSessionID, state.activeTurnID == nil else {
                throw ProviderConnectionError.invalidBinding
            }
            if !thread.turns.isEmpty { entries = CodexTranscriptSnapshotProjection.entries(from: state) }
        }
        let context = SideChatContext(source: source, entries: entries.filter {
            switch $0.content {
            case .user, .assistant, .plan: true
            default: false
            }
        }, characterLimit: 24_000, isTruncated: true)
        if !context.messages.isEmpty { return context }
        if let pending = source.inheritedContext, !pending.isDelivered { return pending }
        guard source.providerSessionID == nil else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.string("Couldn’t read the conversation to continue on another account."))
        }
        return nil
    }
}
