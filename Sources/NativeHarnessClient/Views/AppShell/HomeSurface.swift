import AppKit
import SwiftUI

struct NewTaskAccountSource {
    let preview: @MainActor (HarnessKind, String?) -> AccountAssignment?
    let pick: @MainActor (HarnessKind, String?) async -> AppModel.AccountStart?
    var refusal: @MainActor (HarnessKind, String?) -> String? = { _, _ in nil }
}

struct NewTaskHome: View {
    let recentSessions: [SessionRecord]
    let projects: [Project]
    @Bindable var draft: NewTaskDraft
    @Bindable var runtimeSelections: RuntimeSelectionStore
    var connections: ProviderConnectionStore? = nil
    var models: NewTaskModelSource? = nil
    var accounts: NewTaskAccountSource? = nil
    let onSelectSession: (SessionRecord) -> Void
    let onShowHarnesses: () -> Void
    var onManageAccounts: ((HarnessKind) -> Void)? = nil
    var onAddAccount: ((HarnessKind) -> Void)? = nil
    var onConnectAccount: ((AccountChoice) -> Void)? = nil
    let onCreate: (NewTaskDraft.Submission) async throws -> SessionRecord?
    var onReadCommands: ((URL, URL, ProviderConnection?) async throws -> [ProviderComposerCommand])? = nil
    var onImportConversation: (() -> Void)? = nil
    var onImportFromOtherApps: (() -> Void)? = nil
    var projectName: (URL) -> String = { $0.lastPathComponent }
    var taskProjectName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    var activity = NewTaskHomeActivity()
    var reply: NewTaskHomeReplyServices? = nil
    var readFolderGit: @Sendable (URL) async -> NewTaskFolderGitState = { await NewTaskFolderGitState.read($0) }
    var readLeftWork: @Sendable (URL) async -> GitLeftWork? = { await GitLeftWork.read($0) }
    var readMacConditions: @Sendable () async -> [NewTaskHomeNotice] = { await MacConditionReader.notices() }
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @Environment(\.newTaskHostPicker) private var hostPicker
    @FocusState private var isPromptFocused: Bool
    @FocusState private var listFocus: NewTaskHomeLists.Part?
    @State private var listKeyboard = NewTaskHomeListKeyboard()
    @State private var listed: [NewTaskHomeLists.Part: [NewTaskHomeListKeyboard.Entry]] = [:]
    @State private var isInRepository = false
    @State private var folderGit = NewTaskFolderGitState.none
    @State private var macConditions: [NewTaskHomeNotice] = []
    @State private var replyTaskID: UUID?
    @State private var answeredTaskID: UUID?
    @AppStorage(NewTaskHomeView.key, store: .yardlet) private var homeView = NewTaskHomeView.now
    @State private var projectFacts = NewTaskHomeProjectFacts()

    static let conditionInterval: Duration = .seconds(60)

    private var replyingSession: SessionRecord? {
        guard reply != nil, let id = replyTaskID else { return nil }
        return activity.sessions.first { $0.id == id }
    }

    private var isFirstRun: Bool { projects.isEmpty && activity.sessions.isEmpty }

    private var showsViewSwitch: Bool { !isFirstRun }

    private var showsDesk: Bool { NewDesign.isOn || (showsViewSwitch && homeView == .now) }

