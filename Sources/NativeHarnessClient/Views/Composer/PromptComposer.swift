import AppKit
import SwiftUI

struct PromptComposer: View {
    private enum ComposerMenu: Hashable {
        case attachments
        case commands
        case connectors
        case queueOrSteer
    }

    private enum ComposerFocus: Hashable {
        case attachmentsTrigger
        case commandSearch
        case queueOrSteerTrigger
        case queueAction
        case steerAction
    }

    @Bindable var composerDraft: TaskComposerDraft
    let skills: [CodexSkillSummary]
    let modes: [CodexCollaborationPreset]
    let selectedModeID: CodexCollaborationPreset.ID?
    let modelCatalog: CodexModelCatalog
    let providerSession: SessionRecord?
    let isProviderAttached: Bool
    let isRunning: Bool
    let canSteer: Bool
    let prefilledDraft: CodexComposerDraft?
    let prefilledDraftID: UUID?
    let codexQueue: [CodexQueuedSubmission]
    private var personQueue: [CodexQueuedSubmission] {
        codexQueue.filter(\.isListedInComposer)
    }
    let isCodexQueuePaused: Bool
    let mentionRoots: [URL]
    let codexHasThread: Bool
    let codexTokenUsage: CodexThreadTokenUsage?
    let canOpenSideChat: Bool
    let workspaceURL: URL?
    let approvalWait: ApprovalWaitSend?
    let actions: ComposerActions
    private let options: ComposerSessionOptions

