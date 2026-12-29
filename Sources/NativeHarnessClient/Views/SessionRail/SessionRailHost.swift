import AppKit
import SwiftUI

@MainActor
struct SessionRailServices {
    var window: SessionRailWindowState
    var preferences: SessionRailPreferenceStore
    var projectName: String
    var instructionSources: @MainActor () -> TaskInstructionSources = { TaskInstructionSources(origin: .detected, paths: []) }
    var account: @MainActor () -> SessionRailAccount? = { nil }
    var accountMenu: SessionRailAccountMenu?
    var pullRequest: TaskPullRequest?
    var otherPullRequests: [TaskPullRequest] = []
    var details: PullRequestDetailCenter?
    var readGit: (@Sendable (URL, String?) async -> SessionRailGitInfo)? = { folder, branch in
        await SessionRailGitInfo.read(folder: folder, knownBranch: branch)
    }
    var git: SessionRailGitInfo? = nil
    var generatedFiles: @MainActor () -> [SessionRailContent.Output] = { [] }
    var agents = SessionRailAgentServices()
}

struct SessionRailBrowserTab: Equatable {
    var tab: BrowserTabID
    var title: String?
    var key: UUID? = nil
}

@MainActor
struct SessionRailAgentServices {
    var agentRuns: @MainActor () -> [SessionRailAgents.Run] = { [] }
    var childTasks: @MainActor () -> [SessionRailAgents.Child] = { [] }
    var childRequests: @MainActor (UUID) -> ConversationActions = { _ in ConversationActions() }
    var readBackgroundTerminals: (@MainActor () async -> [CodexBackgroundTerminal]?)? = nil
    var browserPreviewTab: @MainActor () -> SessionRailBrowserTab? = { nil }
    var openTask: @MainActor (UUID) -> Void = { _ in }
    var agentRun: @MainActor (UUID) -> AgentRun? = { _ in nil }
    var keptAgentRun: @MainActor (UUID) -> KeptAgentRun? = { _ in nil }
    var stopAgentRun: @MainActor (AgentRun) -> Void = { _ in }
    var stopChildTask: @MainActor (UUID) -> Void = { _ in }
    var readCodexThread: @MainActor (String) async throws -> CodexTaskState = { _ in
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
    }
    var readAntigravitySubagents: (@MainActor () async -> [AntigravityConversationStore.Subagent])? = nil
    var readAntigravitySubagent: @MainActor (String) async throws -> AntigravityTranscript = { _ in
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
    }
    var readTaskOutput: @MainActor (HarnessActivity) async -> ClaudeTaskOutputReader.Output? = { _ in nil }
    var sessionJobs: @MainActor () -> [ClaudeSessionJob] = { [] }
    var continuingSchedules: @MainActor () -> [ScheduledTask] = { [] }
    var openSchedule: @MainActor (UUID) -> Void = { _ in }
    var stopTerminal: (@MainActor (CodexBackgroundTerminal) async throws -> Void)? = nil
    var stopAllTerminals: (@MainActor () async throws -> Void)? = nil
}

private struct SessionRailServicesKey: EnvironmentKey {
    static let defaultValue: SessionRailServices? = nil
}

extension EnvironmentValues {
    var sessionRail: SessionRailServices? {
        get { self[SessionRailServicesKey.self] }
        set { self[SessionRailServicesKey.self] = newValue }
    }
}

struct SessionRailHost: View {
    let services: SessionRailServices
    let session: SessionRecord
    let entries: [TranscriptEntry]
    let codexPlan: CodexPlanState?
    var codexState: CodexTaskState? = nil
    var codexChanges: [CodexChangeHandoff] = []
    let options: ComposerSessionOptions
    let connectors: ComposerConnectorList?
    @Binding var folds: SessionRailFolds
    let actions: SessionRailActions
    var isRaised = false
    var panelBrowserKey: UUID? = nil

    @State private var readGit: SessionRailGitInfo?
    @State private var backgroundTerminals: [CodexBackgroundTerminal] = []
    @State private var antigravitySubagents: [AntigravityConversationStore.Subagent] = []
    @State private var instructionSources: TaskInstructionSources?
    @State private var account: SessionRailAccount?
    @State private var agentCalls = SessionRailAgents.Calls()
    @Environment(\.taskSuggestionActions) private var suggestionActions
    @AppStorage(PullRequestAutoFixPrompt.preferenceKey) private var autoFixPrompt = PullRequestAutoFixPrompt.ask.rawValue

    private var git: SessionRailGitInfo? { readGit ?? services.git }

    private var otherPullRequests: [SessionRailContent.OtherPullRequest] {
        services.otherPullRequests.map { pullRequest in
            let key = PullRequestDetailCenter.key(taskID: session.id, other: pullRequest.url)
            return SessionRailContent.OtherPullRequest(pullRequest: pullRequest, state: services.details?.state(for: key),
                                                       autoFix: services.details?.autoFix.record(for: key))
        }
    }

    private var content: SessionRailContent {
        SessionRailContent.make(
            session: session, projectName: services.projectName,
            instructionSources: instructionSources ?? TaskInstructionSources(origin: .detected, paths: []),
            git: git, options: options, connectors: connectors, account: account, entries: entries,
            codexPlan: codexPlan, pullRequest: services.pullRequest,
            otherPullRequests: otherPullRequests,
            pullRequestState: services.details?.state(for: session.id),
            autoFix: services.details?.autoFix.record(for: session.id),
            autoFixPrompt: PullRequestAutoFixPrompt(rawValue: autoFixPrompt) ?? .ask,
            codexChanges: codexChanges,
            codexState: codexState,
            antigravitySubagents: antigravitySubagents,
            generatedFiles: services.generatedFiles(),
            agentRuns: services.agents.agentRuns(),
            agentCalls: agentCalls,
            childTasks: services.agents.childTasks(),
            backgroundTerminals: backgroundTerminals,
            sessionJobs: services.agents.sessionJobs(),
            schedules: services.agents.continuingSchedules(),
            preview: preview,
            suggestionResolution: suggestionActions.map { actions in
                { id in MainActor.assumeIsolated { actions.resolution(id) } }
            })
    }

