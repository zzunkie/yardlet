import Foundation
import Glibc

extension AppModel {
    static func live() -> AppModel {
        LoginShellPath.startReading(shell: LinuxLoginShell.path())
        let codexEnvironmentManager = CodexEnvironmentManager(
            paths: CodexEnvironmentPaths.live()
        )
        do {
            let storageRootURL = try LinuxHostPaths.dataRoot()
            AccountCheckLog.fileURL = storageRootURL.appending(path: "logs/account-checks.log")
            let defaults = UserDefaults.yardlet
            let repository = try SQLiteSessionRepository(
                databaseURL: storageRootURL.appending(path: "session-index.sqlite3")
            )
            let runtimeVersions = RuntimeVersionCache(defaults: defaults)
            let model = AppModel(
                store: SessionStore(repository: repository),
                runtimeSelections: RuntimeSelectionStore(defaults: defaults, versions: runtimeVersions),
                registry: HarnessRegistry(codexEnvironmentManager: codexEnvironmentManager,
                                          runtimeOverrides: .shared, versions: runtimeVersions),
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
                    appVersion: LinuxHostVersion.current == "dev" ? nil : LinuxHostVersion.current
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
                applicationAttention: nil
            )
            model.transcriptSnapshots.fileRewind = FileRewindCenter(storageRoot: storageRootURL)
            model.transcriptSnapshots.fileRewind?.cleanUp()
            model.accountAssignments = AccountAssignmentLog(
                fileURL: storageRootURL.appending(path: AccountAssignmentLog.fileName))
            model.followRuntimeChoices()
            model.continuations.resolvesHost = HostLookup.resolves
            return model
        } catch {
            return storageUnavailable(error, codexEnvironmentManager: codexEnvironmentManager)
        }
    }
}

enum LinuxLoginShell {
    static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let path = String(cString: raw)
            if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return ShellLaunchEnvironment.loginShellPath(environment: environment)
    }
}