    init(
        harness: HarnessKind,
        composerDraft: TaskComposerDraft,
        skills: [CodexSkillSummary] = [],
        modes: [CodexCollaborationPreset] = [],
        selectedModeID: CodexCollaborationPreset.ID? = nil,
        modelCatalog: CodexModelCatalog = CodexModelCatalog(),
        runLocation: CodexRunLocation = .askForApproval,
        providerSession: SessionRecord? = nil,
        providerEntries: [TranscriptEntry] = [],
        providerCapabilities: ProviderCapabilityState? = nil,
        providerUsage: HarnessProtocolUsage? = nil,
        isProviderAttached: Bool = false,
        isRunning: Bool,
        canSteer: Bool = false,
        antigravitySteers: Bool = AntigravityLiveSteer.isEnabled(),
        prefilledDraft: CodexComposerDraft? = nil,
        prefilledDraftID: UUID? = nil,
        codexQueue: [CodexQueuedSubmission] = [],
        isCodexQueuePaused: Bool = false,
        mentionRoots: [URL] = [],
        codexHasThread: Bool = false,
        codexTokenUsage: CodexThreadTokenUsage? = nil,
        canOpenSideChat: Bool = false,
        workspaceURL: URL? = nil,
        approvalWait: ApprovalWaitSend? = nil,
        actions: ComposerActions = ComposerActions()
    ) {
        _composerDraft = Bindable(composerDraft)
        self.skills = skills
        self.modes = modes
        self.selectedModeID = selectedModeID
        self.modelCatalog = modelCatalog
        self.providerSession = providerSession
        self.isProviderAttached = isProviderAttached
        self.isRunning = isRunning
        self.canSteer = canSteer
        self.prefilledDraft = prefilledDraft
        self.prefilledDraftID = prefilledDraftID
        self.codexQueue = codexQueue
        self.isCodexQueuePaused = isCodexQueuePaused
        self.mentionRoots = mentionRoots
        self.codexHasThread = codexHasThread
        self.codexTokenUsage = codexTokenUsage
        self.canOpenSideChat = canOpenSideChat
        self.workspaceURL = workspaceURL
        self.approvalWait = approvalWait
        self.actions = actions
        var codex = CodexCapabilityState()
        codex.modelCatalog = modelCatalog
        codex.modes = modes
        codex.selectedModeID = selectedModeID
        codex.selectedRunLocation = runLocation
        codex.skills = skills
        options = ComposerSessionOptionsProjection.make(
            harness: harness, session: providerSession, codexCapabilities: codex,
            providerCapabilities: providerCapabilities, providerUsage: providerUsage,
            codexTokenUsage: codexTokenUsage, entries: providerEntries, isAttached: isProviderAttached,
            antigravitySteers: antigravitySteers)
    }

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.splitPaneEmphasis) private var paneEmphasis
    @State private var openComposerMenu: ComposerMenu?
    @State private var keyboardOpenedComposerMenu: ComposerMenu?
    @State private var requestedMenuReturn: ComposerMenu?
    @State private var commandSearch = ""
    @State private var isPreparingCommands = false
    @State private var isSelectingCommand = false
    @State private var modelPickerRequest: CodexModelPickerRequest?
    @State private var isWorkspaceGitRepository = false
    @FocusState private var isPromptFocused: Bool
    @FocusState private var focusedComposerControl: ComposerFocus?
    @Environment(\.claudeShellCommands) private var shellCommands
    @Environment(\.composerConnectors) private var yardletConnectors
    @Environment(\.taskAccountMove) private var accountMove
    @Environment(\.botCenter) private var botCenter
    @Environment(\.harnessSwitch) private var harnessSwitch
    @AppStorage(FollowUpMode.preferenceKey) private var followUpModeValue = FollowUpMode.steer.rawValue
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @AppStorage(NextMessageSuggestionPreference.key) private var showsNextMessageSuggestions = true

    private var followUpMode: FollowUpMode {
        accountMove != nil ? .queue : FollowUpMode(rawValue: followUpModeValue) ?? .steer
    }

    private var runningFollowUp: ComposerFollowUpOptions? {
        guard isRunning, !isBashMode, let followUp = options.followUp, canSubmit(followUp.delivery) else { return nil }
        return followUp
    }

    private var alternateSubmit: (() -> Void)? {
        let action = runningFollowUp.flatMap { $0.alternateAction(preferred: followUpMode, canSteer: canSteer) }
        let allows = sendShortcut == .return
        guard action != nil || (!allows && actions.answerApproval != nil) else { return nil }
        return {
            if allows, allowsWaitingApproval() { return }
            submit(action ?? .automatic)
        }
    }

    private func allowsWaitingApproval() -> Bool {
        !composerDraft.attaching.isUnderWay && answersWaitingApproval(allowing: true)
    }

    private func answersWaitingApproval(allowing: Bool) -> Bool {
        guard isRunning, currentDraft.isEmpty, !isBashMode, let answer = actions.answerApproval else { return false }
        return answer(allowing)
    }

    private var connectorList: ComposerConnectorList? {
        ComposerConnectorList.make(options.connectors, connectors: yardletConnectors?.records ?? [],
                                   taskState: yardletConnectors?.taskState ?? { _ in .on },
                                   standInServerNames: yardletConnectors?.standInServerNames ?? [])
    }

    private var compactAction: ComposerContextUsageDetails.Compact? {
        ComposerContextUsageDetails.Compact.make(options: options, actions: actions, isRunning: isRunning,
                                                 isEditing: composerDraft.editState != nil, isAttached: isProviderAttached)
    }

    private var bashModeAvailable: Bool {
        options.bashMode && shellCommands != nil
    }

    private var isBashMode: Bool {
        bashModeAvailable && composerDraft.isBashMode
    }

    private var isShellCommandRunning: Bool {
        bashModeAvailable && shellCommands?.isRunning == true
    }

    private var promptPlaceholder: String {
        if isBashMode { return L10n.string("Enter a shell command") }
        return runningFollowUp?.runningPlaceholder(preferred: followUpMode, keys: sendShortcut) ?? options.placeholder
    }

    private func triggerFocus(for menu: ComposerMenu) -> ComposerFocus {
        switch menu {
        case .attachments: .attachmentsTrigger
        case .commands: .attachmentsTrigger
        case .connectors: .attachmentsTrigger
        case .queueOrSteer: .queueOrSteerTrigger
        }
    }

    private var isInputMenu: Bool {
        openComposerMenu == .attachments || openComposerMenu == .commands || openComposerMenu == .connectors
    }

    private func composerMenuBinding(_ menu: ComposerMenu) -> Binding<Bool> {
        Binding(
            get: { openComposerMenu == menu },
            set: { isPresented in
                if isPresented {
                    openComposerMenu = menu
                } else if openComposerMenu == menu {
                    openComposerMenu = nil
                }
            }
        )
    }

    private var inputMenuBinding: Binding<Bool> {
        Binding(
            get: { isInputMenu },
            set: { shown in
                if !shown, isInputMenu {
                    openComposerMenu = nil
                }
            }
        )
    }

    private func presentComposerMenu(_ menu: ComposerMenu) {
        keyboardOpenedComposerMenu = ParityInteraction.currentEventIsKeyboard ? menu : nil
        focusedComposerControl = nil
        openComposerMenu = menu
    }

    private func dismissComposerMenu() {
        requestedMenuReturn = openComposerMenu
        openComposerMenu = nil
    }

    private func showMenuPage(_ menu: ComposerMenu) {
        requestedMenuReturn = nil
        presentComposerMenu(menu)
    }

    private var plusMenuActions: ComposerPlusMenu.Actions {
        ComposerPlusMenu.Actions(
            addFiles: {
                dismissComposerMenu()
                chooseFiles()
            },
            addFolder: {
                dismissComposerMenu()
                chooseFolders()
            },
            openCommands: options.commands == nil ? nil : {
                commandSearch = ""
                showMenuPage(.commands)
                Task { await prepareCommands() }
            },
            openConnectors: connectorList == nil ? nil : { showMenuPage(.connectors) })
    }

    private var commandsPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            ComposerMenuBackHeader(title: L10n.string("Slash commands")) { showMenuPage(.attachments) }
            TextField(designPrompt: L10n.string("Search commands"), text: $commandSearch)
                .textFieldStyle(.roundedBorder)
                .focused($focusedComposerControl, equals: .commandSearch)
                .onSubmit {
                    if let command = ComposerCommands.matching(providerCommands, query: commandSearch).first {
                        insertCommand(command)
                    }
                }
                .padding(.horizontal, 3)
            ComposerCommandPicker(
                commands: providerCommands, query: commandSearch, isLoading: isPreparingCommands,
                error: options.commands?.error, onSelect: insertCommand
            )
        }
        .padding(5)
        .frame(width: 340)
        .onAppear {
            if keyboardOpenedComposerMenu == .commands { focusedComposerControl = .commandSearch }
        }
        .onMacShortcutExit { dismissComposerMenu() }
    }

    private var showsPausedCodexQueue: Bool {
        options.followUp != nil && isCodexQueuePaused && !codexQueue.isEmpty
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.composer)
#endif
        ComposerEditor(
            draft: composerDraft, placeholder: promptPlaceholder,
            accessibilityHint: isBashMode
                ? L10n.string("Bash mode. Press Escape to return to chat.")
                : runningFollowUp?.returnHint(preferred: followUpMode, keys: sendShortcut)
                    ?? (sendShortcut.sendKeyName.isEmpty ? nil : L10n.format("Press %@ to send", sendShortcut.sendKeyName)),
            metrics: .task(chipsTop: showsPausedCodexQueue ? 6 : 9),
            input: inputPolicy, mentionRoots: mentionRoots, mentionParties: mentionParties, mentionCenter: botCenter,
            commands: editorCommands,
            bashModeAvailable: bashModeAvailable,
            isCommandMenuOpen: openComposerMenu == .commands, isMenuOpen: openComposerMenu != nil,
            showsChips: !composerDraft.diffComments.isEmpty || !composerDraft.browserComments.isEmpty,
            isFocused: $isPromptFocused,
            onSubmit: { if !allowsWaitingApproval() { submit(.automatic) } },
            onAlternateSubmit: alternateSubmit,
            takeSuggestion: takeNextMessageSuggestion,
            suggestion: isBashMode ? nil : composerDraft.shownNextMessageSuggestion(
                isEnabled: showsNextMessageSuggestions, isRunning: isRunning),
            onEscape: {
                if let escape = actions.escape { escape() }
                else if isShellCommandRunning { shellCommands?.stop() }
                else if isRunning, actions.answerApproval?(false) == true { return }
                else if isRunning { actions.interrupt() }
                else if isBashMode { composerDraft.leaveBashMode() }
            },
            onTab: actions.tab,
            onCommandQueryChange: { old, query in
                if options.commands?.preparesWhenListOpens == true, old == nil, query != nil {
                    Task { await prepareCommands() }
                }
            }
        ) {
            if let action = composerDraft.blockedAction, !currentDraft.isEmpty, !isBashMode,
               let limit = actions.planLimit?(action), let sendOnce = actions.sendOnce {
                PlanLimitBanner(limit: limit, switchAccount: actions.switchAccount?(),
                                continueElsewhere: NewDesign.isOn && harnessSwitch != nil ? {
                                    modelPickerRequest = CodexModelPickerRequest(list: .effort)
                                } : nil) {
                    sendOnce(action, limit)
                }
            }
            if NewDesign.isOn, let harnessSwitch {
                HarnessSwitchComposerHeader(services: harnessSwitch)
            }
            if NewDesign.isOn, isRunning, !isBashMode, let approvalWait {
                DesignApprovalWaitHint(hasText: !currentDraft.isEmpty, wait: approvalWait)
                    .equatable()
            }
            if showsPausedCodexQueue {
                ComposerQueuePausedRow(resume: actions.resumeQueue)
            }
            if let followUp = options.followUp, !personQueue.isEmpty {
                VStack(spacing: 4) {
                    ForEach(Array(codexQueue.enumerated()).filter { $0.element.isListedInComposer },
                            id: \.element.id) { index, item in
                        queueChip(item, chip: ComposerQueueChip.make(policy: followUp.policy, queue: codexQueue,
                                                                     at: index, canSend: actions.sendQueuedNow != nil),
                                  at: index)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, showsPausedCodexQueue ? 6 : 8)
            }
        } chips: {
            if !composerDraft.diffComments.isEmpty {
                DiffCommentsChip(comments: composerDraft.diffComments) { composerDraft.diffComments = [] }
            }
            ForEach(composerDraft.browserComments) { comment in
                BrowserCommentChip(comment: comment, onMarkedUp: { composerDraft.replaceCapture(of: comment.id, with: $0) }) {
                    composerDraft.browserComments.removeAll { $0.id == comment.id }
                }
            }
        } footer: {
            composerFooterLayout {
                composerInputControls
                composerActionControls
            }
            .padding(.leading, 10)
            .padding(.trailing, 9)
            .padding(.bottom, 9)
        }
        .shadow(color: .black.opacity(paneEmphasis == .unfocused ? 0 : 0.05), radius: 10, y: 3)
        .conversationColumn()
        .padding(.top, 6)
        .padding(.bottom, 16)
        .task(id: statusRefreshKey) {
            if options.refreshesStatusOnAttach { await actions.refreshProviderStatus() }
        }
        .task(id: options.commands?.readsGitRepository == true ? workspaceURL : nil) {
            guard options.commands?.readsGitRepository == true, let workspaceURL else { return }
            isWorkspaceGitRepository = await Task.detached(priority: .utility) {
                CodexComposerCommands.isInsideGitRepository(workspaceURL)
            }.value
        }
        .onChange(of: inputPolicy.carriesImages, initial: true) { _, _ in
            guard let refusal = inputPolicy.imageRefusal(for: currentDraft) else { return }
            composerDraft.notice = refusal
        }
        .onChange(of: openComposerMenu) { old, new in
            guard let old, new == nil else { return }
            let shouldReturn = !isSelectingCommand
                && (requestedMenuReturn == old || ParityInteraction.currentEventIsKeyboard)
            isSelectingCommand = false
            requestedMenuReturn = nil
            keyboardOpenedComposerMenu = nil
            guard shouldReturn else { return }
            focusedComposerControl = nil
            DispatchQueue.main.async {
                guard openComposerMenu == nil else { return }
                focusedComposerControl = triggerFocus(for: old)
            }
        }
        .task(id: prefilledDraftID) {
            guard prefilledDraft != nil else { return }
            applyPrefilledDraft()
            await Task.yield()
            guard !Task.isCancelled else { return }
            isPromptFocused = true
        }
    }

    private var statusRefreshKey: String {
        "\(providerSession?.id.uuidString ?? "")-\(isProviderAttached)"
    }

    private func queueChip(_ item: CodexQueuedSubmission, chip: ComposerQueueChip, at index: Int) -> some View {
        ComposerQueueRow(title: ComposerQueueChip.title(of: item.draft), failed: item.state == .failed,
                         fromTask: item.isNotFromPerson, chip: chip,
                         moveUp: { actions.moveQueued?(item.id, index - 1) },
                         moveDown: { actions.moveQueued?(item.id, index + 1) },
                         retry: { actions.retryQueued?(item.id) },
                         sendNow: actions.sendQueuedNow.map { action in { action(item.id) } },
                         stopAndSend: actions.stopAndSendQueued.map { action in { action(item.id) } },
                         edit: actions.editQueued.map { action in { _ = action(item.id) } },
                         remove: { actions.removeQueued?(item.id) })
    }

    private var composerFooterLayout: AnyLayout {
        AnyLayout(ControlRowLayout(pinsTrailingActions: true))
    }

    private var inputPolicy: HarnessComposerInputPolicy {
        options.input
    }

    private var composerInputControls: some View {
        Group {
            if inputPolicy.showsMentionControl {
                Button {
                    presentComposerMenu(.attachments)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12 * interfaceScale, weight: .medium))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .focused($focusedComposerControl, equals: .attachmentsTrigger)
                .accessibilityLabel(L10n.string("Add files and more"))
                .help(L10n.string("Add files and more · Type @ to mention a file"))
                .popover(isPresented: inputMenuBinding) {
                    switch openComposerMenu {
                    case .commands?:
                        commandsPage
                    case .connectors?:
                        if let connectorList {
                            ComposerConnectorsMenu(
                                list: connectorList,
                                onManage: yardletConnectors?.openSettings.map { open in
                                    {
                                        dismissComposerMenu()
                                        open()
                                    }
                                },
                                onAdd: yardletConnectors?.addConnector.map { add in
                                    {
                                        dismissComposerMenu()
                                        add()
                                    }
                                },
                                onSwitch: yardletConnectors?.setOn, onReconnect: yardletConnectors?.reconnect,
                                onBack: { showMenuPage(.attachments) },
                                highlightsFirstRow: keyboardOpenedComposerMenu == .connectors,
                                onDismiss: dismissComposerMenu)
                            .task { await actions.refreshConnectors() }
                        }
                    default:
                        ComposerMenuList(
                            entries: ComposerPlusMenu.entries(
                                carriesImages: inputPolicy.carriesImages, connectors: connectorList,
                                actions: plusMenuActions),
                            highlightsFirstRow: keyboardOpenedComposerMenu == .attachments,
                            onDismiss: dismissComposerMenu)
                    }
                }
            }
            ComposerSessionControls(
                options: options, placement: .leading, onChoose: { actions.apply($0) },
                onPrepare: actions.prepareProviderSettings,
                onTurnOffPlanMode: actions.runCodexCommand.map { run in { run(.planMode) } },
                onInsertSkill: insertSkill,
                onManageSkills: actions.showHarnessSettings.map { show in { show(.skills) } }
            )
        }
    }

    private var composerActionControls: some View {
        HStack(spacing: 7) {
            ComposerSessionControls(
                options: options, placement: .trailing, modelOpenRequest: modelPickerRequest,
                onChoose: { actions.apply($0) }, prepareModels: actions.prepareModels, onPrepare: actions.prepareProviderSettings,
                compact: compactAction, shortensModelToFit: true
            )
            if isRunning || isShellCommandRunning {
                if let followUp = runningFollowUp {
                    Button {
                        presentComposerMenu(.queueOrSteer)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "text.append")
                                .font(.system(size: 11.5 * interfaceScale, weight: .medium))
                            if !personQueue.isEmpty {
                                Text("\(personQueue.count)")
                                    .font(.yardlet(.caption2, scale: interfaceScale).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        .foregroundStyle(.secondaryText)
                        .padding(.horizontal, personQueue.isEmpty ? 0 : 7)
                        .frame(minWidth: 28 * interfaceScale, minHeight: 28 * interfaceScale)
                        .fixedSize()
                        .background(ParityTheme.subtleFill, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                    .focused($focusedComposerControl, equals: .queueOrSteerTrigger)
                    .accessibilityLabel(L10n.string("Queue or steer"))
                    .accessibilityHint(followUp.returnHint(preferred: followUpMode, keys: sendShortcut))
                    .help("\(L10n.string("Queue or steer")) · \(followUp.runningPlaceholder(preferred: followUpMode, keys: sendShortcut))")
                    .popover(isPresented: composerMenuBinding(.queueOrSteer)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                dismissComposerMenu()
                                submit(.queue)
                            } label: {
                                followUpMenuRow(FollowUpPolicy.afterTurnPhrase, systemImage: "text.append",
                                                mode: .queue, policy: followUp.policy)
                            }
                            .buttonStyle(.borderless)
                            .parityPointer()
                            .focused($focusedComposerControl, equals: .queueAction)
                            if let steer = followUp.policy.steerPhrase {
                                Button {
                                    dismissComposerMenu()
                                    submit(.steer)
                                } label: {
                                    followUpMenuRow(steer, systemImage: "arrow.turn.up.right", mode: .steer,
                                                    policy: followUp.policy)
                                }
                                .buttonStyle(.borderless)
                                .parityPointer()
                                .focused($focusedComposerControl, equals: .steerAction)
                                .disabled(!canSteer)
                            }
                        }
                        .padding(8)
                        .frame(minWidth: 150, alignment: .leading)
                        .onAppear {
                            if keyboardOpenedComposerMenu == .queueOrSteer {
                                focusedComposerControl = .queueAction
                            }
                        }
                        .onMacShortcutExit { dismissComposerMenu() }
                    }
                }
                Button {
                    if isShellCommandRunning { shellCommands?.stop() } else { actions.interrupt() }
                } label: {
                    if NewDesign.isOn {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10.5 * interfaceScale, weight: .bold))
                            .foregroundStyle(ParityTheme.primaryActionForeground)
                            .frame(width: 30, height: 30)
                            .background(ParityTheme.primaryActionFill, in: Circle())
                            .contentShape(Circle())
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11 * interfaceScale, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.red, in: Circle())
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .accessibilityLabel(isShellCommandRunning ? L10n.string("Stop shell command") : L10n.string("Stop"))
                .accessibilityHint(L10n.string("Press Escape to stop the active task"))
                .help(ShortcutHelp.text(isShellCommandRunning ? L10n.string("Stop shell command") : L10n.string("Stop"),
                                        ComposerShortcut.stop))
            } else {
                ParityIconButton(
                    systemName: "arrow.up",
                    help: L10n.string("Send"),
                    isProminent: true,
                    shortcut: ComposerShortcut.send(sendShortcut),
                    action: { submit(.automatic) }
                )
                .disabled(currentDraft.isEmpty)
            }
        }
    }

    private var currentDraft: CodexComposerDraft {
        composerDraft.submission
    }

    private func followUpMenuRow(_ title: String, systemImage: String, mode: FollowUpMode,
                                 policy: FollowUpPolicy) -> some View {
        let returnMode = policy.steers ? followUpMode : .queue
        return ComposerFollowUpMenuRow(title: title, systemImage: systemImage,
                                       key: mode == returnMode ? sendShortcut.sendSymbol : sendShortcut.alternateSymbol)
    }

    private func canSubmit(_ path: ComposerSubmissionPath) -> Bool {
        switch path {
        case .codexDraft: actions.submitCodex != nil
        case .providerInput: actions.submitFollowUp != nil
        }
    }

    private var callConversation: BotParty? {
        guard NewDesign.isOn, botCenter != nil, let session = providerSession else { return nil }
        return .task(session.id.uuidString, name: session.title)
    }

    private var callText: String? {
        var paths: [String] = []
        for attachment in composerDraft.attachments {
            guard case let .mention(_, path) = attachment else { return nil }
            paths.append(path.nativePath)
        }
        return ([composerDraft.text] + paths).joined(separator: "\n")
    }

    private var mentionParties: (@MainActor () -> [BotParty])? {
        guard let botCenter, let owner = callConversation else { return nil }
        return { botCenter.callParties(in: owner) }
    }

    private func submit(_ action: CodexComposerAction) {
        guard !currentDraft.isEmpty || composerDraft.attaching.isUnderWay else { return }
        if isBashMode {
            runShellCommand()
            return
        }
        if let owner = callConversation, let botCenter, let text = callText, botCenter.call(text, in: owner) {
            composerDraft.clear()
            return
        }
        if composerDraft.attachments.isEmpty, let section = harnessSettingsSection(for: composerDraft.text) {
            composerDraft.clear()
            actions.showHarnessSettings?(section)
            return
        }
        if action != .queue, actions.planLimit?(action) != nil {
            composerDraft.blockedAction = action
            return
        }
        guard composerDraft.attaching.isUnderWay || AttachmentCheck.holdsFiles(currentDraft.inputs) else {
            return deliver(takeMessage(action))
        }
        guard !composerDraft.isCheckingFiles else { return }
        composerDraft.notice = nil
        let taking = composerDraft.takeWhenReady(for: options.input) { takeMessage(action) }
        Task { deliver(await taking?.value) }
    }

    private func takeMessage(_ action: CodexComposerAction) -> ComposerSend? {
        composerDraft.takeMessage(options: options, action: action, submitsCodexDraft: actions.submitCodex != nil,
                                  submitsFollowUp: actions.submitFollowUp != nil)
    }

    private func deliver(_ message: ComposerSend?) {
        switch message {
        case let .codexDraft(draft, action)?: actions.submitCodex?(draft, action)
        case let .input(input, .automatic)?: actions.send(input)
        case let .input(input, action)?: actions.submitFollowUp?(input, action)
        case nil: break
        }
    }

    private func runShellCommand() {
        guard let shellCommands else { return }
        let command = composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        guard composerDraft.attachments.isEmpty else {
            composerDraft.notice = L10n.string("A shell command takes plain text only, so nothing was run. Remove the attachments.")
            return
        }
        guard !shellCommands.isRunning else {
            composerDraft.notice = L10n.string("A shell command is already running")
            return
        }
        composerDraft.clear()
        shellCommands.run(command)
    }

    private func takeNextMessageSuggestion() -> Bool {
        guard composerDraft.takeNextMessageSuggestion(isEnabled: showsNextMessageSuggestions,
                                                      isRunning: isRunning) != nil else { return false }
        ComposerFieldEditor.placeCaret(at: nil, in: composerDraft, isFocused: $isPromptFocused)
        return true
    }

    private func applyPrefilledDraft() {
        guard let prefilledDraft else { return }
        composerDraft.restore(prefilledDraft)
        openComposerMenu = nil
    }

    private func insertSkill(_ skill: CodexSkillSummary) {
        composerDraft.attachments.append(.skill(name: skill.name, path: URL(filePath: skill.path)))
    }

    private var providerCommands: [ProviderComposerCommand] {
        switch options.commands?.source {
        case .codexCatalog?:
            actions.runCodexCommand == nil ? [] : CodexComposerCommands.catalog(codexCommandContext)
        case let .provider(commands)?:
            commands + (actions.showHarnessSettings == nil ? [] : options.commands?.harnessSettingsCommands.map(\.command) ?? [])
        case nil:
            []
        }
    }

    private func harnessSettingsSection(for text: String) -> HarnessSettingsSection? {
        actions.showHarnessSettings == nil ? nil : options.commands?.harnessSettingsSection(for: text)
    }

    private var codexCommandContext: CodexComposerCommandContext {
        let text = composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return CodexComposerCommandContext(
            hasThread: codexHasThread, isRunning: isRunning,
            hasDraftContent: composerDraft.editState != nil
                || (!text.isEmpty && ComposerCommands.query(in: composerDraft.text) == nil),
            canOpenSideChat: canOpenSideChat, isGitRepository: isWorkspaceGitRepository, workspaceURL: workspaceURL,
            modelCatalog: modelCatalog, modes: modes, selectedModeID: selectedModeID,
            tokenUsage: codexTokenUsage, skills: skills)
    }

    private var editorCommands: ComposerEditorCommands? {
        guard let commands = options.commands else { return nil }
        return ComposerEditorCommands(
            commands: providerCommands, isLoading: isPreparingCommands, error: commands.error,
            neverText: commands.source == .codexCatalog ? CodexComposerCommands.neverText : [],
            choose: insertCommand,
            textEdited: {
                guard commands.readsCatalogWhenTypedDetached, !isProviderAttached, !isPreparingCommands else { return }
                Task { await prepareCommands() }
            })
    }

    private func prepareCommands() async {
        switch options.commands?.preparation {
        case .codexCommands?:
            await actions.prepareCodexCommands()
        case .providerSettings?:
            guard !isPreparingCommands else { return }
            isPreparingCommands = true
            defer { isPreparingCommands = false }
            if isProviderAttached { await actions.refreshProviderStatus() }
            else { await actions.prepareProviderSettings() }
        case nil:
            return
        }
    }

    private func insertCommand(_ command: ProviderComposerCommand) {
        isSelectingCommand = openComposerMenu != nil
        requestedMenuReturn = nil
        openComposerMenu = nil
        if let section = harnessSettingsSection(for: command.invocation) {
            if ComposerCommands.query(in: composerDraft.text) != nil { composerDraft.text = "" }
            actions.showHarnessSettings?(section)
            return
        }
        if options.commands?.selection == .runCodexCommand,
           let codexCommand = CodexComposerCommands.command(for: command, in: codexCommandContext) {
            runCodexCommand(codexCommand)
            return
        }
        ComposerFieldEditor.insert(command, into: composerDraft, isFocused: $isPromptFocused)
    }

    private func runCodexCommand(_ command: CodexComposerCommand) {
        if ComposerCommands.query(in: composerDraft.text) != nil { composerDraft.text = "" }
        switch command {
        case .model:
            modelPickerRequest = CodexModelPickerRequest(list: .models)
        case .reasoning:
            modelPickerRequest = CodexModelPickerRequest(list: .effort)
        case let .skill(_, path):
            if let skill = skills.first(where: { $0.path == path }) { insertSkill(skill) }
            isPromptFocused = true
        default:
            isPromptFocused = true
            actions.runCodexCommand?(command)
        }
    }

    private func chooseFiles() {
        if let chosen = ComposerFilePicker.chooseFiles(policy: inputPolicy) { composerDraft.add(chosen: chosen) }
    }

    private func chooseFolders() {
        if let chosen = ComposerFilePicker.chooseFolders() { composerDraft.add(chosen: chosen) }
    }
}

