import Foundation

extension AppModel {
    static func storageUnavailable(
        _ error: any Error,
        codexEnvironmentManager: CodexEnvironmentManager?,
        applicationAttention: (any ApplicationAttention)? = nil,
        browserClient: @escaping @MainActor () -> BrowserHostClient? = { nil }
    ) -> AppModel {
        let scratch = UserDefaults(suiteName: FileManager.default.temporaryDirectory
            .appending(path: "yardlet-storage-unavailable-\(UUID().uuidString)").path(percentEncoded: false))!
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(),
            codexEnvironmentManager: codexEnvironmentManager,
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: scratch),
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: scratch),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: scratch),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: scratch),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: scratch),
            composerDraftRepository: InMemoryComposerDraftRepository(),
            taskWorkspaceRepository: InMemoryTaskWorkspaceRepository(),
            taskSuggestionRepository: InMemoryTaskSuggestionRepository(),
            splitRepository: InMemorySplitRepository(),
            projectRepository: InMemoryProjectRepository(),
            scheduleRepository: InMemoryScheduledTaskRepository(),
            applicationAttention: applicationAttention,
            restoresIndexOnLaunch: false,
            browserClient: browserClient
        )
        model.storageFailure = L10n.format(
            "Yardlet could not open its task list, so it shows and saves no tasks until it is restarted: %@",
            error.localizedDescription
        )
        return model
    }
}