    var body: some View {
        GeometryReader { viewport in
            if NewDesign.isOn {
                DesignHome(
                    activity: activity, size: viewport.size, replyTaskID: replyingSession?.id, onAction: perform,
                    keyboard: $listKeyboard, focus: $listFocus,
                    onListed: { entries in
                        listed[.desk] = entries
                        relist()
                    },
                    onReturnToComposer: returnToComposer,
                    bottom: { bottom(viewport: viewport) },
                    quietExtra: { if isFirstRun { lists(.projects, viewport: viewport, columns: 1) } })
                    .accessibilitySortPriority(ParityAccessibility.secondary)
            } else if showsDesk {
                DeskHome(
                    activity: activity, size: viewport.size, replyTaskID: replyingSession?.id, onAction: perform,
                    keyboard: $listKeyboard, focus: $listFocus,
                    onListed: { entries in
                        listed[.desk] = entries
                        relist()
                    },
                    onReturnToComposer: returnToComposer,
                    viewSwitch: { NewTaskHomeViewSwitch(selection: $homeView) },
                    bottom: { bottom(viewport: viewport) })
                    .accessibilitySortPriority(ParityAccessibility.secondary)
            } else {
                projectsView(viewport: viewport)
            }
        }
        .onChange(of: showsDesk) { relist() }
        .task(id: draft.workspaceURL) {
            guard let workspace = draft.workspaceURL else { isInRepository = false; return }
            if isInRepository { isInRepository = false }
            let inRepository = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: GitWorktreeOriginResolver.isInRepository(workspace))
                }
            }
            guard !Task.isCancelled, draft.workspaceURL == workspace else { return }
            isInRepository = inRepository
        }
        .onChange(of: listFocus) { _, focus in
            if focus == nil {
                listKeyboard.leave()
            } else if listKeyboard.highlighted == nil {
                returnToComposer()
            }
        }
        .onChange(of: replyTaskID) { old, new in
            if let old, let session = activity.sessions.first(where: { $0.id == old }), session.hasUnreadUpdate {
                let status = SidebarTaskIndicatorProjection.status(
                    of: session, detail: activity.details[old], isShellBusy: activity.shellBusy.contains(old))
                if status != .awaitingApproval, status != .needsInput { activity.onMarkRead([old]) }
            }
            if new != nil, listed[.folder] != nil { listed[.folder] = nil; relist() }
            if new == nil {
                DispatchQueue.main.async { returnToComposer() }
            } else {
                returnToComposer()
            }
        }
        .onChange(of: answeredTaskID) { _, answered in
            guard let answered else { return }
            answeredTaskID = nil
            guard replyTaskID == answered else { return }
            replyTaskID = TaskAttentionProjection.nextSession(
                in: activity.sessions, excluding: answered, details: activity.details, shellBusy: activity.shellBusy)
        }
        .onChange(of: replyTaskID != nil && replyingSession == nil) { _, isGone in
            if isGone { replyTaskID = nil }
        }
        .task {
            while !Task.isCancelled {
                let conditions = await readMacConditions()
                if conditions != macConditions { macConditions = conditions }
                try? await Task.sleep(for: Self.conditionInterval)
            }
        }
        .task(id: draft.workspaceURL) {
            guard let folder = draft.workspaceURL else { folderGit = .none; return }
            if folderGit != .none { folderGit = .none }
            let state = await readFolderGit(folder)
            guard !Task.isCancelled, draft.workspaceURL == folder else { return }
            folderGit = state
        }
    }

    private func projectsView(viewport: GeometryProxy) -> some View {
        let columns = NewTaskHomeLayout.columns(width: viewport.size.width)
        return VStack(spacing: 0) {
            if showsViewSwitch {
                DeskHeader(date: activity.now, summary: projectFacts.summary) { NewTaskHomeViewSwitch(selection: $homeView) }
                    .modifier(DeskHeaderPlacement(width: viewport.size.width))
            }
            DeskScroll {
                VStack(alignment: .leading, spacing: 22) {
                    if let usage = activity.usage {
                        TokenUsageHomeBand(overview: usage, columns: columns, onOpen: activity.onOpenUsage)
                    }
                    lists(.projects, viewport: viewport, columns: columns)
                }
                    .frame(maxWidth: columns > 1 ? NewTaskHomeLayout.gridWidth : NewTaskHomeLayout.composerWidth)
                    .padding(.horizontal, NewTaskHomeLayout.inset)
                    .padding(.top, showsViewSwitch ? 4 : 28)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                    .accessibilitySortPriority(ParityAccessibility.secondary)
            }
            VStack(spacing: 10) { bottom(viewport: viewport) }
                .frame(maxWidth: NewTaskHomeLayout.composerWidth)
                .padding(.horizontal, NewTaskHomeLayout.inset)
                .padding(.top, 14)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func bottom(viewport: GeometryProxy) -> some View {
        NewTaskHomeNoticeLine {
            activity.notices(besides: macConditions, showsUsage: activity.usage == nil || showsDesk)
        }
        if let session = replyingSession, let reply {
            replyPane(session, reply: reply, height: NewTaskHomeLayout.replyHeight(viewport.size.height))
        } else {
            lists(.folder, viewport: viewport, columns: 1)
            hero
        }
    }

    private func lists(_ part: NewTaskHomeLists.Part, viewport: GeometryProxy, columns: Int) -> NewTaskHomeLists {
        NewTaskHomeLists(
            part: part, folder: draft.workspaceURL, startsChat: draft.startsChat,
            canUseWorktree: isInRepository && selectedProject != nil,
            startsInNewWorktree: startsInNewWorktree, git: folderGit, activity: activity,
            rowLimit: NewTaskHomeListsProjection.rowLimit(windowHeight: activity.windowHeight ?? viewport.size.height),
            columns: columns, selectedProjectID: draft.startsChat ? nil : selectedProject?.id,
            replyTaskID: replyingSession?.id,
            recentSessions: recentSessions, projectName: taskProjectName,
            onImportConversation: onImportConversation, onImportFromOtherApps: onImportFromOtherApps,
            onSelectSession: onSelectSession, onAction: perform,
            keyboard: $listKeyboard, focus: $listFocus,
            onListed: { part, entries in
                listed[part] = entries
                relist()
            },
            onReturnToComposer: returnToComposer, readFolderGit: readFolderGit, readLeftWork: readLeftWork,
            onFacts: { facts in if facts != projectFacts { projectFacts = facts } }
        )
    }

    private var topPart: NewTaskHomeLists.Part { showsDesk ? .desk : .projects }

    private func relist() {
        listKeyboard.list((listed[topPart] ?? []) + (listed[.folder] ?? []))
    }

    private func replyPane(_ session: SessionRecord, reply: NewTaskHomeReplyServices, height: CGFloat) -> some View {
        let status = SidebarTaskIndicatorProjection.status(
            of: session, detail: activity.details[session.id], isShellBusy: activity.shellBusy.contains(session.id))
        return VStack(spacing: 4) {
            NewTaskHomeReplyHeader(
                session: session, place: activity.placeName(session), status: status?.accessibilityName,
                onOpen: { perform(.openTask(session.id)) }, onClose: leaveReply)
            reply.content(session, NewTaskHomeReplyHooks(
                leave: leaveReply, enterLists: { enterLists(at: replyTaskID) }, replied: replied))
                .frame(height: height)
                .id(session.id)
        }
    }

    private func leaveReply() {
        replyTaskID = nil
    }

    private func replied() {
        answeredTaskID = replyTaskID
    }

    @ViewBuilder
    private var hero: some View {
        if NewDesign.isOn { designHero } else { legacyHero }
    }

    private var designHero: some View {
        VStack(spacing: ParitySpace.s8) {
            if let hostPicker { NewTaskHostPicker(context: hostPicker) }
            if let parent = draft.parentTask {
                NewTaskParentBadge(title: parent.title) {
                    draft.parentTask = nil
                }
            }
            composer(showsDestination: true)
        }
    }

    private var legacyHero: some View {
        VStack(spacing: 0) {
            NewTaskHeroTitle(
                kind: NewTaskHeroTitleKind(startsChat: draft.startsChat, workspaceURL: draft.workspaceURL,
                                            isInRepository: isInRepository, projectName: projectName),
                onClearProject: draft.workspaceURL == nil ? nil : { draft.chooseChat() },
                destination: { NewTaskDestinationMenuItems(draft: draft, projects: projects) }
            )
            .accessibilitySortPriority(ParityAccessibility.mainContent + 1)

            if let parent = draft.parentTask {
                NewTaskParentBadge(title: parent.title) {
                    draft.parentTask = nil
                }
                .padding(.top, 8)
            }

            if draft.workspaceURL == nil {
                NewTaskDestinationButton(title: destinationTitle, systemName: draft.startsChat ? "bubble.left" : "folder") {
                    NewTaskDestinationMenuItems(draft: draft, projects: projects)
                }
                .padding(.top, 8)
            }

            composer(showsDestination: false)
                .padding(.top, 20)
        }
    }

    private func composer(showsDestination: Bool) -> some View {
        NewTaskComposer(
            draft: draft,
            projects: projects,
            runtimeSelections: runtimeSelections,
            connections: connections,
            models: models,
            accounts: accounts,
            onShowHarnesses: onShowHarnesses,
            onManageAccounts: onManageAccounts,
            onAddAccount: onAddAccount,
            onConnectAccount: onConnectAccount,
            onCreate: onCreate,
            onReadCommands: onReadCommands,
            isInRepository: isInRepository,
            isPromptFocused: $isPromptFocused,
            onTab: { enterLists() },
            showsDestination: showsDestination
        )
        .accessibilitySortPriority(ParityAccessibility.mainContent)
    }

    private var destinationTitle: String {
        draft.startsChat ? L10n.string("Chat (no project)") : L10n.string("Choose project")
    }

    private var selectedProject: Project? {
        NewTaskDestination.project(for: draft, in: projects)
    }

    private var startsInNewWorktree: Bool {
        isInRepository && draft.startsInNewWorktree(projectID: selectedProject?.id)
    }

    private func enterLists(at taskID: UUID? = nil) -> Bool {
        let line = taskID.flatMap { id in
            (listed[topPart] ?? []).first { entry in
                if case let .row(_, rowID) = entry { return rowID == id.uuidString }
                return false
            }
        }
        guard listKeyboard.enter(at: line) else { return false }
        listFocus = (listed[topPart] ?? []).isEmpty ? .folder : topPart
        return true
    }

    private func returnToComposer() {
        if let id = replyTaskID, let reply {
            reply.focus(id)
        } else if let keyboardFocus {
            keyboardFocus.move(to: .chat)
        } else {
            isPromptFocused = true
        }
    }

    private func perform(_ action: NewTaskHomeAction) {
        switch action {
        case let .openTask(id):
            if replyTaskID == id { replyTaskID = nil }
            if let session = activity.sessions.first(where: { $0.id == id }) { onSelectSession(session) }
        case let .reply(id):
            guard let reply, !reply.isShownElsewhere(id) else { return perform(.openTask(id)) }
            if replyTaskID == id { returnToComposer() } else { replyTaskID = id }
        case let .draft(prompt):
            draft.insertPrompt(prompt)
            returnToComposer()
        case .useNewWorktree:
            if let project = selectedProject { draft.setStartsInNewWorktree(true, projectID: project.id) }
            returnToComposer()
        case let .chooseProject(id):
            replyTaskID = nil
            if let project = projects.first(where: { $0.id == id }) {
                NewTaskDestination.select(project, draft: draft)
            }
            returnToComposer()
        case .chooseChat:
            replyTaskID = nil
            draft.chooseChat()
            returnToComposer()
        case let .openSchedule(id):
            activity.onOpenSchedule(id)
        case let .openEvent(event):
            activity.onOpenEvent(event)
        }
    }
}

struct NewTaskHomeNoticeLine: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let notices: () -> [NewTaskHomeNotice]

    var body: some View {
        let notices = notices()
        if !notices.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                    .foregroundStyle(.warningTint)
                Text(notices.map(\.text).joined(separator: " · "))
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .help(notices.map(\.text).joined(separator: "\n"))
            .accessibilityElement(children: .combine)
        }
    }
}

