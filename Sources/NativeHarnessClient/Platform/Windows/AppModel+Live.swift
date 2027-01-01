import Foundation

extension AppModel {
    static func live(applicationAttention: (any ApplicationAttention)? = nil,
                     browserClient: @escaping @MainActor () -> BrowserHostClient? = { nil }) -> AppModel {
        let codexEnvironmentManager = CodexEnvironmentManager(
            paths: CodexEnvironmentPaths.live()
        )
        do {
            let storageRootURL = try windowsStorageRootURL()
            if !QABackground.isOn { WindowsUnfinishedSaves.removeOld(in: storageRootURL) }
            let logs = storageRootURL.appending(path: WindowsProblemReport.logFolderName, directoryHint: .isDirectory)
            AccountCheckLog.fileURL = logs.appending(path: "account-checks.log")
            let defaults = UserDefaults.yardlet
            let repository = try SQLiteSessionRepository(
                databaseURL: storageRootURL.appending(path: "session-index.sqlite3")
            )
            let runtimeVersions = RuntimeVersionCache(defaults: defaults)
            let runtimeSelections = RuntimeSelectionStore(defaults: defaults, versions: runtimeVersions)
            let antigravitySchemaCopies: AntigravitySchemaCopies? = QABackground.isOn ? nil : .live.counting(
                runtimeSelections.installsOnDisk(for: .antigravityCLI).flatMap {
                    [$0, CLIRuntimeOverrides.shared.executable(for: .antigravityCLI, requested: $0)]
                })
            antigravitySchemaCopies?.sweep()
            let model = AppModel(
                store: SessionStore(repository: repository),
                runtimeSelections: runtimeSelections,
                registry: HarnessRegistry(codexEnvironmentManager: codexEnvironmentManager,
                                          runtimeOverrides: .shared, versions: runtimeVersions,
                                          antigravitySchemaCopies: antigravitySchemaCopies),
                connections: ProviderConnectionStore(fileURL: storageRootURL.appending(path: "provider-connections.json"),
                    snapshotCacheURL: storageRootURL.appending(path: ProviderConnectionStore.snapshotCacheFileName),
                    defaults: defaults),
                modelCatalogs: HarnessModelCatalogStore(fileURL: storageRootURL.appending(path: "model-catalogs.json")),
                codexEnvironmentManager: codexEnvironmentManager,
                codexTimelineItemRepository: FileCodexTimelineItemRepository(
                    directoryURL: storageRootURL.appending(path: "codex-timeline-items")
                ),
                fileTaskIndex: FileTaskIndex(repository: FileTouchRepository(
                    directoryURL: storageRootURL.appending(path: "file-activity"))),
                transcriptRepository: FileTranscriptRepository(
                    directoryURL: storageRootURL.appending(path: "transcripts")
                ),
                conversationArchiveStore: SQLiteConversationArchiveStore(
                    databaseURL: storageRootURL.appending(path: "conversation-archive.sqlite3"),
                    appVersion: PrivateFeedbackContext.installedVersion,
                    log: { QAEventLog.append($0) }
                ),
                composerDraftRepository: FileComposerDraftRepository(
                    directoryURL: storageRootURL.appending(path: "drafts")
                ),
                taskWorkspaceRepository: UserDefaultsTaskWorkspaceRepository(defaults: defaults),
                taskSuggestionRepository: UserDefaultsTaskSuggestionRepository(defaults: defaults),
                splitRepository: FileSplitRepository(
                    fileURL: storageRootURL.appending(path: "splits.json"),
                    legacyDeskFileURL: storageRootURL.appending(path: "desks.json")
                ),
                projectRepository: FileProjectRepository(
                    fileURL: storageRootURL.appending(path: "projects.json")
                ),
                scheduleRepository: FileScheduledTaskRepository(
                    fileURL: storageRootURL.appending(path: "schedules.json")
                ),
                legacyProjectFolderPreferences: LegacyProjectFolderPreferences.stored(in: defaults),
                applicationAttention: applicationAttention,
                browserClient: browserClient
            )
            #if DEBUG
            if QABackground.isOn, let folder = ProcessInfo.processInfo.environment["YARDLET_CLAUDE_DESKTOP_QA_ROOT"], !folder.isEmpty {
                model.claudeDesktopSessionsRoot = URL(filePath: folder, directoryHint: .isDirectory)
            }
            #endif
            model.coordinationLog.fileURL = logs.appending(path: "task-coordination.log")
            model.transcriptSnapshots.fileRewind = FileRewindCenter(storageRoot: storageRootURL)
            model.transcriptSnapshots.fileRewind?.cleanUp()
            model.accountAssignments = AccountAssignmentLog(
                fileURL: storageRootURL.appending(path: AccountAssignmentLog.fileName))
            model.routingEvaluation = RoutingEvaluationStore(
                directory: storageRootURL.appending(path: "evaluation", directoryHint: .isDirectory), defaults: defaults)
            model.mailbox.writing.restore(from: storageRootURL.appending(path: "drafts"))
            model.personalAgentReadings = PersonalAgentReadings(cache: PersonalAgentCacheFiles.live)
            model.personalAgentWatch.uploads = WindowsHTTPTransport.live(followsRedirects: false)
            model.tokenUsage = TokenUsageCenter(directory: storageRootURL.appending(path: "usage", directoryHint: .isDirectory))
            model.followRuntimeChoices()
            Task { await model.refreshNotificationPermission() }
            return model
        } catch {
            return storageUnavailable(error, codexEnvironmentManager: codexEnvironmentManager,
                                      applicationAttention: applicationAttention, browserClient: browserClient)
        }
    }

    static func windowsStorageRootURL() throws -> URL {
        try WindowsDataFolder.url()
    }
}
