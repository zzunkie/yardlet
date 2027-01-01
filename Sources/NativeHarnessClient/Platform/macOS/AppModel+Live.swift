import Foundation

extension AppModel {
    static let macBrowserClient: @MainActor () -> BrowserHostClient? = {
        MacBrowserHost.isAvailable ? MacBrowserHost.shared.client : nil
    }

    static func live() -> AppModel {
        HostSessionEnvironment.detachFromHostSession()
        Task.detached(priority: .userInitiated) { _ = MacBrowserHost.isAvailable }
        #if DEBUG
        if let fixture = VisualFixtureScenario.requested() {
            return fixture.makeModel()
        }
        #endif
        PreferenceKeyCarryOver.run()
        CodeModePreference.convertSavedSwitch()
        MacAgentToolService.startPreparing()
        LoginShellPath.startReading(shell: ShellLaunchEnvironment.loginShellPath())
        AccountCheckLog.fileURL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName).appending(path: "logs/account-checks.log")
        let codexEnvironmentManager = CodexEnvironmentManager(
            paths: CodexEnvironmentPaths.live()
        )
        let composerDraftRepository = FileComposerDraftRepository(
            directoryURL: FileManager.default.homeDirectoryForCurrentUser
                .appending(path: YardletProduct.storageDirectoryName).appending(path: "drafts")
        )
        do {
            let storageRootURL = try YardletProduct.storageRootURL()
            let defaults = UserDefaults.yardlet
            let repository = try SQLiteSessionRepository(
                databaseURL: storageRootURL.appending(path: "session-index.sqlite3")
            )
            let transcriptRepository = MigratingTranscriptRepository(
                primary: FileTranscriptRepository(
                    directoryURL: storageRootURL.appending(path: "transcripts")
                ),
                legacy: UserDefaultsTranscriptRepository(defaults: defaults)
            )
            let codexTimelineItems = FileCodexTimelineItemRepository(
                directoryURL: storageRootURL.appending(path: "codex-timeline-items")
            )
            codexTimelineItems.moveCards(from: UserDefaultsCodexTimelineItemRepository(defaults: defaults))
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
                codexTimelineItemRepository: codexTimelineItems,
                fileTaskIndex: FileTaskIndex(repository: FileTouchRepository(
                    directoryURL: storageRootURL.appending(path: "file-activity"))),
                transcriptRepository: transcriptRepository,
                conversationArchiveStore: SQLiteConversationArchiveStore(
                    databaseURL: storageRootURL.appending(path: "conversation-archive.sqlite3")
                ),
                composerDraftRepository: composerDraftRepository,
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
                applicationAttention: MacApplicationAttention(),
                browserClient: macBrowserClient
            )
            model.transcriptSnapshots.fileRewind = FileRewindCenter(storageRoot: storageRootURL)
            model.transcriptSnapshots.fileRewind?.cleanUp()
            model.accountAssignments = AccountAssignmentLog(
                fileURL: storageRootURL.appending(path: AccountAssignmentLog.fileName))
            model.mailbox.writing.restore(from: storageRootURL.appending(path: "drafts"))
            model.personalAgentReadings = PersonalAgentReadings(cache: PersonalAgentCacheFiles.live)
            model.simulators = SimulatorCenter(
                backends: [MacIOSSimulatorBackend(), AndroidEmulatorBackend(copiesHome: simulatorCopiesHome())],
                record: simulatorStartRecord())
            wireSimulatorScreens(to: model)
            model.simulatorTools.drivers[.iOS] = MacIOSSimulatorDriver(screens: MacSimulatorScreens.shared)
            model.simulatorTools.drivers[.android] = MacAndroidEmulatorDriver(screens: MacSimulatorScreens.shared)
            model.simulatorTools.scrub = { MacAgentToolService.shared.broker.scrubPageText($0) }
            wireSimulatorInstalls(to: model)
            model.coordinationLog.fileURL = storageRootURL.appending(path: "logs/task-coordination.log")
            model.followRuntimeChoices()
            return model
        } catch {
            return storageUnavailable(error, codexEnvironmentManager: codexEnvironmentManager,
                                      applicationAttention: MacApplicationAttention(), browserClient: macBrowserClient)
        }
    }

    static func wireSimulatorScreens(to model: AppModel) {
        let screens = MacSimulatorScreens.shared
        screens.onUnsupported = { [weak model] toolchain in model?.simulators.markNotSupportedYet(toolchain) }
        screens.onDeviceLetGo = { [weak model] _ in
            Task { await model?.simulators.refreshDevices() }
        }
        model.endSimulatorScreens = { screens.endAll() }
    }

    static func wireSimulatorInstalls(to model: AppModel) {
        let record: any SimulatorInstallRecordStore = QABackground.isOn
            ? InMemorySimulatorInstallRecord() : SimulatorInstallRecordFile(url: simulatorFolder().appending(path: "installed.json"))
        model.simulatorInstalls = SimulatorInstalls(installers: [MacIOSRuntimeInstaller(), AndroidSDKInstaller()], record: record)
        model.simulatorInstalls.onInstalled = { [weak model] _ in
            guard let model else { return }
            await model.simulators.refreshChecks()
            await model.simulators.refreshDevices()
        }
        guard !QABackground.isOn else { return }
        model.askToRemoveSimulatorInstalls = { items in
            SimulatorRemovalQuestion(items: items).alert().runModal() == .alertFirstButtonReturn
        }
        model.reportSimulatorRemovalFailures = { failures in
            _ = SimulatorRemovalQuestion.failureAlert(failures).runModal()
        }
    }

    private static func simulatorFolder() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: "\(YardletProduct.applicationSupportDirectoryName)/Simulator", directoryHint: .isDirectory)
    }

    private static func simulatorCopiesHome() -> URL {
        guard !QABackground.isOn else {
            return FileManager.default.temporaryDirectory.appending(path: "yardlet-qa-avd-\(ProcessInfo.processInfo.processIdentifier)",
                                                                    directoryHint: .isDirectory)
        }
        return simulatorFolder().appending(path: "AVD", directoryHint: .isDirectory)
    }

    private static func simulatorStartRecord() -> any SimulatorBootRecordStore {
        guard !QABackground.isOn else { return InMemorySimulatorBootRecord() }
        return SimulatorBootRecordFile(url: simulatorFolder().appending(path: "started-devices.json"))
    }
}
