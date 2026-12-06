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
    /// The Simulator tab's devices and screens; nil where the panel offers none.
    @Environment(\.simulatorPanel) private var simulatorPanel
    /// Settings › General › Simulator: off, the panel offers no Simulator tab and closes the one it has.
    @AppStorage(SimulatorPreference.key) private var simulatorSwitch = true
    /// Settings › General › "Steer Antigravity turns": the composer offers Steer on an Antigravity task while it is on.
    @AppStorage(AntigravityLiveSteer.preferenceKey) private var antigravitySteerSwitch = false
    /// The header the task's area draws (the title bar, or a split pane's header), which the raised rail
    /// leaves uncovered.
    @Environment(\.taskAreaHeader) private var areaHeader
    var conversationOnly = false
    var sideChat: AnyView? = nil
    var onOpenSideChat: (() -> Void)? = nil
    /// Other tasks' conversations as side-panel tabs; nil where the panel shows none (a side chat, a
    /// conversation shown in another task's panel).
    var sidePanelTasks: SidePanelTaskServices? = nil
    let session: SessionRecord
    let composerDraft: TaskComposerDraft
    @Bindable var workspaceState: TaskWorkspaceState
    @Binding var panelState: TaskSurfaceNavigationProjection.PanelState
    var focusedSurface: FocusState<TaskSurface?>.Binding
    /// The task's transcript, which the conversation, the composer, its line of background tasks and
    /// the rail each read in a view of their own (`TaskTranscriptView`): a publication updates those, and
    /// not this view and the views around them.
    let transcript: TaskTranscriptReader
    /// The task's saved conversation is being read from the provider's own history.
    var isReadingSavedConversation = false
    let errorMessage: String?
    /// The task's Codex state, which the conversation, the composer, the status panel and the rail each
    /// read in a view of their own (`readCodexState()`), as they read the transcript.
    let codexTaskState: TaskCodexStateReader
    let codexHistorySelection: CodexHistorySearchSelection?
    let codexQueue: [CodexQueuedSubmission]
    var isCodexQueuePaused = false
    let codexCapabilities: CodexCapabilityState
    let providerCapabilities: ProviderCapabilityState?
    let providerUsage: HarnessProtocolUsage?
    /// A Codex task's token usage read back after a restart (the index, then the rollout), shown
    /// until its thread reports its own.
    var restoredCodexTokenUsage: CodexThreadTokenUsage? = nil
    let isProviderAttached: Bool
    /// Codex's own settings, which the error under an empty Codex conversation opens. The
    /// conversation's `showHarnessSettings` opens the provider settings.
    let onShowCodexCapabilities: () -> Void
    /// What the conversation and the composer can ask of the app, as the window built them.
    let conversationActions: ConversationActions
    let composerActions: ComposerActions
    @State private var editingDraft: CodexComposerDraft?
    @State private var editingDraftID = UUID()
    @State private var selectedSubtaskID: String?
    /// The side-panel surface shown before a subtask opened over it, or nil when the panel was hidden.
    @State private var subtaskReturnSurfaceID: String?
    @State private var stoppingSubtaskIDs: Set<String> = []
    @State private var subtaskErrors: [String: String] = [:]
    /// Codex background terminals asked to stop, until the rail no longer lists them.
    @State private var stoppingTerminalIDs: Set<String> = []

    /// The transcript's entries, for what this view reads of them while a panel shows them: reading them
    /// here updates this view for every publication.
    private var entries: [TranscriptEntry] { transcript.read().entries }

    /// The task's Codex state as it is now. The view whose body calls this is updated for every state
    /// the App Server publishes, so it is called in the views that draw what it reads, not in this view.
    private func readCodexState() -> CodexTaskState? { codexTaskState.read() }

    /// The Codex thread's newest turn usage, else what was read back for it.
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
            // A task shown again in the views the window kept (`TaskSurfaceHost`) starts as it does in new
            // ones: a draft brought back into the composer is not brought back over what was typed since,
            // and a subtask the side panel showed closes.
            editingDraft = nil
            selectedSubtaskID = nil
            subtaskReturnSurfaceID = nil
            stoppingSubtaskIDs = []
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
                                                                  limit: SidePanelLauncher.pageCount)
                            },
                            tasks: { [sidePanelTasks] in sidePanelTasks?.choiceTabs() ?? [] },
                            onOpen: openSidePanel,
                            onOpenPage: openLauncherPage,
                            onRemovePage: { workspaceState.browserTabs.removeVisited($0) },
                            onClose: { closeSidePanelTab(TaskSurfaceNavigationProjection.launcherID) })
                    } else if let id = panelState.trailingSurfaceID,
                              let taskID = TaskSurfaceNavigationProjection.taskID(inTab: id) {
                        // A tab whose task was archived or deleted closes.
                        if let sidePanelTasks, let record = sidePanelTasks.record(taskID) {
                            sidePanelTasks.tab(record) { closeSidePanelTab(id) }
                        } else {
                            Color.clear.onAppear { closeSidePanelTab(id) }
                        }
                    } else if let key = TaskSurfaceNavigationProjection.browserKey(inTab: panelState.trailingSurfaceID) {
                        browserTabPane(key)
                    } else if let tab = workspaceState.shownFileTab {
                        TaskFilesPane(workspaceURL: session.workspaceURL, workspace: workspaceState, tab: tab,
                                      onClose: { closeSidePanelTab(tab.id) }, openInBrowser: openInTaskBrowser)
                    } else if let id = panelState.trailingSurfaceID,
                              let key = TaskSurfaceNavigationProjection.simulatorKey(inTab: id) {
                        if offersSimulator, let simulatorPanel {
                            SimulatorPane(task: session.id, tab: key, workspaceURL: session.workspaceURL,
                                          services: simulatorPanel, attached: workspaceState.simulators[key],
                                          onClose: { closeSidePanelTab(id) })
                                // Each tab its own view, so one tab's state does not carry over to another's.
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
                SessionRailRaisedLayer(onDismiss: railServices.window.dismissRaised) { railHost(isRaised: true) }
                    .padding(.top, areaHeader?.height ?? 0)
            }
        }
        // Settings › General › Simulator turned off closes the Simulator tabs, also those a task kept while it was on.
        .onChange(of: offersSimulator, initial: true) { _, offers in
            let ids = panelState.trailingTabs.filter { TaskSurfaceNavigationProjection.simulatorKey(inTab: $0) != nil }
            guard !offers, simulatorPanel != nil, !ids.isEmpty else { return }
            panelState = TaskSurfaceNavigationProjection.closingTrailingTabs(ids, in: panelState)
        }
        // The terminal goes where Settings now put it.
        .onChange(of: terminalLocation, initial: true) { _, raw in
            let moved = TaskSurfaceNavigationProjection.relocatingTerminal(
                panelState, to: TerminalLocation(rawValue: raw) ?? .bottom)
            if moved != panelState { panelState = moved }
        }
        // Whether Review is offered is read again each time the side panel shows.
        .task(id: panelState.trailingSurfaceID != nil) {
            guard panelState.trailingSurfaceID != nil else { return }
            guard let found = try? await GitDiffService().repositories(
                containing: [session.workspaceURL] + session.additionalRootURLs) else { return }
            workspaceState.hasRepository = !found.isEmpty
        }
