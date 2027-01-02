import SwiftUI

struct TaskDetail: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.codexStatusPanel) private var codexStatus
    @Environment(\.terminalShellLaunch) private var terminalShellLaunch
    @AppStorage(TerminalLocation.key) private var terminalLocation = TerminalLocation.bottom.rawValue
    @Environment(\.sessionRail) private var railServices
    @Environment(\.composerConnectors) private var composerConnectors
    @Environment(\.taskFolderMissing) private var folderMissing
    @Environment(\.taskAccountMove) private var accountMove
    @Environment(\.botCenter) private var botCenter
    @Environment(\.simulatorPanel) private var simulatorPanel
    @AppStorage(SimulatorPreference.key) private var simulatorSwitch = true
    @AppStorage(AntigravityLiveSteer.preferenceKey) private var antigravitySteerSwitch = false
    @Environment(\.taskAreaHeader) private var areaHeader
    @Environment(\.openWindowItemInNewTab) private var openWindowItemInNewTab
    var conversationOnly = false
    var sideChat: AnyView? = nil
    var onOpenSideChat: (() -> Void)? = nil
    var sidePanelTasks: SidePanelTaskServices? = nil
    let session: SessionRecord
    let composerDraft: TaskComposerDraft
    @Bindable var workspaceState: TaskWorkspaceState
    @Binding var panelState: TaskSurfaceNavigationProjection.PanelState
    var focusedSurface: FocusState<TaskSurface?>.Binding
    let transcript: TaskTranscriptReader
    var isReadingSavedConversation = false
    let errorMessage: String?
    let codexTaskState: TaskCodexStateReader
    let codexHistorySelection: CodexHistorySearchSelection?
    let codexQueue: [CodexQueuedSubmission]
    var isCodexQueuePaused = false
    let codexCapabilities: CodexCapabilityState
    let providerCapabilities: ProviderCapabilityState?
    let providerUsage: HarnessProtocolUsage?
    var restoredCodexTokenUsage: CodexThreadTokenUsage? = nil
    let isProviderAttached: Bool
    let onShowCodexCapabilities: () -> Void
    let conversationActions: ConversationActions
    let composerActions: ComposerActions
    @State private var editingDraft: CodexComposerDraft?
    @State private var editingDraftID = UUID()
    @State private var selectedSubtaskID: String?
    @State private var subtaskReturnSurfaceID: String?
    @State private var stoppingSubtaskIDs: Set<String> = []
    @State private var backgroundingSubtaskIDs: Set<String> = []
    @State private var subtaskErrors: [String: String] = [:]
    @State private var stoppingTerminalIDs: Set<String> = []
    @State private var dockedWaits: [DockedRequestWait] = []
    @State private var pendingUnsavedSend: PendingUnsavedSend?
    @State private var isSavingUnsavedForSend = false

    private struct PendingUnsavedSend {
        let dirtyPaths: [String]
        let send: @MainActor () -> Void
        let cancel: @MainActor () -> Void
    }

    private var entries: [TranscriptEntry] { transcript.read().entries }

    private func readCodexState() -> CodexTaskState? { codexTaskState.read() }

    private var shownCodexTokenUsage: CodexThreadTokenUsage? { shownCodexTokenUsage(in: readCodexState()) }

    private func shownCodexTokenUsage(in codexTaskState: CodexTaskState?) -> CodexThreadTokenUsage? {
        codexTaskState?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage ?? restoredCodexTokenUsage
    }

    private func restoreDraft(_ draft: CodexComposerDraft) {
        editingDraft = draft
        editingDraftID = UUID()
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.taskSurface)
#endif
        Group {
            if conversationOnly, let activity = selectedSubtask, let onReadSubtask = conversationActions.readSubtask {
                subtaskPane(activity, reader: onReadSubtask)
                    .environment(\.workSurfaceNavigation, nil)
            } else if conversationOnly { chatSurface }
            else { dockedWorkspace }
        }
        .onChange(of: session.providerSessionID) { _, _ in clearSubtask() }
        .onChange(of: session.connection) { _, _ in clearSubtask() }
        .onChange(of: session.environmentScope) { _, _ in clearSubtask() }
        .onDisappear {
            if !conversationOnly {
                workspaceState.leaveTerminal()
                railServices?.window.forget(session.id)
            }
            editingDraft = nil
            selectedSubtaskID = nil
            subtaskReturnSurfaceID = nil
            stoppingSubtaskIDs = []
            backgroundingSubtaskIDs = []
            subtaskErrors = [:]
            stoppingTerminalIDs = []
        }
    }

    private var dockedWorkspace: some View {
        TaskWorkspaceLayout(
            showsTrailing: panelState.trailingSurfaceID != nil,
            showsTerminal: panelState.isTerminalPresented,
            preferences: $workspaceState.layout,
            wantsRail: railServices?.window.isShown(session.id) ?? false,
            onRailFitChange: { fits in railServices?.window.setFits(fits, for: session.id) },
            onReturnToChat: closeTrailingSurface,
            onCloseTrailing: closeTrailingSurface,
            onCloseTerminal: closeTerminal,
            chat: { chatSurface },
            rail: { railHost(isRaised: false) },
            trailing: {
                Group {
                    if panelState.trailingSurfaceID == "subtask" {
                        if let activity = selectedSubtask, let onReadSubtask = conversationActions.readSubtask {
                            subtaskPane(activity, reader: onReadSubtask)
                        } else {
                            Color.clear.onAppear(perform: returnFromSubtask)
                        }
                    } else if panelState.trailingSurfaceID == TaskPanelDetail.surfaceID {
                        if let detail = workspaceState.panelDetail {
                            detailPane(detail)
                        } else {
                            Color.clear.onAppear(perform: workspaceState.closePanelDetail)
                        }
                    } else if panelState.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                        SidePanelLauncher(
                            workspaceURL: session.workspaceURL, choices: sidePanelChoices,
                            pages: { [workspaceState] in
                                TaskSidePanelTabs.visitedPageTabs(workspaceState.browserTabs,
                                                                  icons: workspaceState.browserClient?.addressHistory,
                                                                  limit: SidePanelLauncherList.pageCount)
                            },
                            tasks: { [sidePanelTasks] in sidePanelTasks?.choiceTabs() ?? [] },
                            onOpen: openSidePanel,
                            onOpenPage: openLauncherPage,
                            onRemovePage: { workspaceState.browserTabs.removeVisited($0) },
                            onClose: { closeSidePanelTab(TaskSurfaceNavigationProjection.launcherID) })
                    } else if let id = panelState.trailingSurfaceID,
                              let taskID = TaskSurfaceNavigationProjection.taskID(inTab: id) {
                        if let sidePanelTasks, let record = sidePanelTasks.record(taskID) {
                            sidePanelTasks.tab(record) { closeSidePanelTab(id) }
                        } else {
                            Color.clear.onAppear { closeSidePanelTab(id) }
                        }
                    } else if let key = TaskSurfaceNavigationProjection.browserKey(inTab: panelState.trailingSurfaceID) {
                        browserTabPane(key)
                    } else if let tab = workspaceState.shownFileTab {
                        TaskFilesPane(
                            workspaceURL: session.workspaceURL,
                            workspace: workspaceState,
                            tab: tab,
                            transcript: transcript,
                            codexTaskState: codexTaskState,
                            defaultAuthor: (session.harness.displayName, session.harness),
                            onClose: { closeSidePanelTab(tab.id) },
                            openInBrowser: openInTaskBrowser,
                            onAttachFile: { url in
                                composerDraft.attachments.append(.mention(name: url.lastPathComponent, path: url))
                                workspaceState.keyboardFocus.move(to: .chat)
                            },
                            onAttachSelection: { selection, fileName in
                                TerminalSelectionText.attach(selection, from: fileName, to: composerDraft)
                                workspaceState.keyboardFocus.move(to: .chat)
                            },
                            onOpenChanges: { openSurface(.diff) }
                        )
                    } else if let id = panelState.trailingSurfaceID,
                              let key = TaskSurfaceNavigationProjection.simulatorKey(inTab: id) {
                        if offersSimulator, let simulatorPanel {
                            SimulatorPane(task: session.id, tab: key, workspaceURL: session.workspaceURL,
                                          services: simulatorPanel, attached: workspaceState.simulators[key],
                                          onClose: { closeSidePanelTab(id) })
                                .id(id)
                        } else {
                            Color.clear.onAppear { closeSidePanelTab(id) }
                        }
                    } else if panelState.trailingSurfaceID == "sideChat", let sideChat {
                        sideChat
                    } else if panelState.trailingSurfaceID == TaskSurfaceNavigationProjection.terminalID {
                        terminalPane(inSidePanel: true)
                    } else if let id = panelState.trailingSurfaceID, let surface = TaskSurface(rawValue: id) {
                        auxiliarySurface(surface)
                    }
                }
                .environment(\.workSurfaceNavigation, sidePanelNavigation)
            },
            bottom: { auxiliarySurface(.terminal) }
        )
        .overlay(alignment: .topTrailing) {
            if let railServices, railServices.window.isRaised(session.id) {
                SessionRailRaisedLayer(drawsSurface: !NewDesign.isOn, onDismiss: railServices.window.dismissRaised) {
                    railHost(isRaised: true)
                }
                    .padding(.top, areaHeader?.height ?? 0)
            }
        }
        .onChange(of: panelState.trailingSurfaceID) { previous, _ in
            workspaceState.fileTabs.flushActiveTab(in: session.workspaceURL, tabID: previous)
        }
        .onChange(of: offersSimulator, initial: true) { _, offers in
            let ids = panelState.trailingTabs.filter { TaskSurfaceNavigationProjection.simulatorKey(inTab: $0) != nil }
            guard !offers, simulatorPanel != nil, !ids.isEmpty else { return }
            panelState = TaskSurfaceNavigationProjection.closingTrailingTabs(ids, in: panelState)
        }
        .onChange(of: terminalLocation, initial: true) { _, raw in
            let moved = TaskSurfaceNavigationProjection.relocatingTerminal(
                panelState, to: TerminalLocation(rawValue: raw) ?? .bottom)
            if moved != panelState { panelState = moved }
        }
        .task(id: panelState.trailingSurfaceID != nil) {
            guard panelState.trailingSurfaceID != nil else { return }
            guard let found = try? await GitDiffService().repositories(
                containing: [session.workspaceURL] + session.additionalRootURLs) else { return }
            workspaceState.hasRepository = !found.isEmpty
        }
