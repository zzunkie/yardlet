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
        func checkTitleLimit(model: String?) throws {
            try checkPlanLimit(session)
            if let limit = PlanLimit(accountChoice(harness: session.harness, connection: session.connection), model: model) {
                throw limit
            }
        }
        switch session.harness {
        case .claudeCode:
            let executable = await startedExecutable(of: session)
            guard ExecutableLookup.current.isProgram(executable) else {
                throw HarnessAdapterError.runtimeNotFound(executable)
            }
            let model = RecentConversationTitle.claudeModel(from: modelCatalogs.claudeModels(for: session.connection))
            try checkTitleLimit(model: model)
            return try await ClaudeTitleRequest.run(
                executableURL: executable, environment: session.connection?.environment ?? [:],
                model: model,
                prompt: RecentConversationTitle.prompt(for: excerpt, structured: false))
        default:
            try session.connection?.validate(for: session.harness)
            let adapter = await registryAdapter(for: session)
            guard let suggesting = adapter as? any HarnessTaskTitleSuggesting else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.format("%@ did not suggest a name.", session.harness.displayName))
            }
            try checkTitleLimit(model: RecentConversationTitle.codexModel(from: modelCatalogs.codexModels(for: session.connection)))
            return try await suggesting.suggestTaskTitle(fromRecentConversation: excerpt)
        }
    }
}
