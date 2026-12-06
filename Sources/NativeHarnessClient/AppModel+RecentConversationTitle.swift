import Foundation

extension AppModel {
    func recentConversationExcerpt(of session: SessionRecord) async -> String? {
        if transcriptBySessionID[session.id]?.isEmpty != false, codexPresentationBySessionID[session.id] == nil {
            await refreshConversationStatus(for: session)
        }
        guard let current = store.sessions.first(where: { $0.id == session.id }) else { return nil }
        let reading = RecentConversationTitle.turnLimit * 2
        let presentation = sessionToolPresentation(of: current) { ids in max(0, ids.count - reading)..<ids.count }
        return RecentConversationTitle.excerpt(of: presentation.turns)
    }

    func recentConversationTitle(for session: SessionRecord, excerpt: String) async throws -> String {
        let session = await sessionWithCurrentRuntime(session)
        switch session.harness {
        case .claudeCode:
            let executable = await startedExecutable(of: session)
            guard ExecutableLookup.current.isProgram(executable) else {
                throw HarnessAdapterError.runtimeNotFound(executable)
            }
            return try await ClaudeTitleRequest.run(
                executableURL: executable, environment: session.connection?.environment ?? [:],
                model: RecentConversationTitle.claudeModel(from: modelCatalogs.claudeModels(for: session.connection)),
                prompt: RecentConversationTitle.prompt(for: excerpt, structured: false))
        default:
            try session.connection?.validate(for: session.harness)
            let adapter = await registryAdapter(for: session)
            guard let suggesting = adapter as? any HarnessTaskTitleSuggesting else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.format("%@ did not suggest a name.", session.harness.displayName))
            }
            return try await suggesting.suggestTaskTitle(fromRecentConversation: excerpt)
        }
    }
}