#if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: BrowserHostQAFixture.openBrowserPanel)) { note in
            showBrowserTab(note.object as? UUID)
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowserHostQAFixture.closeBrowserPanel)) { _ in
            closeTrailingSurface()
        }
        .onAppear {
            BrowserHostQAFixture.composerDraft = composerDraft
            BrowserHostQAFixture.startIfRequested(session: session.id)
            SimulatorPanelQA.startIfRequested(session: session.id)
        }
#endif
    }

    private var chatSurface: some View {
        VStack(spacing: 0) {
            TaskTranscriptView(transcript) { transcript in
                TaskConversationView(
                    harness: session.harness,
                    workspaceURL: session.workspaceURL,
                    transcript: transcript,
                    sessionStatus: session.status,
                    latestTurnIsComplete: session.completionState == .completed,
                    latestTurnWasCutOff: session.completionState == .interrupted,
                    codexTaskState: readCodexState(),
                    codexHistorySelection: codexHistorySelection,
                    providerSessionID: session.providerSessionID,
                    transcriptReading: workspaceState.transcript,
                    codexReading: workspaceState.codex,
                    actions: chatActions,
                    isReadingSavedConversation: isReadingSavedConversation,
                    renderState: workspaceState.conversationRender,
                    sessionChain: session.sessionChain
                )
                .onPreferenceChange(DockedRequestWaitsKey.self) { dockedWaits = $0 }
                .onChange(of: Self.runningSubtasks(
                    stoppingSubtaskIDs.union(backgroundingSubtaskIDs).union(subtaskErrors.keys), in: transcript
                )) { before, running in
                    settleSubtaskControls(before: before, running: running)
                }
            }
            .environment(\.transcriptWorkspaceURL, session.workspaceURL)
            .environment(\.conversationFind, workspaceState.conversationFind)
            .environment(\.openURL, OpenURLAction { url in
                if ConversationLinkKind(url) == .web {
                    openInTaskBrowser(url)
                } else {
                    openURL(url)
                }
                return .handled
            })
            .transformEnvironment(\.conversationLinkPlaces) { $0.browserPanel = openInTaskBrowser }
            .environment(\.transcriptTerminalRun, codeBlockRun)
            .environment(\.transcriptComposerDraft, TranscriptComposerDraft(draft: { text in draftIntoComposer(text) }))
            .overlay(alignment: .top) {
                if !conversationOnly { ConversationTopEdgeFade() }
            }
            .overlay(alignment: .topTrailing) {
                ConversationFindBar(find: workspaceState.conversationFind)
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                    .clearOfFloatingPanel()
            }

            if NewDesign.isOn, let botCenter {
                TaskCallsBlock(center: botCenter, taskID: session.id, title: session.title)
                    .padding(.horizontal, 24)
            }

            if let errorMessage, let notice = TaskErrorNotice.message(
                errorMessage, harness: session.harness, entries: entries, codexTaskState: readCodexState()) {
                TranscriptErrorCard(
                    harness: session.harness, message: notice, recoverable: true,
                    onShowHarnessSettings: session.harness == .codex
                        ? onShowCodexCapabilities : conversationActions.showHarnessSettings,
                    signIn: conversationActions.signIn,
                    providerNotices: conversationActions.providerNotices
                )
                .conversationColumn()
                .clearOfFloatingPanel()
            }

            if let folderMissing {
                TaskFolderMissingBanner(notice: folderMissing).clearOfFloatingPanel()
            }

            if let edit = composerDraft.editState, let rewindActions = conversationActions.rewind {
                ConversationEditBanner(canCancel: edit.preparedProviderSessionID == nil, onCancel: rewindActions.cancelEdit)
                    .clearOfFloatingPanel()
            }

            if let providerNotices = conversationActions.providerNotices,
               ProviderNoticeLines.showsAnything(providerNotices) {
                ProviderNoticeLines(notices: providerNotices).clearOfFloatingPanel()
            }

            if let accountMove {
                TaskAccountMoveLine(notice: accountMove).clearOfFloatingPanel()
            }

            if session.harness == .codex, let codexStatus {
                TaskObservationScope { codexStatusPanel(codexStatus) }.clearOfFloatingPanel()
            }

            if let pending = pendingUnsavedSend {
                UnsavedFilesComposerBanner(
                    filePaths: pending.dirtyPaths,
                    isSaving: isSavingUnsavedForSend,
                    onSaveAndSend: {
                        guard !isSavingUnsavedForSend else { return }
                        isSavingUnsavedForSend = true
                        Task {
                            let ok = await workspaceState.fileTabs.saveAllDirty(in: session.workspaceURL)
                            isSavingUnsavedForSend = false
                            if ok {
                                let send = pending.send
                                pendingUnsavedSend = nil
                                send()
                            } else if let firstDirty = workspaceState.fileTabs.dirtyFilePaths.first {
                                openDirtyFileTab(firstDirty)
                            }
                        }
                    },
                    onSendAnyway: {
                        let send = pending.send
                        pendingUnsavedSend = nil
                        send()
                    },
                    onCancel: {
                        let cancel = pending.cancel
                        pendingUnsavedSend = nil
                        cancel()
                    }
                )
                .attachedAboveComposer()
                .clearOfFloatingPanel()
            }

            TaskTranscriptView(transcript) { transcript in
                let backgroundTasks = BackgroundTasksProjection(
                    entries: transcript.railEntries, includesAgents: !railLists(.agents),
                    includesTasks: !railLists(.backgroundTasks))
                if backgroundTasks.isShown {
                    BackgroundTasksBar(projection: backgroundTasks, actions: activityActions)
                        .attachedAboveComposer()
                        .clearOfFloatingPanel()
                }
            }

            TaskTranscriptView(transcript) { transcript in
                PromptComposer(
                    harness: session.harness,
                    composerDraft: composerDraft,
                    skills: codexCapabilities.skills.filter(\.enabled),
                    modes: codexCapabilities.modes,
                    selectedModeID: codexCapabilities.selectedModeID,
                    modelCatalog: codexCapabilities.modelCatalog,
                    runLocation: codexCapabilities.selectedRunLocation,
                    providerSession: session,
                    providerEntries: transcript.railEntries,
                    providerCapabilities: providerCapabilities,
                    providerUsage: providerUsage,
                    isProviderAttached: isProviderAttached,
                    isRunning: session.status == .running
                        || session.status == .waitingForApproval,
                    canSteer: presentationPolicy.showsCodexComposerControls
                        ? readCodexState()?.activeTurnID != nil
                        : (session.harness == .claudeCode || session.harness == .antigravityCLI && antigravitySteers)
                            && isProviderAttached,
                    antigravitySteers: antigravitySteers,
                    prefilledDraft: editingDraft,
                    prefilledDraftID: editingDraftID,
                    codexQueue: codexQueue,
                    isCodexQueuePaused: isCodexQueuePaused,
                    mentionRoots: [session.workspaceURL] + session.additionalRootURLs,
                    codexHasThread: session.providerSessionID != nil,
                    codexTokenUsage: shownCodexTokenUsage,
                    canOpenSideChat: onOpenSideChat != nil,
                    workspaceURL: session.workspaceURL,
                    approvalWait: isProviderAttached
                        ? ApprovalWaitSend(harness: session.harness, docked: dockedWaits,
                                           isBoundForm: composerActions.isBoundForm)
                        : nil,
                    actions: promptActions
                )
                .equatable()
                .clearOfFloatingPanel()
            }
            .accessibilitySortPriority(ParityAccessibility.composer)
            .zIndex(1)
        }
    }

    private var chatActions: ConversationActions {
        var actions = conversationActions
        actions.restoreDraft = { if composerDraft.hasRoom(forRequest: $0) { restoreDraft($0) } }
        actions.subtaskControls = activityActions
        actions.answersFromComposer = composerActions.answerApproval != nil
        actions.runInTerminal = conversationOnly ? nil : { runInTerminal($0) }
        let allowsRetry = (session.status == .ready || session.status == .failed)
            && composerDraft.editState == nil && codexQueue.isEmpty
        if !allowsRetry { actions.retryTurn = nil }
        if !canStartCodexTurn {
            actions.implementCodexPlan = nil
            actions.answerQuestion = nil
        }
        return actions
    }

    private var promptActions: ComposerActions {
        var actions = composerActions
        let send = composerActions.send
        actions.send = { input in
            editingDraft = nil
            gateUnsavedFilesBeforeSend(
                perform: { send(input) },
                restoreOnCancel: {
                    if composerDraft.text.isEmpty, !input.text.isEmpty {
                        composerDraft.text = input.text
                    }
                }
            )
        }
        actions.submitCodex = composerActions.submitCodex.map { submit in
            { draft, action in
                editingDraft = nil
                gateUnsavedFilesBeforeSend(
                    perform: { submit(draft, action) },
                    restoreOnCancel: { restoreDraft(draft) }
                )
            }
        }
        actions.submitFollowUp = composerActions.submitFollowUp.map { submit in
            { input, action in
                editingDraft = nil
                gateUnsavedFilesBeforeSend(
                    perform: { submit(input, action) },
                    restoreOnCancel: {
                        if composerDraft.text.isEmpty, !input.text.isEmpty {
                            composerDraft.text = input.text
                        }
                    }
                )
            }
        }
        actions.editQueued = composerActions.editQueued.map { edit in
            { itemID in
                let draft = edit(itemID)
                if let draft { restoreDraft(draft) }
                return draft
            }
        }
        return actions
    }

    private func gateUnsavedFilesBeforeSend(
        perform: @escaping @MainActor () -> Void,
        restoreOnCancel: @escaping @MainActor () -> Void
    ) {
        guard NewDesign.isOn else {
            perform()
            return
        }
        let dirty = workspaceState.fileTabs.dirtyFilePaths
        guard !dirty.isEmpty else {
            perform()
            return
        }
        if FileAutoSavePreference.isEnabled() {
            Task {
                let ok = await workspaceState.fileTabs.flushAutoSaveIfEnabled(in: session.workspaceURL)
                if ok {
                    perform()
                } else {
                    restoreOnCancel()
                    if let first = workspaceState.fileTabs.dirtyFilePaths.first {
                        openDirtyFileTab(first)
                    }
                }
            }
        } else {
            pendingUnsavedSend = PendingUnsavedSend(dirtyPaths: dirty, send: perform, cancel: restoreOnCancel)
        }
    }

    private func openDirtyFileTab(_ path: String) {
        let url = WorkspaceFileLocation.url(for: path, in: session.workspaceURL)
        _ = workspaceState.openFileTab(url, in: session.workspaceURL)
    }

    private func codexStatusPanel(_ status: CodexStatusPanelState) -> some View {
        let codexTaskState = readCodexState()
        return CodexStatusPanel(
            projection: CodexStatusProjection(
                sessionID: codexTaskState?.thread?.sessionID,
                threadID: session.providerSessionID,
                descendantThreadIDs: CodexStatusProjection.descendantThreadIDs(in: codexTaskState),
                tokenUsage: shownCodexTokenUsage,
                rateLimits: status.reading.rateLimits,
                isReadingRateLimits: status.reading.isReading,
                selectedModel: codexCapabilities.modelCatalog.selection?.model
            ),
            onClose: status.close
        )
        .attachedAboveComposer()
    }

    private func railLists(_ card: SessionRailCardKind) -> Bool {
        guard !conversationOnly, let railServices else { return false }
        return railServices.window.isOnScreen(session.id)
            && !railServices.preferences.preferences.isHidden(card)
    }

    private var antigravitySteers: Bool { antigravitySteerSwitch && AntigravityLiveSteer.isSupported }

    private func railOptions(_ transcript: TranscriptTurns, codexTaskState: CodexTaskState?) -> ComposerSessionOptions {
        ComposerSessionOptionsProjection.make(
            harness: session.harness, session: session, codexCapabilities: codexCapabilities,
            providerCapabilities: providerCapabilities, providerUsage: providerUsage,
            codexTokenUsage: shownCodexTokenUsage(in: codexTaskState),
            entries: transcript.railEntries, isAttached: isProviderAttached, antigravitySteers: antigravitySteers)
    }

    @ViewBuilder
    private func railHost(isRaised: Bool) -> some View {
        if let railServices {
            TaskTranscriptView(transcript) { transcript in
                railHost(railServices, transcript: transcript, isRaised: isRaised)
            }
        }
    }

    private func railHost(_ railServices: SessionRailServices, transcript: TranscriptTurns, isRaised: Bool) -> some View {
        let codexTaskState = codexTaskState.readRail()
        let options = railOptions(transcript, codexTaskState: codexTaskState)
        return SessionRailHost(
            services: railServices, session: session, entries: transcript.railEntries,
            codexPlan: codexTaskState?.thread?.turns.last(where: { $0.plan != nil })?.plan,
            codexState: codexTaskState,
            codexChanges: codexChanges(in: codexTaskState),
            options: options,
            connectors: ComposerConnectorList.make(options.connectors, connectors: composerConnectors?.records ?? [],
                                                   taskState: composerConnectors?.taskState ?? { _ in .on },
                                                   standInServerNames: composerConnectors?.standInServerNames ?? []),
            folds: $workspaceState.railFolds,
            actions: railActions(options: options),
            isRaised: isRaised,
            panelBrowserKey: TaskSurfaceNavigationProjection.browserKey(inTab: panelState.trailingSurfaceID))
    }

    private func railActions(options: ComposerSessionOptions) -> SessionRailActions {
        let isRunning = session.status == .running || session.status == .waitingForApproval
        return SessionRailActions(
            onChoose: { composerActions.apply($0) },
            prepareModels: composerActions.prepareModels,
            onPrepareSettings: composerActions.prepareProviderSettings,
            accountMenu: railServices?.accountMenu,
            compact: .make(options: options, actions: promptActions, isRunning: isRunning,
                           isEditing: composerDraft.editState != nil, isAttached: isProviderAttached),
            connectors: composerConnectors,
            refreshConnectors: composerActions.refreshConnectors,
            backgroundTasks: activityActions,
            openTaskOutput: session.harness == .claudeCode ? { activity in
                workspaceState.showPanelDetail(.claudeTaskOutput(activityID: activity.id, title: activity.title))
            } : nil,
            terminals: railTerminalActions,
            openSchedule: railServices.map { services in { services.agents.openSchedule($0) } },
            agents: railAgentActions,
            openBrowser: { showBrowserTab(railServices?.agents.browserPreviewTab()?.key) },
            openChanges: { openSurface(.diff) },
            pullRequest: railPullRequestActions(session.id),
            otherPullRequest: { [id = session.id] in
                railPullRequestActions(PullRequestDetailCenter.key(taskID: id, other: $0.url))
            },
            toggleInfo: NewDesign.isOn ? { [id = session.id] in railServices?.window.toggle(for: id) } : nil)
    }

    private var railAgentActions: SessionRailAgentActions? {
        guard let railServices else { return nil }
        let subtasks = activityActions
        return SessionRailAgentActions(
            open: { agent in
                switch agent.kind {
                case let .harnessSubtask(activity): subtasks?.open(activity)
                case let .codexThread(threadID):
                    workspaceState.showPanelDetail(.codexThread(threadID, title: agent.title))
                case let .antigravitySubagent(conversationID):
                    workspaceState.showPanelDetail(.antigravitySubagent(conversationID, title: agent.title))
                case let .yardletAgent(agentID?, _):
                    workspaceState.showPanelDetail(.agentRun(agentID, title: agent.title))
                case .yardletAgent(nil, _): break
                case let .childTask(id): railServices.agents.openTask(id)
                }
            },
            stop: { agent in
                switch agent.kind {
                case let .harnessSubtask(activity): subtasks?.stop?(activity)
                case let .yardletAgent(agentID?, _):
                    if let run = railServices.agents.agentRun(agentID) { railServices.agents.stopAgentRun(run) }
                case let .childTask(id): railServices.agents.stopChildTask(id)
                default: break
                }
            },
            isStopping: { agent in
                if case let .harnessSubtask(activity) = agent.kind { return stoppingSubtaskIDs.contains(activity.id) }
                return false
            },
            requests: conversationActions,
            childRequests: { id in railServices.agents.childRequests(id) })
    }

    private var railTerminalActions: SessionRailTerminalActions? {
        guard session.harness == .codex, let railServices, let stop = railServices.agents.stopTerminal,
              let stopAll = railServices.agents.stopAllTerminals else { return nil }
        return SessionRailTerminalActions(
            open: { terminal in
                workspaceState.showPanelDetail(.codexTerminal(processID: terminal.processID, itemID: terminal.itemID,
                                                              title: terminal.command))
            },
            stop: { terminal in
                stoppingTerminalIDs.insert(terminal.id)
                Task {
                    do { try await stop(terminal) } catch { stoppingTerminalIDs.remove(terminal.id) }
                }
            },
            stopAll: { Task { try? await stopAll() } },
            isStopping: { stoppingTerminalIDs.contains($0) })
    }

    @ViewBuilder
    private func detailPane(_ detail: TaskPanelDetail) -> some View {
        switch detail {
        case let .agentRun(id, title):
            AgentRunPane(title: title, run: railServices?.agents.agentRun(id),
                         kept: railServices?.agents.agentRun(id) == nil ? railServices?.agents.keptAgentRun(id) : nil,
                         workspaceURL: session.workspaceURL, actions: conversationActions.answeringRequests(ofAgentRun: id),
                         onStop: railServices.map { services in { services.agents.stopAgentRun($0) } },
                         onClose: workspaceState.closePanelDetail)
                .id(id)
        case let .codexThread(threadID, title):
            CodexChildThreadPane(
                threadID: threadID, title: title, workspaceURL: session.workspaceURL,
                refreshKey: "\(readCodexState()?.activeTurnID ?? "")|\(readCodexState()?.thread?.turns.last?.items.count ?? 0)",
                load: { [railServices] in
                    guard let railServices else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
                    }
                    return try await railServices.agents.readCodexThread(threadID)
                },
                onClose: workspaceState.closePanelDetail)
                .id(threadID)
        case let .antigravitySubagent(conversationID, title):
            AntigravitySubagentPane(
                conversationID: conversationID, title: title, workspaceURL: session.workspaceURL,
                refreshKey: "\(session.status)|\(session.completionState)",
                load: { [railServices] in
                    guard let railServices else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
                    }
                    return try await railServices.agents.readAntigravitySubagent(conversationID)
                },
                onClose: workspaceState.closePanelDetail)
                .id(conversationID)
        case let .claudeTaskOutput(activityID, title):
            let activity = runningOrLatestActivity(activityID)
            BackgroundOutputPane(
                title: title, workspaceURL: session.workspaceURL,
                isRunning: activity.map { isRunningActivity($0.id) } ?? false,
                read: { [railServices] in
                    guard let activity, let output = await railServices?.agents.readTaskOutput(activity) else {
                        return activity?.output.map { ($0, false) }
                    }
                    return (output.text, output.isTruncated)
                },
                onClose: workspaceState.closePanelDetail)
                .id(activityID)
        case let .codexTerminal(processID, itemID, title):
            let output = codexCommandOutput(itemID)
            BackgroundOutputPane(
                title: title, workspaceURL: session.workspaceURL, isRunning: !stoppingTerminalIDs.contains(processID),
                read: { output.map { ($0, false) } ?? ("", false) },
                onClose: workspaceState.closePanelDetail)
                .id(processID)
        }
    }

    private func runningOrLatestActivity(_ id: String) -> HarnessActivity? {
        entries.compactMap { entry -> HarnessActivity? in
            if case let .activity(activity, _) = entry.content, activity.id == id { return activity }
            return nil
        }.last
    }

    private func isRunningActivity(_ id: String) -> Bool {
        entries.contains { entry in
            if case let .activity(activity, .running) = entry.content { return activity.id == id }
            return false
        }
    }

    private func codexCommandOutput(_ itemID: String) -> String? {
        for turn in (readCodexState()?.thread?.turns ?? []).reversed() {
            for item in turn.items where item.id == itemID {
                if case let .commandExecution(command) = item.content { return command.aggregatedOutput }
            }
        }
        return nil
    }

    private func railPullRequestActions(_ id: UUID) -> SessionRailPullRequestActions? {
        guard let details = railServices?.details else { return nil }
        return SessionRailPullRequestActions(
            refresh: { Task { await details.refresh(id) } },
            loadLog: { check in Task { await details.loadLog(taskID: id, check: check) } },
            closeLog: { details.closeLog(taskID: id, check: $0) },
            rerunFailed: { checks in Task { await details.rerunFailed(taskID: id, checks: checks) } },
            requestMerge: { details.requestMerge(taskID: id, $0) },
            confirmMerge: { Task { await details.confirmMerge(taskID: id) } },
            cancelMerge: { details.cancelMerge(taskID: id) },
            setAutoFix: { details.setAutoFix($0, taskID: id) },
            draftFix: { draftIntoComposer($0) })
    }

    private func draftIntoComposer(_ text: String) {
        let typed = composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        composerDraft.text = typed.isEmpty ? text : composerDraft.text + "\n\n" + text
        workspaceState.keyboardFocus.move(to: .chat)
    }

    private var selectedSubtask: HarnessActivity? {
        entries.compactMap { entry -> HarnessActivity? in
            if case let .activity(activity, _) = entry.content, activity.id == selectedSubtaskID { return activity }
            return nil
        }.last
    }

    private var activityActions: HarnessActivityActions? {
        guard session.harness == .claudeCode, conversationActions.readSubtask != nil else { return nil }
        var stop: (@MainActor @Sendable (HarnessActivity) -> Void)?
        if isProviderAttached && conversationActions.stopSubtask != nil { stop = { activity in stopSubtask(activity) } }
        var runInBackground: (@MainActor @Sendable (HarnessActivity) -> Void)?
        if isProviderAttached && conversationActions.backgroundSubtask != nil {
            runInBackground = { activity in backgroundSubtask(activity) }
        }
        return HarnessActivityActions(
            open: { activity in
                selectedSubtaskID = activity.id
                guard !conversationOnly else { return }
                if panelState.trailingSurfaceID != "subtask" { subtaskReturnSurfaceID = panelState.trailingSurfaceID }
                panelState.trailingSurfaceID = "subtask"
            },
            stop: stop,
            isStopping: { stoppingSubtaskIDs.contains($0) },
            error: { subtaskErrors[$0] },
            runInBackground: runInBackground,
            isMovingToBackground: { backgroundingSubtaskIDs.contains($0) },
            state: HarnessActivityControlState(stopping: stoppingSubtaskIDs, movingToBackground: backgroundingSubtaskIDs,
                                               errors: subtaskErrors)
        )
    }

    static func runningSubtasks(_ ids: Set<String>, in transcript: TranscriptTurns) -> [String: Bool] {
        guard !ids.isEmpty else { return [:] }
        var running: [String: Bool] = [:]
        for entry in transcript.railEntries {
            if case let .activity(activity, .running) = entry.content, ids.contains(activity.id) {
                running[activity.id] = activity.isBackground == true
            }
        }
        return running
    }

    private func settleSubtaskControls(before: [String: Bool], running: [String: Bool]) {
        let stopping = stoppingSubtaskIDs.filter { running[$0] != nil }
        if stopping != stoppingSubtaskIDs { stoppingSubtaskIDs = stopping }
        let moving = backgroundingSubtaskIDs.filter { running[$0] == false }
        if moving != backgroundingSubtaskIDs { backgroundingSubtaskIDs = moving }
        let errors = subtaskErrors.filter { id, _ in
            guard let background = running[id] else { return false }
            return !(background && before[id] == false)
        }
        if errors != subtaskErrors { subtaskErrors = errors }
    }

    private func stopSubtask(_ activity: HarnessActivity) {
        guard !stoppingSubtaskIDs.contains(activity.id), !backgroundingSubtaskIDs.contains(activity.id),
              let stop = conversationActions.stopSubtask else { return }
        stoppingSubtaskIDs.insert(activity.id)
        subtaskErrors.removeValue(forKey: activity.id)
        Task {
            do { try await stop(activity) }
            catch {
                stoppingSubtaskIDs.remove(activity.id)
                subtaskErrors[activity.id] = error.localizedDescription
            }
        }
    }

    private func backgroundSubtask(_ activity: HarnessActivity) {
        guard !backgroundingSubtaskIDs.contains(activity.id), !stoppingSubtaskIDs.contains(activity.id),
              activity.subtask?.toolUseID?.isEmpty == false,
              let runInBackground = conversationActions.backgroundSubtask else { return }
        backgroundingSubtaskIDs.insert(activity.id)
        subtaskErrors.removeValue(forKey: activity.id)
        Task {
            do { try await runInBackground(activity) }
            catch {
                backgroundingSubtaskIDs.remove(activity.id)
                subtaskErrors[activity.id] = error.localizedDescription
            }
        }
    }

    private func clearSubtask() {
        selectedSubtaskID = nil
        stoppingSubtaskIDs.removeAll()
        backgroundingSubtaskIDs.removeAll()
        subtaskErrors.removeAll()
        subtaskReturnSurfaceID = nil
        if panelState.trailingSurfaceID == "subtask" { panelState.trailingSurfaceID = nil }
    }

    private func returnFromSubtask() {
        let returnID = subtaskReturnSurfaceID.flatMap {
            panelState.trailingTabs.contains($0) || $0 == TaskSurfaceNavigationProjection.launcherID ? $0 : nil
        }
        subtaskReturnSurfaceID = nil
        guard panelState.trailingSurfaceID == "subtask" else { return }
        panelState.trailingSurfaceID = returnID
    }

    private func subtaskPane(_ activity: HarnessActivity,
        reader: @escaping @MainActor @Sendable (HarnessActivity) async throws -> HarnessSubtaskTranscript
    ) -> some View {
        HarnessSubtaskPane(activity: activity, session: session,
            readingPosition: workspaceState.subtaskReading(for:
                "\(session.providerSessionID ?? "")|\(session.connection?.homePath ?? "native")|\(activity.id)"),
            actions: conversationActions.readOnlyChild,
            load: { try await reader(activity) },
            onClose: {
                selectedSubtaskID = nil
                if !conversationOnly { returnFromSubtask() }
            })
            .id(activity.id)
    }

    @ViewBuilder
    private func auxiliarySurface(_ surface: TaskSurface) -> some View {
        switch surface {
        case .chat:
            EmptyView()
        case .diff:
            DiffPane(
                workspaceURL: session.workspaceURL,
                additionalRootURLs: session.additionalRootURLs,
                review: $workspaceState.review,
                codexChanges: codexChanges(in: readCodexState()),
                lastTurn: presentationPolicy.usesCodexTimeline ? .offered(codexLastTurn) : transcriptLastTurn,
                comments: Binding(get: { composerDraft.diffComments }, set: { composerDraft.diffComments = $0 }),
                fileRewind: conversationActions.fileRewind,
                onClose: { closeSidePanelTab(TaskSurface.diff.rawValue) }
            )
            .environment(\.diffCommentEdits, DiffCommentEdits(read: { composerDraft.commentEdit(of: $0) },
                                                              keep: { composerDraft.keepCommentEdit($0, of: $1) }))
            .id(session.id)
        case .terminal:
            terminalPane(inSidePanel: false)
        case .browser:
            EmptyView()
        }
    }

    @ViewBuilder
    private func terminalPane(inSidePanel: Bool) -> some View {
        let _ = workspaceState.terminalRevision
        let shell = workspaceState.terminal(in: session.workspaceURL, launch: terminalShellLaunch, taskID: session.id)
        TerminalPane(
            session: shell,
            tabs: TerminalTabsContext(workspace: workspaceState, folder: session.workspaceURL,
                                      launch: terminalShellLaunch, taskID: session.id),
            handoff: workspaceState.terminalHandoff,
            startsAutomatically: workspaceState.terminalStartRequested,
            folder: TerminalFolderContext(folders: [session.workspaceURL] + session.additionalRootURLs, restart: {
                workspaceState.restartTerminal(in: session.workspaceURL, launch: terminalShellLaunch, taskID: session.id)
            }),
            onAttachSelection: { selection, title in
                TerminalSelectionText.attach(selection, from: title, to: composerDraft)
                workspaceState.keyboardFocus.move(to: .chat)
            },
            onHandoffDone: { workspaceState.finishTerminalHandoff($0) },
            isInSidePanel: inSidePanel,
            onClose: closeTerminal
        )
        .id(ObjectIdentifier(shell))
    }

    @ViewBuilder
    private func browserTabPane(_ key: UUID) -> some View {
        if workspaceState.isBrowserPoppedOut, workspaceState.browserClient != nil {
            BrowserPoppedOutPlaceholder(
                session: session.id, workspace: workspaceState, workspaceURL: session.workspaceURL,
                onClose: { closeSidePanelTab(TaskSurfaceNavigationProjection.browserTabID(key)) })
        } else if let client = workspaceState.browserClient {
            BrowserHostPane(
                session: session.id, key: key, workspace: workspaceState, client: client,
                workspaceURL: session.workspaceURL,
                onNewTab: openNewBrowserTab,
                onCloseTab: { closeSidePanelTab(TaskSurfaceNavigationProjection.browserTabID($0)) },
                onShowTab: { showSidePanelTab(TaskSurfaceNavigationProjection.browserTabID($0)) },
                onPickElement: { composerDraft.browserComments.append($0) },
                onPopOut: { [session, workspaceState, composerDraft] style in
                    BrowserPopOutWindows.shared.popOut(
                        BrowserPopOutRequest(session: session.id, workspace: workspaceState, client: client,
                                             workspaceURL: session.workspaceURL, title: session.title,
                                             onPickElement: { composerDraft.browserComments.append($0) }),
                        style: style, from: NSApp.keyWindow)
                }
            )
            .id(session.id)
        } else {
            BrowserPane(
                workspaceURL: session.workspaceURL,
                model: workspaceState.browserTabs.preview(for: key),
                onClose: { closeSidePanelTab(TaskSurfaceNavigationProjection.browserTabID(key)) }
            )
            .id(key)
        }
    }

    private func openSurface(_ surface: TaskSurface) {
        if surface == .terminal {
            panelState = TaskSurfaceNavigationProjection.showingTerminal(
                in: panelState, at: TerminalLocation(rawValue: terminalLocation) ?? .bottom)
        }
        else if surface == .browser { return showBrowserTab(nil) }
        else { panelState.trailingSurfaceID = surface.rawValue }
        workspaceState.keyboardFocus.move(to: .destination(for: surface, panels: panelState))
    }

    private func showBrowserTab(_ key: UUID?) {
        let id = key.map(TaskSurfaceNavigationProjection.browserTabID).flatMap { panelState.trailingTabs.contains($0) ? $0 : nil }
            ?? TaskSurfaceNavigationProjection.latestBrowserTab(in: panelState)
        if let id { showSidePanelTab(id) } else { openNewBrowserTab() }
    }

    private func openNewBrowserTab() {
        guard workspaceState.openBrowserTab() != nil else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    private func openLauncherPage(_ address: String) {
        guard let url = URL(string: address), workspaceState.openBrowserPage(url) else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    private func openInTaskBrowser(_ url: URL) {
        guard workspaceState.openBrowserPage(url) else {
            NSWorkspace.shared.open(url)
            return
        }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    private var codeBlockRun: TranscriptTerminalRun {
        guard !conversationOnly else { return TranscriptTerminalRun() }
        let run: @MainActor (String) -> Void = { command in runInTerminal(command) }
        return TranscriptTerminalRun(run: run)
    }

    private func runInTerminal(_ command: String) {
        workspaceState.handOffToTerminal(command, in: session.workspaceURL, launch: terminalShellLaunch,
                                         taskID: session.id)
        openSurface(.terminal)
    }

    private var sidePanelNavigation: WorkSurfaceNavigation {
        let filePaths = workspaceState.openFilePaths
        let tasks = sidePanelTasks
        var openInWindowTab: (@MainActor @Sendable () -> Void)?
        if canOpenActiveSidePanelInWindowTab {
            openInWindowTab = { openActiveSidePanelInWindowTab() }
        }
        return WorkSurfaceNavigation(
            tabs: panelState.trailingTabs.compactMap { id in
                if let taskID = TaskSurfaceNavigationProjection.taskID(inTab: id) {
                    return tasks?.record(taskID).map { TaskSidePanelTabs.taskTab($0) }
                }
                return TaskSidePanelTabs.tab(id, filePaths: filePaths,
                                             browserTabs: workspaceState.browserTabs,
                                             simulator: simulatorTabs)
            },
            activeID: panelState.trailingSurfaceID,
            choices: sidePanelChoices,
            taskChoices: { tasks?.choiceTabs(limit: SidePanelLauncherList.menuCount) ?? [] },
            select: { id in showSidePanelTab(id) },
            open: { id in openSidePanel(id) },
            closeTab: { id in closeSidePanelTab(id) },
            closeTabs: { ids in closeSidePanelTabs(ids) },
            closePanel: closeTrailingSurface,
            openInWindowTab: openInWindowTab,
            browserMenu: .make(for: workspaceState),
            owner: session.id
        )
    }

    private var canOpenActiveSidePanelInWindowTab: Bool {
        guard openWindowItemInNewTab != nil, let activeID = panelState.trailingSurfaceID else { return false }
        if TaskSurfaceNavigationProjection.taskID(inTab: activeID) != nil { return true }
        if activeID == "sideChat", workspaceState.sideChatSessionID != nil { return true }
        return false
    }

    private func openActiveSidePanelInWindowTab() {
        guard let activeID = panelState.trailingSurfaceID, let openWindowItemInNewTab else { return }
        if let taskID = TaskSurfaceNavigationProjection.taskID(inTab: activeID) {
            closeSidePanelTab(activeID)
            openWindowItemInNewTab.open(.session(taskID))
            return
        }
        if activeID == "sideChat", let sideChatID = workspaceState.sideChatSessionID {
            closeSidePanelTab(activeID)
            openWindowItemInNewTab.open(.session(sideChatID))
        }
    }

    private var sidePanelChoices: [WorkSurfaceTab] {
        var offersReview = workspaceState.hasRepository
        if offersReview == false {
            let lastTurn = presentationPolicy.usesCodexTimeline ? .offered(codexLastTurn) : transcriptLastTurn
            if lastTurn.diff != nil { offersReview = true }
        }
        return TaskSidePanelTabs.choices(canOpenSideChat: onOpenSideChat != nil, offersReview: offersReview,
                                         offersSimulator: offersSimulator)
    }

    private var offersSimulator: Bool {
        simulatorPanel != nil && simulatorSwitch && SimulatorPreference.isOffered
    }

    private var simulatorTabs: ((UUID) -> WorkSurfaceTab)? {
        offersSimulator ? { key in simulatorTab(key) } : nil
    }

    private func simulatorTab(_ key: UUID) -> WorkSurfaceTab {
        TaskSidePanelTabs.simulatorTab(key, device: workspaceState.simulators[key].flatMap { simulatorPanel?.center.device($0) })
    }

    private func showSidePanelTab(_ id: String) {
        panelState = TaskSurfaceNavigationProjection.showing(id, in: panelState)
        workspaceState.keyboardFocus.move(to: .visibleContent(in: panelState))
    }

    private func openSidePanel(_ id: String) {
        switch id {
        case "files", TaskSurfaceNavigationProjection.launcherID:
            showSidePanelTab(id)
        case TaskSurfaceNavigationProjection.simulatorChoiceID:
            showSidePanelTab(TaskSurfaceNavigationProjection.simulatorTabID(UUID()))
        case "sideChat":
            onOpenSideChat?()
        case TaskSurfaceNavigationProjection.browserChoiceID:
            openNewBrowserTab()
        case TaskSurface.terminal.rawValue:
            if panelState.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                panelState = TaskSurfaceNavigationProjection.closingTrailingTab(
                    TaskSurfaceNavigationProjection.launcherID, in: panelState)
            }
            openSurface(.terminal)
        default:
            if TaskSurfaceNavigationProjection.taskID(inTab: id) != nil { showSidePanelTab(id) }
            else if let surface = TaskSurface(rawValue: id) { openSurface(surface) }
        }
    }

    private func closeSidePanelTab(_ id: String) {
        closeSidePanelTabs([id])
    }

    private func closeSidePanelTabs(_ ids: [String]) {
        workspaceState.closeSidePanelTabs(ids)
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .visibleContent(in: workspaceState.panels))
    }

    private func closeTrailingSurface() {
        panelState.trailingSurfaceID = nil
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .destination(for: .browser, panels: panelState))
    }

    private func closeTerminal() {
        panelState = TaskSurfaceNavigationProjection.hidingTerminal(panelState)
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .destination(for: .terminal, panels: panelState))
    }

    private var canStartCodexTurn: Bool {
        session.status != .running && session.status != .waitingForApproval
            && readCodexState()?.activeTurnID == nil
            && composerDraft.editState == nil && codexQueue.isEmpty
    }

    private func codexChanges(in codexTaskState: CodexTaskState?) -> [CodexChangeHandoff] {
        guard presentationPolicy.usesCodexTimeline, let codexTaskState else { return [] }
        return CodexWorkSurfaceProjection.changes(
            from: codexTaskState,
            workspaceURL: session.workspaceURL
        )
    }

    private var codexLastTurn: CodexLastTurnDiff? {
        guard let codexTaskState = readCodexState() else { return nil }
        return CodexWorkSurfaceProjection.lastTurnDiff(from: codexTaskState, workspaceURL: session.workspaceURL)
    }

    private var transcriptLastTurn: ReviewLastTurn {
        ReviewLastTurn.transcript(entries, harness: session.harness,
                                  isRunning: session.status == .running || session.status == .waitingForApproval,
                                  workspaceURL: session.workspaceURL)
    }

    private var presentationPolicy: HarnessPresentationPolicy {
        HarnessPresentationPolicy(harness: session.harness)
    }
}