extension PromptComposer: @MainActor Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.composerDraft === rhs.composerDraft && lhs.options == rhs.options
            && lhs.providerSession == rhs.providerSession && lhs.isProviderAttached == rhs.isProviderAttached
            && lhs.isRunning == rhs.isRunning && lhs.canSteer == rhs.canSteer
            && lhs.skills == rhs.skills && lhs.modes == rhs.modes && lhs.selectedModeID == rhs.selectedModeID
            && lhs.modelCatalog == rhs.modelCatalog
            && lhs.prefilledDraft == rhs.prefilledDraft && lhs.prefilledDraftID == rhs.prefilledDraftID
            && lhs.codexQueue == rhs.codexQueue && lhs.isCodexQueuePaused == rhs.isCodexQueuePaused
            && lhs.mentionRoots == rhs.mentionRoots && lhs.codexHasThread == rhs.codexHasThread
            && lhs.codexTokenUsage == rhs.codexTokenUsage && lhs.canOpenSideChat == rhs.canOpenSideChat
            && lhs.workspaceURL == rhs.workspaceURL && lhs.approvalWait == rhs.approvalWait
            && lhs.actions.shape == rhs.actions.shape
    }
}

struct ComposerFollowUpMenuRow: View {
    let title: String
    let systemImage: String
    let key: String