struct NewTaskHeroTitle<Destination: View>: View {
    let kind: NewTaskHeroTitleKind
    var onClearProject: (() -> Void)? = nil
    @ViewBuilder let destination: () -> Destination
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.newTaskHostPicker) private var hostPicker

    var body: some View {
        VStack(spacing: 8) {
            title
            if let hostPicker { NewTaskHostPicker(context: hostPicker) }
        }
    }

    private var title: some View {
        let parts = kind.parts
        return ViewThatFits(in: .horizontal) {
            line(parts, size: 28)
            line(parts, size: 22)
            VStack(spacing: 2) {
                if !parts.before.isEmpty { text(parts.before, size: 22) }
                line((before: "", project: parts.project, after: parts.after), size: 22)
            }
            VStack(spacing: 2) {
                if !parts.before.isEmpty { text(parts.before, size: 22) }
                if parts.after.isEmpty {
                    line((before: "", project: parts.project, after: ""), size: 22)
                } else {
                    if let project = parts.project { projectMenu(project, size: 22) }
                    line((before: "", project: nil, after: parts.after), size: 22)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind.sentence)
        .accessibilityAddTraits(.isHeader)
    }

    private func line(_ parts: (before: String, project: String?, after: String), size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !parts.before.isEmpty { text(parts.before, size: size) }
            if let project = parts.project { projectMenu(project, size: size) }
            if !parts.after.isEmpty { text(parts.after, size: size) }
            clearButton(size: size)
        }
    }

    @ViewBuilder
    private func clearButton(size: CGFloat) -> some View {
        if kind.parts.project != nil, let onClearProject {
            NewTaskProjectClearButton(size: size * interfaceScale, onClear: onClearProject)
                .padding(.leading, 4)
        }
    }

    private func text(_ value: String, size: CGFloat) -> some View {
        Text(value)
            .font(.system(size: size * interfaceScale, weight: .semibold))
            .tracking(-0.45)
            .lineLimit(1)
            .fixedSize()
    }

    private func projectMenu(_ name: String, size: CGFloat) -> some View {
        NewTaskProjectNameMenu(name: name, size: size * interfaceScale, items: destination)
    }
}