struct TaskConversationView: View {
    let harness: HarnessKind
    let workspaceURL: URL
    let transcript: TranscriptTurns
    var sessionStatus: SessionStatus = .ready
    var latestTurnIsComplete = false
    var latestTurnWasCutOff = false
    var codexTaskState: CodexTaskState? = nil
    var codexHistorySelection: CodexHistorySearchSelection? = nil
    var providerSessionID: String? = nil
    var transcriptReading: TranscriptReadingPosition? = nil
    var codexReading: TranscriptReadingPosition? = nil
    var actions = ConversationActions()
    var turnWindowCount = ConversationTurnWindow.initialTurnCount
    var isReadingSavedConversation = false
    var renderState: ConversationRenderState? = nil
    var placement: ConversationPlacement = .task
    var sessionChain: TaskSessionChain? = nil

    var body: some View {
        if HarnessPresentationPolicy(harness: harness).usesCodexTimeline {
            let codexThread = codexTaskState?.thread?.turns.isEmpty == false ? codexTaskState : nil
            ConversationTimeline(
                source: codexThread.map {
                    .codex($0, workspaceURL: workspaceURL, historySelection: codexHistorySelection)
                } ?? .transcript(
                    transcript, harness: harness, status: sessionStatus,
                    latestTurnIsComplete: latestTurnIsComplete, latestTurnWasCutOff: latestTurnWasCutOff
                ),
                placement: placement,
                snapshotThreadID: providerSessionID,
                readingPosition: codexReading,
                earlierReadingPosition: transcriptReading,
                actions: actions,
                turnWindowCount: turnWindowCount,
                isLoading: isReadingSavedConversation,
                renderState: renderState,
                interleaved: codexThread == nil ? nil : ChainedConversationTurns.others(
                    of: transcript, chain: sessionChain, codex: codexThread),
                ownTurns: ownTurns
            )
        } else {
            TranscriptConversationView(
                harness: harness,
                transcript: transcript,
                latestTurnIsComplete: latestTurnIsComplete,
                sessionStatus: sessionStatus,
                readingPosition: transcriptReading,
                actions: actions,
                placement: placement,
                turnWindowCount: turnWindowCount,
                isLoading: isReadingSavedConversation,
                renderState: renderState,
                ownTurns: ownTurns
            )
        }
    }