    private var isTurnRunning: Bool { session.status == .running || session.status == .waitingForApproval }

    private var preview: SessionRailPreview? {
        let tab = services.agents.browserPreviewTab()
        if let browser = SessionRailPreview.browser(tab: tab?.tab, title: tab?.title, isTurnRunning: isTurnRunning,
                                                    panelShowsBrowser: tab?.key != nil && tab?.key == panelBrowserKey) {
            return browser
        }
        guard session.harness == .codex, let frame = SessionRailComputerFrame.latest(in: codexState) else { return nil }
        return SessionRailPreview(source: .computer(frame), caption: L10n.string("Computer use"))
    }

    private var terminalsKey: String { "\(session.id)|\(session.status)|\(isAttached)" }
    private var isAttached: Bool { services.agents.readBackgroundTerminals != nil && session.providerSessionID != nil }
    private var antigravitySubagentsKey: String {
        "\(session.id)|\(session.providerSessionID ?? "")|\(session.status)|\(services.agents.readAntigravitySubagents != nil)"
    }

    private var gitKey: String {
        "\(session.workspaceURL.path(percentEncoded: false))|\(session.status)|\(session.completionState)"
    }

    var body: some View {
        Group {
            if NewDesign.isOn {
                SessionRailInfoView(content: content, preferences: services.preferences, actions: actions,
                                    isRaised: isRaised)
            } else {
                SessionRailView(content: content, folds: $folds, preferences: services.preferences,
                                actions: actions, isRaised: isRaised)
            }
        }
            .task(id: gitKey) { await refreshGit() }
            .onChange(of: session.connection) { account = services.account() }
            .task(id: terminalsKey) { await followBackgroundTerminals() }
            .task(id: antigravitySubagentsKey) { await followAntigravitySubagents() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await refreshGit() }
            }
            .onChange(of: services.pullRequest?.url, initial: true) { _, _ in followPullRequest() }
            .onChange(of: services.otherPullRequests.map { OtherLook(url: $0.url, state: $0.state) }, initial: true) { _, _ in
                followOtherPullRequests()
            }
            .onChange(of: session.workspaceURL) {
                followPullRequest()
                followOtherPullRequests()
            }
            .onDisappear { services.details?.hide(taskID: session.id) }
    }

    private func refreshGit() async {
        let sources = services.instructionSources()
        if sources != instructionSources { instructionSources = sources }
        let reading = services.account()
        if reading != account { account = reading }
        guard let read = services.readGit else { return }
        let value = await read(session.workspaceURL, session.branch)
        if value != readGit { readGit = value }
    }

    private func followBackgroundTerminals() async {
        guard let read = services.agents.readBackgroundTerminals else {
            if !backgroundTerminals.isEmpty { backgroundTerminals = [] }
            return
        }
        while !Task.isCancelled {
            let listed = await read() ?? []
            guard !Task.isCancelled else { return }
            if listed != backgroundTerminals { backgroundTerminals = listed }
            let pause: Duration = isTurnRunning || !listed.isEmpty ? .seconds(5) : .seconds(30)
            try? await Task.sleep(for: pause)
        }
    }

    private func followAntigravitySubagents() async {
        guard let read = services.agents.readAntigravitySubagents else {
            if !antigravitySubagents.isEmpty { antigravitySubagents = [] }
            return
        }
        while !Task.isCancelled {
            let listed = await read()
            guard !Task.isCancelled else { return }
            if listed != antigravitySubagents { antigravitySubagents = listed }
            try? await Task.sleep(for: isTurnRunning ? .seconds(5) : .seconds(30))
        }
    }

    private struct OtherLook: Equatable {
        let url: URL
        let state: TaskPullRequest.State?
    }

    private func followOtherPullRequests() {
        services.details?.showOthers(services.otherPullRequests, of: session.id, folder: session.workspaceURL)
    }

    private func followPullRequest() {
        guard let details = services.details else { return }
        if let pullRequest = services.pullRequest {
            details.show(taskID: session.id, pullRequest: pullRequest, folder: session.workspaceURL)
        } else {
            details.hide(taskID: session.id)
        }
    }
}

struct SessionRailStorage: View {
    let state: SessionRailWindowState
    var tabsKnown = true
    var openTaskIDs: () -> [UUID] = { [] }
    @SceneStorage("Yardlet.sessionRailShown") private var isShown = true

    var body: some View {
        Color.clear
            .onAppear { state.restoreWindowSwitch(isShown) }
            .onChange(of: tabsKnown, initial: true) { _, known in if known { state.keepOpenTasksSwitch(openTaskIDs) } }
            .onChange(of: state.visibility.defaultShown) { _, shown in if shown != isShown { isShown = shown } }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct SessionRailRaisedLayer<Rail: View>: View {
    var drawsSurface = true
    let onDismiss: () -> Void
    @ViewBuilder let rail: () -> Rail

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
            if drawsSurface {
                rail()
                    .frame(maxHeight: .infinity, alignment: .top)
                    .floatingSurface()
                    .onMacShortcutExit(perform: onDismiss)
                    .padding([.top, .trailing, .bottom], SidePanelWidth.floatingInset)
            } else {
                rail()
                    .onMacShortcutExit(perform: onDismiss)
            }
        }
    }
}