private struct NewTaskProjectNameMenu<Items: View>: View {
    let name: String
    let size: CGFloat
    @ViewBuilder let items: () -> Items
    @State private var isHovering = false

    var body: some View {
        Menu {
            items()
        } label: {
            Text(name)
                .font(.system(size: size, weight: .semibold))
                .tracking(-0.45)
                .foregroundStyle(isHovering ? Color.primary : Color.primary.opacity(0.88))
                .lineLimit(1)
                .padding(.bottom, max(2, size * 0.08))
                .overlay(alignment: .bottom) {
                    NewTaskDottedLine()
                        .stroke(ParityTheme.text2.opacity(isHovering ? 0.9 : 0.6),
                                style: StrokeStyle(lineWidth: max(1, size / 18), lineCap: .round,
                                                   dash: [max(1, size / 18), max(3, size / 7)]))
                        .frame(height: max(1, size / 18))
                }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(L10n.string("Project"))
        .accessibilityLabel(L10n.string("Project"))
        .accessibilityValue(name)
    }
}

private struct NewTaskProjectClearButton: View {
    let size: CGFloat
    let onClear: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onClear) {
            Image(systemName: "xmark")
                .font(.system(size: max(10, size * 0.42), weight: .semibold))
                .foregroundStyle(isHovering ? Color.primary : ParityTheme.text2)
                .frame(width: max(18, size * 0.72), height: max(18, size * 0.72))
                .background(isHovering ? ParityTheme.hoverFill : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .centeredOnCapHeight(ofTextSize: size)
        .help(L10n.string("Switch to chat"))
        .accessibilityLabel(L10n.string("Switch to chat"))
    }
}

private struct NewTaskParentBadge: View {
    let title: String
    let onClear: () -> Void
    @State private var isHoveringClear = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
            Text(L10n.format("Nested under %@", title))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5 * interfaceScale, weight: .semibold))
                    .foregroundStyle(isHoveringClear ? Color.primary : ParityTheme.text2)
                    .frame(width: 16, height: 16)
                    .background(isHoveringClear ? ParityTheme.hoverFill : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .onHover { isHoveringClear = $0 }
            .help(L10n.string("Clear parent task"))
            .accessibilityLabel(L10n.string("Clear parent task"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(ParityTheme.subtleFill, in: Capsule())
        .frame(maxWidth: 420 * interfaceScale)
    }
}

private struct NewTaskDottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

struct NewTaskDestinationButton<Items: View>: View {
    let title: String
    let systemName: String
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            ParityComposerControl(title: title, systemName: systemName, showsChevron: true)
        }
        .menuStyle(.borderlessButton)
        .parityPointer()
        .fixedSize()
        .help(title)
        .accessibilityLabel(L10n.string("Project"))
        .accessibilityValue(title)
    }
}

enum NewTaskDestination {
    @MainActor
    static func project(for draft: NewTaskDraft, in projects: [Project]) -> Project? {
        if let id = draft.projectID, let match = projects.first(where: { $0.id == id }) { return match }
        guard let workspaceURL = draft.workspaceURL else { return nil }
        return projects.first { $0.contains(root: workspaceURL) }
    }

    @MainActor
    static func select(_ project: Project, draft: NewTaskDraft) {
        draft.choose(project)
    }

    @MainActor
    static func chooseFolder(draft: NewTaskDraft, projects: [Project]) {
        guard let selectedURL = askForFolder() else { return }
        draft.parentTask = nil
        draft.workspaceURL = selectedURL
        draft.projectID = projects.first { $0.contains(root: selectedURL) }?.id
    }

    @MainActor
    static func askForFolder(prompt: String = L10n.string("Choose project")) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
    }
}

struct NewTaskDestinationMenuItems: View {
    @Bindable var draft: NewTaskDraft
    let projects: [Project]

    var body: some View {
        Button(L10n.string("Choose folder…")) {
            NewTaskDestination.chooseFolder(draft: draft, projects: projects)
        }
        Button {
            draft.chooseChat()
        } label: {
            if draft.startsChat {
                Label(L10n.string("Chat (no project)"), systemImage: "checkmark")
            } else {
                Text(L10n.string("Chat (no project)"))
            }
        }
        if !projects.isEmpty {
            Divider()
            let current = NewTaskDestination.project(for: draft, in: projects)?.id
            ForEach(projects) { project in
                Button {
                    NewTaskDestination.select(project, draft: draft)
                } label: {
                    if project.id == current {
                        Label(project.name, systemImage: "checkmark")
                    } else {
                        Text(project.name)
                    }
                }
            }
        }
    }
}

private struct NewTaskAutomaticAccountLine: View {
    let assignment: AccountAssignment?
    let preview: () -> AccountAssignment?

    var body: some View {
        if let assignment = assignment ?? preview() {
            NewTaskAccountExplanation(line: assignment.accountName + " · " + assignment.reasonLine())
        }
    }
}