    var ownTurns: HarnessSwitchOwnTurns {
        HarnessSwitchOwnTurns(chain: sessionChain, harness: harness, providerSessionID: providerSessionID,
                              thread: codexTaskState?.thread)
    }
}

extension TaskConversationView {
    init(
        harness: HarnessKind, workspaceURL: URL, entries: [TranscriptEntry], sessionStatus: SessionStatus = .ready,
        latestTurnIsComplete: Bool = false, codexTaskState: CodexTaskState? = nil,
        codexHistorySelection: CodexHistorySearchSelection? = nil, providerSessionID: String? = nil,
        transcriptReading: TranscriptReadingPosition? = nil, codexReading: TranscriptReadingPosition? = nil,
        actions: ConversationActions = ConversationActions(),
        turnWindowCount: Int = ConversationTurnWindow.initialTurnCount, isReadingSavedConversation: Bool = false,
        renderState: ConversationRenderState? = nil
    ) {
        self.init(
            harness: harness, workspaceURL: workspaceURL, transcript: TranscriptTurns(entries),
            sessionStatus: sessionStatus, latestTurnIsComplete: latestTurnIsComplete, codexTaskState: codexTaskState,
            codexHistorySelection: codexHistorySelection, providerSessionID: providerSessionID,
            transcriptReading: transcriptReading, codexReading: codexReading, actions: actions,
            turnWindowCount: turnWindowCount, isReadingSavedConversation: isReadingSavedConversation,
            renderState: renderState)
    }
}