#if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: BrowserHostQAFixture.openBrowserPanel)) { note in
            // The browser tab of the key given, as the person picks it in the side panel; else the latest.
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
                    diagnosticID: session.id.uuidString,
                    renderState: workspaceState.conversationRender
                )
                // A subtask asked to stop is stopping until it no longer runs. What is watched is the set of
                // those that stopped, empty almost always, not the whole transcript: two publications in one
                // frame would run the action twice in that frame.
                .onChange(of: Self.stoppedSubtasks(stoppingSubtaskIDs, in: transcript)) { _, stopped in
                    let remaining = stoppingSubtaskIDs.subtracting(stopped)
                    if remaining != stoppingSubtaskIDs { stoppingSubtaskIDs = remaining }
                }
            }
            .environment(\.transcriptWorkspaceURL, session.workspaceURL)
            .environment(\.conversationFind, workspaceState.conversationFind)
            // A web link opens in the task's browser; a file and the rest go where the window sends them.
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
            // Text scrolled up to the header fades out under it rather than being cut through a line of
            // letters at the header's edge. At rest it covers the conversation's top margin only.
            .overlay(alignment: .top) {
                if !conversationOnly { ConversationTopEdgeFade() }
            }
            .overlay(alignment: .topTrailing) {
                ConversationFindBar(find: workspaceState.conversationFind)
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                    // It and what sits under the conversation keep clear of a panel floating over its edge.
                    .clearOfFloatingPanel()
            }

            // The transcript is read only when there is an error to place.
            if let errorMessage, let notice = TaskErrorNotice.message(
                errorMessage, harness: session.harness, entries: entries, codexTaskState: readCodexState()) {
                TranscriptErrorCard(
                    harness: session.harness, message: notice, recoverable: true,
                    onShowHarnessSettings: session.harness == .codex
                        ? onShowCodexCapabilities : conversationActions.showHarnessSettings,
                    providerNotices: conversationActions.providerNotices
                )
                // The composer's column, so the reason sits over the message it kept.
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

            // A retry shows on the running turn's status line (D6); this line keeps the limit warning.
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

            // The task's background agents and tasks while they run, on the composer rail — but for what
            // the session rail on screen lists in its Agents and Background tasks cards.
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
                    // What its permission control reads: the requests that wait.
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
                    // The composer shows the queue where its harness has one.
                    codexQueue: codexQueue,
                    isCodexQueuePaused: isCodexQueuePaused,
                    mentionRoots: [session.workspaceURL] + session.additionalRootURLs,
                    codexHasThread: session.providerSessionID != nil,
                    codexTokenUsage: shownCodexTokenUsage,
                    canOpenSideChat: onOpenSideChat != nil,
                    workspaceURL: session.workspaceURL,
                    actions: promptActions
                )
                // Drawn again when what it shows changed, not for every fragment the conversation streams.
                .equatable()
                .clearOfFloatingPanel()
            }
            .accessibilitySortPriority(ParityAccessibility.composer)
            // The status tray tucks under the composer's top edge.
            .zIndex(1)
        }
    }

    /// The conversation's actions with what this view owns: restoring a request into the
    /// composer, the subtask controls, running a command in the task's terminal, and when the task
    /// may retry a turn or Codex implement its plan.
    private var chatActions: ConversationActions {
        var actions = conversationActions
        actions.restoreDraft = { restoreDraft($0) }
        actions.subtaskControls = activityActions
        actions.answersFromComposer = composerActions.answerApproval != nil
        // A conversation shown without its task's panels (a side chat) has no terminal to hand to.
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

    /// The composer's actions; sending lets go of a restored draft, and editing a queued message
    /// brings it back into the composer.
    private var promptActions: ComposerActions {
        var actions = composerActions
        let send = composerActions.send
        actions.send = { input in
            editingDraft = nil
            send(input)
        }
        actions.submitCodex = composerActions.submitCodex.map { submit in
            { draft, action in
                editingDraft = nil
                submit(draft, action)
            }
        }
        actions.submitFollowUp = composerActions.submitFollowUp.map { submit in
            { input, action in
                editingDraft = nil
                submit(input, action)
            }
        }
        actions.editQueued = composerActions.editQueued.map { edit in
            { itemID in
                // The model has already moved it into the draft; this focuses the composer.
                let draft = edit(itemID)
                if let draft { restoreDraft(draft) }
                return draft
            }
        }
        return actions
    }

    /// The Codex app's status panel, attached above the composer.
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

    // MARK: - Session rail

    /// The session rail on screen lists these in its card, so the composer's line does not.
    private func railLists(_ card: SessionRailCardKind) -> Bool {
        guard !conversationOnly, let railServices else { return false }
        return railServices.window.isOnScreen(session.id)
            && !railServices.preferences.preferences.isHidden(card)
    }

    /// "Steer Antigravity turns" on a copy that offers it.
    private var antigravitySteers: Bool { antigravitySteerSwitch && AntigravityLiveSteer.isSupported }

    /// The composer's options for this task, read the same way the composer reads them, for the
    /// rail's Settings, Context and Connectors cards.
    private func railOptions(_ transcript: TranscriptTurns, codexTaskState: CodexTaskState?) -> ComposerSessionOptions {
        ComposerSessionOptionsProjection.make(
            harness: session.harness, session: session, codexCapabilities: codexCapabilities,
            providerCapabilities: providerCapabilities, providerUsage: providerUsage,
            codexTokenUsage: shownCodexTokenUsage(in: codexTaskState),
            entries: transcript.railEntries, isAttached: isProviderAttached, antigravitySteers: antigravitySteers)
    }

    /// The rail, which reads the transcript in a view of its own (`TaskTranscriptView`).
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
            chooseAccount: railServices?.chooseAccount,
            compact: .make(options: options, actions: promptActions, isRunning: isRunning,
                           isAttached: isProviderAttached),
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
            pullRequest: railPullRequestActions)
    }

    // MARK: Agents and background work in the rail

    /// The Agents card's controls: a row opens the agent's conversation beside the task (a Claude Code
    /// subagent in its subtask panel), or goes to a child task; its requests answer as the
    /// conversation's do.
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

    /// Codex's background terminals: a row opens its output beside the task, and stops it.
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
                         workspaceURL: session.workspaceURL, actions: conversationActions.answeringRequestsOnly,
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

    /// What a Codex command item printed, as the thread holds it.
    private func codexCommandOutput(_ itemID: String) -> String? {
        for turn in (readCodexState()?.thread?.turns ?? []).reversed() {
            for item in turn.items where item.id == itemID {
                if case let .commandExecution(command) = item.content { return command.aggregatedOutput }
            }
        }
        return nil
    }

    /// The Changes card's pull request controls, through the app's `PullRequestDetailCenter`.
    private var railPullRequestActions: SessionRailPullRequestActions? {
        guard let details = railServices?.details else { return nil }
        let id = session.id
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

    /// "Fix CI" puts its request in the composer for the person to send; what they had typed stays,
    /// with the request after it.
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
        return HarnessActivityActions(
            open: { activity in
                selectedSubtaskID = activity.id
                guard !conversationOnly else { return }
                if panelState.trailingSurfaceID != "subtask" { subtaskReturnSurfaceID = panelState.trailingSurfaceID }
                panelState.trailingSurfaceID = "subtask"
            },
            stop: stop,
            isStopping: { stoppingSubtaskIDs.contains($0) },
            error: { subtaskErrors[$0] }
        )
    }

    /// The subtasks of `stopping`, those asked to stop, that the transcript no longer shows running.
    static func stoppedSubtasks(_ stopping: Set<String>, in transcript: TranscriptTurns) -> Set<String> {
        guard !stopping.isEmpty else { return [] }
        var stopped = stopping
        for entry in transcript.railEntries {
            if case let .activity(activity, .running) = entry.content { stopped.remove(activity.id) }
        }
        return stopped
    }

    private func stopSubtask(_ activity: HarnessActivity) {
        guard !stoppingSubtaskIDs.contains(activity.id), let stop = conversationActions.stopSubtask else { return }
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

    private func clearSubtask() {
        selectedSubtaskID = nil
        stoppingSubtaskIDs.removeAll()
        subtaskErrors.removeAll()
        subtaskReturnSurfaceID = nil
        if panelState.trailingSurfaceID == "subtask" { panelState.trailingSurfaceID = nil }
    }

    /// Closing a subtask returns the side panel to the tab it covered, or hides the panel again.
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
            // The child conversation is read only: editing or restoring files from it would act on
            // the parent task, so it gets no rewind actions, no subtask controls and answers no
            // request. Limit notices still read the parent's state.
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
                onClose: { closeSidePanelTab(TaskSurface.diff.rawValue) }
            )
            .id(session.id)
        case .terminal:
            terminalPane(inSidePanel: false)
        case .browser:
            // Each browser tab is a side-panel tab of its own (`browserTabPane`).
            EmptyView()
        }
    }

    /// The terminal, below the conversation or as the side panel's Terminal tab (`TerminalLocation`).
    @ViewBuilder
    private func terminalPane(inSidePanel: Bool) -> some View {
        // The task's workspace keeps the tabs: the ones the new-task screen opened go on here.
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

    /// One of the task's browser tabs. Bundles built with CEF show Chromium; a plain `swift run` build
    /// keeps a WebKit preview page per tab.
    @ViewBuilder
    private func browserTabPane(_ key: UUID) -> some View {
        if let client = workspaceState.browserClient {
            BrowserHostPane(
                session: session.id, key: key, workspace: workspaceState, client: client,
                workspaceURL: session.workspaceURL,
                onNewTab: openNewBrowserTab,
                onCloseTab: { closeSidePanelTab(TaskSurfaceNavigationProjection.browserTabID($0)) },
                onShowTab: { showSidePanelTab(TaskSurfaceNavigationProjection.browserTabID($0)) },
                onPickElement: { composerDraft.browserComments.append($0) }
            )
            // The same pane shows the next browser tab, so the page keeps the keyboard.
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

    /// A browser tab of the task: `key`'s, else the one used last, else a new one.
    private func showBrowserTab(_ key: UUID?) {
        let id = key.map(TaskSurfaceNavigationProjection.browserTabID).flatMap { panelState.trailingTabs.contains($0) ? $0 : nil }
            ?? TaskSurfaceNavigationProjection.latestBrowserTab(in: panelState)
        if let id { showSidePanelTab(id) } else { openNewBrowserTab() }
    }

    /// The launcher's and the + menu's Browser, and ⌘T on a page: a new browser tab, as the Codex app's
    /// Browser always opens one, with its address field ready.
    private func openNewBrowserTab() {
        guard workspaceState.openBrowserTab() != nil else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    /// A page of the task the launcher offers, in a new browser tab, as its Browser opens one.
    private func openLauncherPage(_ address: String) {
        guard let url = URL(string: address), workspaceState.openBrowserPage(url) else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    /// A web link from the conversation in a new browser tab of the task, shown, with the panel open. A
    /// task with no room for another tab opens it in the default browser.
    private func openInTaskBrowser(_ url: URL) {
        guard workspaceState.openBrowserPage(url) else {
            NSWorkspace.shared.open(url)
            return
        }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    /// A shell code block in an answer runs in the task's terminal, as the Claude app's code blocks do; a
    /// conversation shown without the task's panels (a side chat) has no terminal to run it in.
    private var codeBlockRun: TranscriptTerminalRun {
        guard !conversationOnly else { return TranscriptTerminalRun() }
        let run: @MainActor (String) -> Void = { command in runInTerminal(command) }
        return TranscriptTerminalRun(run: run)
    }

    /// "Run in terminal" on any harness's command card and on a code block: the task's terminal opens and
    /// runs it at a tab's prompt.
    private func runInTerminal(_ command: String) {
        workspaceState.handOffToTerminal(command, in: session.workspaceURL, launch: terminalShellLaunch,
                                         taskID: session.id)
        openSurface(.terminal)
    }

    private var sidePanelNavigation: WorkSurfaceNavigation {
        let filePaths = workspaceState.openFilePaths
        let tasks = sidePanelTasks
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
            taskChoices: { tasks?.choiceTabs(limit: SidePanelTaskServices.menuCount) ?? [] },
            select: { id in showSidePanelTab(id) },
            open: { id in openSidePanel(id) },
            closeTab: { id in closeSidePanelTab(id) },
            closeTabs: { ids in closeSidePanelTabs(ids) },
            closePanel: closeTrailingSurface,
            browserMenu: .make(for: workspaceState),
            owner: session.id
        )
    }

    /// The launcher's and the + menu's choices. Review is left out, as the Codex app leaves Changes
    /// out, once no repository was found for the task's folders and no turn reported its changes.
    private var sidePanelChoices: [WorkSurfaceTab] {
        var offersReview = workspaceState.hasRepository
        if offersReview == false {
            let lastTurn = presentationPolicy.usesCodexTimeline ? .offered(codexLastTurn) : transcriptLastTurn
            if lastTurn.diff != nil { offersReview = true }
        }
        return TaskSidePanelTabs.choices(canOpenSideChat: onOpenSideChat != nil, offersReview: offersReview,
                                         offersSimulator: offersSimulator)
    }

    /// The panel offers the Simulator tab: on the Mac, with Settings › General › Simulator on.
    private var offersSimulator: Bool {
        simulatorPanel != nil && simulatorSwitch && SimulatorPreference.isOffered
    }

    /// The Simulator tabs in the strip while the panel offers them.
    private var simulatorTabs: ((UUID) -> WorkSurfaceTab)? {
        offersSimulator ? { key in simulatorTab(key) } : nil
    }

    /// A Simulator tab in the strip, named after the device attached in it.
    private func simulatorTab(_ key: UUID) -> WorkSurfaceTab {
        TaskSidePanelTabs.simulatorTab(key, device: workspaceState.simulators[key].flatMap { simulatorPanel?.center.device($0) })
    }

    /// A tab in the strip only shows its panel; it never starts a side chat or a shell.
    private func showSidePanelTab(_ id: String) {
        panelState = TaskSurfaceNavigationProjection.showing(id, in: panelState)
        workspaceState.keyboardFocus.move(to: .visibleContent(in: panelState))
    }

    private func openSidePanel(_ id: String) {
        switch id {
        case "files", TaskSurfaceNavigationProjection.launcherID:
            showSidePanelTab(id)
        case TaskSurfaceNavigationProjection.simulatorChoiceID:
            // A new Simulator tab each time, as Browser opens a new browser tab, so a task shows several devices.
            showSidePanelTab(TaskSurfaceNavigationProjection.simulatorTabID(UUID()))
        case "sideChat":
            onOpenSideChat?()
        case TaskSurfaceNavigationProjection.browserChoiceID:
            openNewBrowserTab()
        case TaskSurface.terminal.rawValue:
            // The terminal opens below the conversation; a launcher it was chosen from has done its job.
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

    /// Closing a browser tab closes its page; the panel moves to the tab used before, as for any tab.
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

    /// Another harness offers Last turn once its calls report the file changes they made (D8).
    private var transcriptLastTurn: ReviewLastTurn {
        ReviewLastTurn.transcript(entries, harness: session.harness,
                                  isRunning: session.status == .running || session.status == .waitingForApproval,
                                  workspaceURL: session.workspaceURL)
    }

    private var presentationPolicy: HarnessPresentationPolicy {
        HarnessPresentationPolicy(harness: session.harness)
    }
}


/// A task's conversation, drawn by the one conversation renderer (`ConversationTimeline`).
///
/// Every Codex conversation is one `ConversationTimeline` (plan M6, M7). Its source is the thread
/// once the thread has turns, and the task's transcript before that (the sent message, or the
/// detached snapshot). The view stays the same view when the source changes, so following and
/// scrolling go on, and the task reads one bookmark, `codexReading`; the transcript bookmark it kept
/// before is read once and folded into it. Every other harness's conversation (Claude Code in M9,
/// the rest in M10) is the same renderer, in the same look (M12f), reading `transcriptReading`,
/// whose row places the renderer reads as the turns that hold them.
struct TaskConversationView: View {
    let harness: HarnessKind
    let workspaceURL: URL
    /// The task's transcript in its turns (`TranscriptTurns`).
    let transcript: TranscriptTurns
    var sessionStatus: SessionStatus = .ready
    var latestTurnIsComplete = false
    /// Yardlet's last run ended under the latest turn (`SessionCompletionState.interrupted`).
    var latestTurnWasCutOff = false
    var codexTaskState: CodexTaskState? = nil
    var codexHistorySelection: CodexHistorySearchSelection? = nil
    /// The provider's session: for Codex, the thread a detached snapshot was flattened from.
    var providerSessionID: String? = nil
    /// The task's reading positions: the shared transcript's and the Codex timeline's.
    var transcriptReading: TranscriptReadingPosition? = nil
    var codexReading: TranscriptReadingPosition? = nil
    var actions = ConversationActions()
    /// How many of the latest turns the renderer draws at first (D11); a benchmark draws every turn
    /// to measure what the window saves.
    var turnWindowCount = ConversationTurnWindow.initialTurnCount
    /// The task's saved conversation is being read from the provider's own history: until it
    /// arrives, a conversation with nothing to show says it is loading.
    var isReadingSavedConversation = false
    /// The task, for the blank-viewport log (`ConversationBlankViewportLog`).
    var diagnosticID: String? = nil
    /// What the task keeps of its conversation between the times it is shown.
    var renderState: ConversationRenderState? = nil
    var placement: ConversationPlacement = .task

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
                diagnosticID: diagnosticID,
                renderState: renderState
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
                diagnosticID: diagnosticID,
                renderState: renderState
            )
        }
    }
}

extension TaskConversationView {
    /// A conversation drawn from its entries as they are.
    init(
        harness: HarnessKind, workspaceURL: URL, entries: [TranscriptEntry], sessionStatus: SessionStatus = .ready,
        latestTurnIsComplete: Bool = false, codexTaskState: CodexTaskState? = nil,
        codexHistorySelection: CodexHistorySearchSelection? = nil, providerSessionID: String? = nil,
        transcriptReading: TranscriptReadingPosition? = nil, codexReading: TranscriptReadingPosition? = nil,
        actions: ConversationActions = ConversationActions(),
        turnWindowCount: Int = ConversationTurnWindow.initialTurnCount, isReadingSavedConversation: Bool = false,
        diagnosticID: String? = nil, renderState: ConversationRenderState? = nil
    ) {
        self.init(
            harness: harness, workspaceURL: workspaceURL, transcript: TranscriptTurns(entries),
            sessionStatus: sessionStatus, latestTurnIsComplete: latestTurnIsComplete, codexTaskState: codexTaskState,
            codexHistorySelection: codexHistorySelection, providerSessionID: providerSessionID,
            transcriptReading: transcriptReading, codexReading: codexReading, actions: actions,
            turnWindowCount: turnWindowCount, isReadingSavedConversation: isReadingSavedConversation,
            diagnosticID: diagnosticID, renderState: renderState)
    }
}

/// How a task's views read its transcript (`AppModel.transcript(for:)`). Whatever reads it observes the
/// transcript, so the task's views read it in views of their own that draw it (`TaskTranscriptView`): a
/// publication then updates the conversation, the composer and the rail, not the task's views around them.
struct TaskTranscriptReader {
    let read: @MainActor () -> TranscriptTurns
}

extension TaskTranscriptReader {
    /// A transcript as it is.
    init(_ entries: [TranscriptEntry]) {
        let transcript = TranscriptTurns(entries)
        read = { transcript }
    }
}

/// How a task's views read its Codex state (`AppModel.codexPresentationBySessionID`). Whatever reads it
/// is updated for every state the App Server publishes, a few each second while a turn streams, so the
/// task's views read it where they draw it, as they read the transcript (`TaskTranscriptReader`): the
/// conversation, the composer and the status panel, not the task's views around them. The rail reads
/// only its part of the state (`AppModel.codexRailStateBySessionID`), which words streaming into the
/// conversation leave as it is.
struct TaskCodexStateReader: ExpressibleByNilLiteral {
    let read: @MainActor () -> CodexTaskState?
    /// What the rail reads of the state (`CodexRailStates`).
    let readRail: @MainActor () -> CodexTaskState?

    init(read: @escaping @MainActor () -> CodexTaskState?, readRail: @escaping @MainActor () -> CodexTaskState?) {
        self.read = read
        self.readRail = readRail
    }

    /// A state as it is, which the rail reads whole.
    init(_ state: CodexTaskState?) {
        read = { state }
        readRail = { state }
    }

    init(nilLiteral: ()) {
        self.init(nil)
    }
}

/// Reads the task's transcript in a body of its own and draws `content` with it; out of the window, it
/// reads nothing (`TaskObservationScope`).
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

/// The conversation's top edge under the task area's header: the canvas fading into the text below it.
private struct ConversationTopEdgeFade: View {
    var body: some View {
        LinearGradient(colors: [ParityTheme.canvas, ParityTheme.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: ParitySpace.s16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