    var body: some View {
        HStack(spacing: 12) {
            Label(title, systemImage: systemImage)
            Spacer(minLength: 0)
            Text(verbatim: key)
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

extension ComposerContextUsageDetails.Compact {
    @MainActor
    static func make(options: ComposerSessionOptions, actions: ComposerActions, isRunning: Bool,
                     isEditing: Bool, isAttached: Bool) -> ComposerContextUsageDetails.Compact? {
        let run: () -> Void
        switch options.compact {
        case let .providerCommand(command)?:
            run = { actions.send(HarnessUserInput(text: command)) }
        case .codexCommand?:
            guard let runCodexCommand = actions.runCodexCommand else { return nil }
            run = { runCodexCommand(.compact) }
        case nil:
            return nil
        }
        return ComposerContextUsageDetails.Compact(
            isAvailable: !isRunning && !isEditing && isAttached,
            unavailableReason: isRunning
                ? L10n.format("Available when %@ finishes this turn", options.harnessName)
                : L10n.string(isEditing ? "A message is being edited in this task." : "Available when reconnected"),
            run: run
        )
    }
}

struct PlanLimitBanner: View {
    @Environment(\.yardletInterfaceScale) private var scale
    let limit: PlanLimit
    let switchAccount: (() -> Void)?
    var continueElsewhere: (() -> Void)? = nil
    let send: () -> Void
    @State private var expired: Date?

    var body: some View {
        if expired == nil || expired != limit.resetsAt {
            VStack(alignment: .leading, spacing: 6) {
                Text(limit.message + " " + limit.warning)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NewDesign.isOn ? 8 : 14) { actions }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { actions }
                }
            }
            .font(.yardlet(.caption, scale: scale))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 12)
            .task(id: limit.resetsAt) {
                guard let reset = limit.resetsAt else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, reset.timeIntervalSinceNow)))
                    expired = reset
                } catch {}
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let continueElsewhere {
            Button(L10n.string("Continue with another AI"), action: continueElsewhere)
                .planLimitActionStyle()
        }
        if let switchAccount {
            Button(L10n.string("Switch account"), action: switchAccount)
                .planLimitActionStyle()
        }
        Button(L10n.string("Send anyway"), action: send).planLimitActionStyle()
    }
}

private extension View {
    @ViewBuilder func planLimitActionStyle() -> some View {
        if NewDesign.isOn {
            designButton(.secondary, height: DesignMetrics.small)
        } else {
            buttonStyle(.bordered).controlSize(.small).parityPointer()
        }
    }
}