struct TaskTranscriptReader {
    let read: @MainActor () -> TranscriptTurns
}

extension TaskTranscriptReader {
    init(_ entries: [TranscriptEntry]) {
        let transcript = TranscriptTurns(entries)
        read = { transcript }
    }
}

struct TaskCodexStateReader: ExpressibleByNilLiteral {
    let read: @MainActor () -> CodexTaskState?
    let readRail: @MainActor () -> CodexTaskState?

    init(read: @escaping @MainActor () -> CodexTaskState?, readRail: @escaping @MainActor () -> CodexTaskState?) {
        self.read = read
        self.readRail = readRail
    }

    init(_ state: CodexTaskState?) {
        read = { state }
        readRail = { state }
    }

    init(nilLiteral: ()) {
        self.init(nil)
    }
}

struct TaskTranscriptView<Content: View>: View {
    let transcript: TaskTranscriptReader
    let content: (TranscriptTurns) -> Content

    init(_ transcript: TaskTranscriptReader, @ViewBuilder content: @escaping (TranscriptTurns) -> Content) {
        self.transcript = transcript
        self.content = content
    }

    var body: some View {
        TaskObservationScope { content(transcript.read()) }
    }
}

struct ConversationTopEdgeFade: View {
    var body: some View {
        LinearGradient(colors: [ParityTheme.canvas, ParityTheme.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: ParitySpace.s16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