struct NewTaskAccountExplanation: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let line: String

    var body: some View {
        Text(line)
            .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(line)
    }
}

private struct NewTaskComposer: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletReportProblem) private var reportProblem
    @Environment(\.yardletSendFeedback) private var sendFeedback
    @Bindable var draft: NewTaskDraft
    let projects: [Project]
    @Bindable var runtimeSelections: RuntimeSelectionStore
    var connections: ProviderConnectionStore? = nil
    var models: NewTaskModelSource? = nil
    var accounts: NewTaskAccountSource? = nil
    let onShowHarnesses: () -> Void
    var onManageAccounts: ((HarnessKind) -> Void)? = nil
    var onAddAccount: ((HarnessKind) -> Void)? = nil
    var onConnectAccount: ((AccountChoice) -> Void)? = nil
    let onCreate: (NewTaskDraft.Submission) async throws -> SessionRecord?
    var onReadCommands: ((URL, URL, ProviderConnection?) async throws -> [ProviderComposerCommand])? = nil
    let isInRepository: Bool
    var isPromptFocused: FocusState<Bool>.Binding
    let onTab: () -> Bool
    var showsDestination = false
    @Environment(\.composerOpensDown) private var composerOpensDown
    @Environment(\.homeRecipients) private var recipients
    @State private var commands: [ProviderComposerCommand] = []
    @State private var commandSearch = ""
    @State private var commandError: String?
    @State private var isLoadingCommands = false
    @State private var addMenuPage: AddMenuPage?
    @State private var addMenuOpenedFromKeyboard = false
    @State private var showsTypedCommands = false
    @State private var commandLoad: Task<Void, Never>?
    @State private var commandRequestID: UUID?
    @State private var hasReadCommandCatalog = false
    @State private var startingAccount: AccountAssignment?

    private var availableHarnesses: [HarnessDescriptor] {
        runtimeSelections.newTaskDescriptors
    }
    private var availableHarnessIDs: [String] {
        availableHarnesses.map(\.id.rawValue)
    }
    private var runtimeURL: URL? {
        draft.harness.flatMap { runtimeSelections.knownURL(for: $0) }
    }
    private var sendsToRecipient: Bool {
        showsDestination && (recipients?.chosen ?? .newTask) != .newTask
    }

    private var canStart: Bool {
        guard sendsToRecipient else { return canCreate }
        return recipients?.canDeliver(draft.text, carriesFiles: !draft.attachments.isEmpty) == true
    }

    private var canCreate: Bool {
        guard draft.canCreate(runtimeURL: runtimeURL) else { return false }
        guard let harness = draft.harness, let connections else { return true }
        return connections.canStartNewTask(on: harness)
    }

    private var accountNeedingSignIn: AccountChoice? {
        guard let harness = draft.harness, let connections, runtimeURL != nil, !startsOnAutomaticAccount,
              let choice = connections.choices(for: [harness]).first(where: { $0.connection?.id == connections.selection[harness] }),
              choice.snapshot?.state == .signedOut,
              AccountListProjection.offersConnect(choice, mode: .newTask(harness)) else { return nil }
        return choice
    }

    private var startsOnAutomaticAccount: Bool {
        guard let harness = draft.harness else { return false }
        return connections?.startsNewTasksAutomatically(for: harness) == true
    }

    private var chosenModel: String? {
        draft.harness.flatMap { harness in
            draft.modelChoices[harness].flatMap { AppModel.modelOption($0.providerOptions(for: harness), harness: harness) }
        }
    }

    private struct ModelSettingsContext: Equatable {
        let harness: HarnessKind
        let connection: ProviderConnection?
        let workspace: URL?
    }

    private var modelSettingsContext: ModelSettingsContext? {
        draft.harness.map { ModelSettingsContext(harness: $0, connection: selectedConnection, workspace: draft.workspaceURL) }
    }

    private struct AccountForNewTask: Equatable {
        let connection: ProviderConnection?
        let isAutomatic: Bool
    }

    private var selectedConnection: ProviderConnection? {
        draft.harness.flatMap { connections?.selected(for: $0) }
    }

    private var sessionOptions: ComposerSessionOptions? {
        draft.harness.map { harness in
            ComposerSessionOptionsProjection.newTask(harness: harness, choice: draft.modelChoices[harness],
                catalogs: models?.catalogs, connection: selectedConnection, workspaceURL: draft.workspaceURL)
        }
    }

    @ViewBuilder private func sessionControls(_ placement: ComposerSessionControls.Placement) -> some View {
        if let harness = draft.harness, let options = sessionOptions {
            ComposerSessionControls(options: options, placement: placement, isDisabled: draft.isCreating,
                onChoose: { choose($0, for: harness) },
                onPrepare: {
                    guard let models, let runtimeURL = runtimeSelections.selectedURL(for: harness) else { return }
                    await models.load(harness, runtimeURL, selectedConnection, draft.workspaceURL)
                },
                shortensModelToFit: true)
        }
    }

    private func choose(_ choice: ComposerSessionChoice, for harness: HarnessKind) {
        guard let models,
              let chosen = NewTaskModelProjection.choosing(choice, harness: harness,
                  choice: draft.modelChoices[harness], catalogs: models.catalogs,
                  connection: selectedConnection, workspaceURL: draft.workspaceURL) else { return }
        draft.modelChoices[harness] = chosen
        draft.notice = nil
    }

    @discardableResult
    private func leaveUnofferedModel() -> Bool {
        guard let harness = draft.harness, let models, !startsOnAutomaticAccount else { return false }
        return draft.leaveUnofferedModel(of: harness, on: selectedConnection, catalogs: models.catalogs)
    }

    @ViewBuilder private var accountPicker: some View {
        if let connections, let harness = draft.harness {
                ProviderConnectionPicker(store: connections, harness: harness,
                    runtimeSelections: runtimeSelections,
                    onManage: { onManageAccounts?(harness) ?? onShowHarnesses() },
                    onAdd: { onAddAccount?(harness) ?? onShowHarnesses() },
                    onConnect: { onConnectAccount?($0) ?? onShowHarnesses() })
                    .fixedSize(horizontal: true, vertical: false)
            }
    }

    private var designModelPicker: some View {
        NewTaskModelPicker(
            draft: draft, harnesses: availableHarnesses.map(\.id), options: sessionOptions,
            runtimeSelections: runtimeSelections, connections: connections, models: models,
            accounts: connections.map { store in
                ModelPickerNewTaskAccounts(store: store, runtimeSelections: runtimeSelections,
                    onManage: { if let harness = draft.harness { onManageAccounts?(harness) ?? onShowHarnesses() } },
                    onAdd: { if let harness = draft.harness { onAddAccount?(harness) ?? onShowHarnesses() } },
                    onConnect: { onConnectAccount?($0) ?? onShowHarnesses() })
            },
            onChoose: { choose($0, for: $1) }, onShowHarnesses: onShowHarnesses)
    }

    var body: some View {
        ComposerEditor(
            draft: draft, placeholder: placeholder, metrics: .newTask,
            input: inputPolicy, mentionRoots: mentionRoots, commands: editorCommands,
            isCommandMenuOpen: addMenuPage == .commands, isMenuOpen: addMenuPage != nil,
            isFocused: isPromptFocused, onSubmit: create, onTab: onTab,
            onCommandQueryChange: { _, query in showsTypedCommands = query != nil }
        ) {
            if let connections, let harness = draft.harness, let limit = draft.planLimit(in: connections) {
                PlanLimitBanner(limit: limit, switchAccount: connections.alternative(to: limit, for: harness).map { other in
                    { connections.choose(other) }
                }) { create(allowing: limit) }
            }
        } chips: {
            EmptyView()
        } footer: {
            if sendsToRecipient, let recipients, let agent = recipients.unreachable {
                BotHomeUnreachableNotice(agent: agent, recipients: recipients)
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }
            if sendsToRecipient, !draft.attachments.isEmpty {
                Text(L10n.string("Files go only with a new task. Remove them to send this."))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.warningText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if draft.creationFailed {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label {
                        Text(draft.creationError ?? L10n.string("The task could not start. Your draft is still here."))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.badTint)
                    }
                    if let sendFeedback {
                        Button(L10n.string("Send problem report")) {
                            sendFeedback(.problem(surface: .home, harness: draft.harness, failure: .init(
                                kind: "taskStart"), message: draft.creationError))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(ParityTheme.accentText)
                        .parityPointer()
                    }
                    if let reportProblem {
                        Button(L10n.string("Report a Problem…")) {
                            reportProblem(harness: draft.harness, message: draft.creationError)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(ParityTheme.accentText)
                        .parityPointer()
                    }
                }
                .font(.yardlet(.caption, scale: interfaceScale))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if !sendsToRecipient && draft.harness != nil && runtimeURL == nil {
                homeGuidance("The selected harness is unavailable. Choose another harness or manage harnesses.",
                             action: "Manage harnesses", perform: onShowHarnesses)
            } else if !sendsToRecipient && availableHarnesses.isEmpty {
                homeGuidance("Connect a harness, such as Claude Code or Codex, to start a task.",
                             action: "Manage harnesses", prominent: true, perform: onShowHarnesses)
            }

            if !sendsToRecipient, let signIn = accountNeedingSignIn {
                homeGuidance(signIn.snapshot?.detail ?? ProviderSignIn.neededHere(signIn.harness), action: AccountConnectionPresentation.connectAction(for: signIn.harness)) {
                    onConnectAccount?(signIn) ?? onShowHarnesses()
                }
            }

            if !sendsToRecipient, startsOnAutomaticAccount, let harness = draft.harness, let accounts {
                NewTaskAutomaticAccountLine(assignment: startingAccount, preview: { accounts.preview(harness, chosenModel) })
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }

            NewTaskComposerControlRow {
                if !sendsToRecipient { addMenu }
                if showsDestination, let recipients {
                    BotHomeRecipientMenu(recipients: recipients, place: DesignHomeDestinationMenu.place(draft, projects),
                                         isChat: draft.startsChat) { NewTaskDestinationMenuItems(draft: draft, projects: projects) }
                } else if showsDestination {
                    DesignHomeDestinationMenu(draft: draft, projects: projects)
                }
                if !sendsToRecipient {
                    primaryRootMenu
                    worktreeMenu
                }
                if !availableHarnesses.isEmpty, !NewDesign.isOn { harnessMenu }
            } secondary: {
                if !NewDesign.isOn { accountPicker }
                sessionControls(.leading)
            } trailing: {
                if NewDesign.isOn { if !sendsToRecipient { designModelPicker } } else { sessionControls(.trailing) }
                startAction
            }
            .task(id: modelSettingsContext) {
                guard let context = modelSettingsContext, let models else { return }
                await models.catalogs.refreshDefaults(for: context.harness, connection: context.connection,
                                                      workspaceURL: context.workspace)
            }
        }
        .onChange(of: AccountForNewTask(connection: selectedConnection, isAutomatic: startsOnAutomaticAccount)) { _, account in
            let connection = account.connection
            draft.notice = nil
            guard let harness = draft.harness, let models, chosenModel != nil, !startsOnAutomaticAccount,
                  let runtimeURL else { return }
            leaveUnofferedModel()
            Task {
                await models.load(harness, runtimeURL, connection, draft.workspaceURL)
                leaveUnofferedModel()
            }
        }
        .onChange(of: commandContext) { _, _ in
            commandLoad?.cancel()
            commandRequestID = nil
            hasReadCommandCatalog = false
            commands = []
            commandError = nil
            isLoadingCommands = false
            if addMenuPage == .commands { addMenuPage = nil }
        }
        .onDisappear { commandRequestID = nil; commandLoad?.cancel() }
        .onChange(of: availableHarnessIDs, initial: true) { _, _ in
            draft.prepare(
                defaultProject: projects.first,
                availableHarnesses: availableHarnesses.map(\.id)
            )
        }
        .onChange(of: projects.map(\.id), initial: true) { _, _ in
            draft.dropUnavailableProject(visible: projects)
        }
        .onChange(of: accountNeedingSignIn == nil) { _, needsNone in
            if needsNone { draft.clearFailure() }
        }
    }

    private var placeholder: String {
        NewTaskComposerText.placeholder(harnessName: draft.harness?.displayName)
    }

    private var selectedProject: Project? {
        NewTaskDestination.project(for: draft, in: projects)
    }

    @ViewBuilder
    private var primaryRootMenu: some View {
        if let project = selectedProject, project.hasMultipleRoots {
            Menu {
                ForEach(project.roots, id: \.self) { root in
                    Button {
                        draft.workspaceURL = root
                    } label: {
                        if draft.workspaceURL.map({ Project.isSamePath($0, root) }) == true {
                            Label(root.lastPathComponent, systemImage: "checkmark")
                        } else {
                            Text(root.lastPathComponent)
                        }
                    }
                }
            } label: {
                ParityComposerControl(
                    title: draft.workspaceURL?.lastPathComponent ?? project.primaryRoot.lastPathComponent,
                    systemName: "location",
                    showsChevron: true
                )
            }
            .menuStyle(.borderlessButton)
            .parityPointer()
            .help(L10n.string("Primary folder"))
            .accessibilityLabel(L10n.string("Primary folder"))
            .accessibilityValue(draft.workspaceURL?.lastPathComponent ?? "")
            .frame(maxWidth: 160 * interfaceScale)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var startsInNewWorktree: Bool {
        isInRepository && draft.startsInNewWorktree(projectID: selectedProject?.id)
    }

    @ViewBuilder
    private var worktreeMenu: some View {
        if isInRepository, let project = selectedProject {
            Menu {
                Button {
                    draft.setStartsInNewWorktree(false, projectID: project.id)
                } label: {
                    if startsInNewWorktree {
                        Text(L10n.string("Work locally"))
                    } else {
                        Label(L10n.string("Work locally"), systemImage: "checkmark")
                    }
                }
                Button {
                    draft.setStartsInNewWorktree(true, projectID: project.id)
                } label: {
                    if startsInNewWorktree {
                        Label(L10n.string("New worktree"), systemImage: "checkmark")
                    } else {
                        Text(L10n.string("New worktree"))
                    }
                }
            } label: {
                ParityComposerControl(
                    title: L10n.string(startsInNewWorktree ? "New worktree" : "Local"),
                    systemName: startsInNewWorktree ? "arrow.triangle.branch" : "laptopcomputer",
                    showsChevron: true
                )
            }
            .menuStyle(.borderlessButton)
            .parityPointer()
            .help(L10n.string("Select where to run the task"))
            .accessibilityLabel(L10n.string("Where to run"))
            .accessibilityValue(L10n.string(startsInNewWorktree ? "New worktree" : "Local"))
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var harnessMenu: some View {
        NewTaskHarnessControl(harness: draft.harness) {
            if availableHarnesses.isEmpty {
                Text(L10n.string("No available harnesses"))
            } else {
                ForEach(availableHarnesses) { descriptor in
                    Button {
                        draft.harness = descriptor.id
                    } label: {
                        HarnessIdentityLabel(harness: descriptor.id)
                    }
                }
            }
            Divider()
            Button(L10n.string("Manage harnesses"), action: onShowHarnesses)
        }
    }

    private var startAction: some View {
        NewTaskStartControl(canStart: canStart, isStarting: draft.isCreating,
            commandMenuOpen: showsTypedCommands || addMenuPage != nil, onStart: create)
    }

    private func create() { create(allowing: nil) }

    private func create(allowing approval: PlanLimit?, saying pressed: String? = nil) {
        if sendsToRecipient {
            guard canStart else { return }
            if recipients?.deliver(draft.text, carriesFiles: !draft.attachments.isEmpty) == true { draft.text = "" }
            return
        }
        guard pressed != nil || canCreate else { return }
        if let arriving = draft.attaching.current {
            let words = pressed ?? draft.text
            Task { if await arriving.settled() { create(allowing: approval, saying: words) } }
            return
        }
        guard !draft.refusesAttachments(options: sessionOptions), !leaveUnofferedModel() else { return }
        guard let begun = draft.beginSubmission(runtimeURL: draft.harness.flatMap { runtimeSelections.selectedURL(for: $0) },
            connection: draft.harness.flatMap { connections?.selected(for: $0) },
            startsInNewWorktree: startsInNewWorktree, saying: pressed) else { return }
        let picksAccount = startsOnAutomaticAccount ? accounts?.pick : nil
        let model = chosenModel
        Task {
            var submission = begun
            submission.approvedLimit = approval
            if let picksAccount, let account = await picksAccount(submission.harness, model) {
                submission.connection = account.connection
                submission.accountAssignment = account.assignment
                startingAccount = account.assignment
            } else if picksAccount != nil, let refusal = accounts?.refusal(submission.harness, model) {
                draft.complete(submission, succeeded: false, error: refusal)
                return
            }
            defer { startingAccount = nil }
            do {
                let created = try await onCreate(submission)
                draft.complete(submission, succeeded: created != nil)
            } catch let limit as PlanLimit {
                draft.hold(submission, at: limit)
            } catch {
                draft.fail(submission, with: error)
            }
        }
    }

    private struct CommandContext: Equatable {
        let workspace: URL
        let runtime: URL
        let connection: ProviderConnection?
    }

    private var commandContext: CommandContext? {
        guard let harness = draft.harness, sessionOptions?.commands != nil, let workspace = draft.workspaceURL,
              let runtime = runtimeURL else { return nil }
        return CommandContext(workspace: workspace, runtime: runtime, connection: connections?.selected(for: harness))
    }

    private var editorCommands: ComposerEditorCommands? {
        guard commandContext != nil, onReadCommands != nil else { return nil }
        return ComposerEditorCommands(
            commands: commands, isLoading: isLoadingCommands, error: commandError, choose: insertCommand,
            textEdited: {
                guard !isLoadingCommands, !hasReadCommandCatalog else { return }
                loadCommands()
            })
    }

    private enum AddMenuPage { case additions, commands }

    @ViewBuilder private var addMenu: some View {
        if let input = inputPolicy, input.showsMentionControl {
            Button {
                addMenuOpenedFromKeyboard = ParityInteraction.currentEventIsKeyboard
                addMenuPage = .additions
            } label: {
                Image(systemName: "plus").font(.system(size: 12 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText).frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless).parityPointer()
            .accessibilityLabel(L10n.string("Add files and more"))
            .help(L10n.string("Add files and more · Type @ to mention a file"))
            .disabled(draft.isCreating)
            .popover(isPresented: Binding(get: { addMenuPage != nil }, set: { if !$0 { addMenuPage = nil } }),
                     arrowEdge: composerOpensDown ? .bottom : nil) {
                switch addMenuPage {
                case .commands?:
                    commandsPage
                default:
                    ComposerMenuList(
                        entries: ComposerPlusMenu.entries(carriesImages: input.carriesImages, connectors: nil,
                                                          actions: addMenuActions(input)),
                        highlightsFirstRow: addMenuOpenedFromKeyboard,
                        onDismiss: { addMenuPage = nil })
                }
            }
        }
    }

    private func addMenuActions(_ input: HarnessComposerInputPolicy) -> ComposerPlusMenu.Actions {
        ComposerPlusMenu.Actions(
            addFiles: {
                addMenuPage = nil
                if let chosen = ComposerFilePicker.chooseFiles(policy: input) { draft.add(chosen: chosen) }
            },
            addFolder: {
                addMenuPage = nil
                if let chosen = ComposerFilePicker.chooseFolders() { draft.add(chosen: chosen) }
            },
            openCommands: commandContext == nil || onReadCommands == nil ? nil : {
                commandSearch = ""
                addMenuPage = .commands
                loadCommands()
            },
            openConnectors: nil)
    }

    private var commandsPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            ComposerMenuBackHeader(title: L10n.string("Slash commands")) { addMenuPage = .additions }
            TextField(designPrompt: L10n.string("Search commands"), text: $commandSearch).textFieldStyle(.roundedBorder)
                .onSubmit {
                    if let command = ComposerCommands.matching(commands, query: commandSearch).first { insertCommand(command) }
                }
                .padding(.horizontal, 3)
            ComposerCommandPicker(commands: commands, query: commandSearch, isLoading: isLoadingCommands,
                                  error: commandError, onSelect: insertCommand)
        }
        .padding(5).frame(width: 340)
        .onMacShortcutExit { addMenuPage = nil }
    }

    private func loadCommands() {
        guard !isLoadingCommands, let context = commandContext, let onReadCommands else { return }
        isLoadingCommands = true
        hasReadCommandCatalog = true
        let requestID = UUID()
        commandRequestID = requestID
        commandError = nil
        commandLoad = Task { @MainActor in
            defer { if commandRequestID == requestID { isLoadingCommands = false } }
            do {
                let value = try await onReadCommands(context.workspace, context.runtime, context.connection)
                guard !Task.isCancelled, commandRequestID == requestID, commandContext == context else { return }
                commands = value
            } catch {
                guard !Task.isCancelled, commandRequestID == requestID, commandContext == context else { return }
                commandError = error.localizedDescription
            }
        }
    }

    private func insertCommand(_ command: ProviderComposerCommand) {
        addMenuPage = nil
        ComposerFieldEditor.insert(command, into: draft, isFocused: isPromptFocused)
    }

    private var inputPolicy: HarnessComposerInputPolicy? {
        sessionOptions?.input
    }

    private var mentionRoots: [URL] {
        guard let workspace = draft.workspaceURL else { return [] }
        let others = selectedProject.map { project in
            project.contains(root: workspace) ? project.roots.filter { !Project.isSamePath($0, workspace) } : []
        } ?? []
        return [workspace] + others
    }

    private func homeGuidance(_ message: String, action: String, prominent: Bool = false,
                              perform: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(L10n.string(message)).foregroundStyle(.secondaryText)
                guidanceButton(action, prominent: prominent, perform: perform)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.string(message)).foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                guidanceButton(action, prominent: prominent, perform: perform)
            }
        }
        .font(.parity(.control, scale: interfaceScale))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.bottom, 12)
    }

    @ViewBuilder
    private func guidanceButton(_ title: String, prominent: Bool, perform: @escaping () -> Void) -> some View {
        if prominent {
            Button(L10n.string(title), action: perform).parityProminentButton().parityPointer()
        } else {
            Button(L10n.string(title), action: perform).parityPointer()
        }
    }
}
