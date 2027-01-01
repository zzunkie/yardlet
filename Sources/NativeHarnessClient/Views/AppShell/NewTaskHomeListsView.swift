import AppKit
import SwiftUI

struct NewTaskHomeLists: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.self) private var environment
    enum Part: Hashable {
        case projects
        case folder
        case desk
    }

    let part: Part
    let folder: URL?
    let startsChat: Bool
    let canUseWorktree: Bool
    let startsInNewWorktree: Bool
    let git: NewTaskFolderGitState
    let activity: NewTaskHomeActivity
    let rowLimit: Int
    var columns = 1
    var selectedProjectID: UUID?
    var replyTaskID: UUID?
    var recentSessions: [SessionRecord] = []
    var projectName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    var onImportConversation: (() -> Void)? = nil
    var onImportFromOtherApps: (() -> Void)? = nil
    var onSelectSession: (SessionRecord) -> Void = { _ in }
    let onAction: (NewTaskHomeAction) -> Void
    @Binding var keyboard: NewTaskHomeListKeyboard
    var focus: FocusState<Part?>.Binding
    let onListed: (Part, [NewTaskHomeListKeyboard.Entry]) -> Void
    let onReturnToComposer: () -> Void
    var readFolderGit: @Sendable (URL) async -> NewTaskFolderGitState = { await NewTaskFolderGitState.read($0) }
    var readLeftWork: @Sendable (URL) async -> GitLeftWork? = { await GitLeftWork.read($0) }
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var onFacts: ((NewTaskHomeProjectFacts) -> Void)? = nil

    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @State private var expanded: Set<NewTaskHomeSection> = []
    @State private var places: [String] = []
    @State private var projectGit: [UUID: NewTaskFolderGitState] = [:]
    @State private var leftWork: [UUID: GitLeftWork] = [:]
    @State private var screenID = UUID()

    private func pullRequest(_ id: UUID) -> TaskPullRequest? { pullRequests?.pullRequest(for: id) }

    private var idleCandidates: [(project: Project, latest: SessionRecord)] {
        NewTaskHomeListsProjection.idleCandidates(groups: activity.groups, details: activity.details,
                                                  shellBusy: activity.shellBusy, now: activity.now)
    }

    private var idleProjects: [NewTaskIdleProject] {
        NewTaskHomeListsProjection.idleProjects(
            groups: activity.groups, details: activity.details, shellBusy: activity.shellBusy,
            work: { leftWork[$0] }, pullRequest: pullRequest, stoppedSchedules: activity.stoppedSchedules,
            isSuggestionOpen: activity.isSuggestionOpen, latestTurn: activity.latestTurn, now: activity.now)
    }

    private func summaries(leaving idle: [NewTaskIdleProject]) -> [NewTaskProjectSummary] {
        NewTaskHomeListsProjection.keepingPlaces(places, of: NewTaskHomeListsProjection.projectSummaries(
            groups: activity.groups, chats: activity.chats, details: activity.details,
            shellBusy: activity.shellBusy, pullRequest: pullRequest, schedules: activity.schedules,
            isSuggestionOpen: activity.isSuggestionOpen, agents: activity.agents, answerLine: activity.answerLine,
            latestTurn: activity.latestTurn, leaving: Set(idle.map(\.id)), now: activity.now))
    }

    private var folderRows: [NewTaskFolderRow] {
        NewTaskHomeListsProjection.folderRows(
            folder: folder, startsChat: startsChat, isInRepository: canUseWorktree,
            startsInNewWorktree: startsInNewWorktree, git: git, sessions: activity.sessions,
            details: activity.details, shellBusy: activity.shellBusy, pullRequest: pullRequest)
        .filter(\.isOfferedOnHome)
    }

    private var pullRequestTargets: [TaskPullRequestTarget] {
        NewTaskHomeListsProjection.pullRequestCandidates(folder: startsChat ? nil : folder, sessions: activity.sessions,
                                                         idle: idleCandidates.map(\.latest))
            .map { TaskPullRequestTarget(session: $0) }
    }

    private func isChosen(_ summary: NewTaskProjectSummary) -> Bool {
        Layout.isChosen(summary, selectedProjectID: selectedProjectID, startsChat: startsChat)
    }

    private typealias Layout = NewTaskHomeListsLayout

    private func layout(_ summaries: [NewTaskProjectSummary], idle: [NewTaskIdleProject] = []) -> Layout {
        guard part == .projects else { return Layout(folderRows: Array(folderRows.prefix(Layout.folderLines))) }
        return Layout.projects(summaries, idle: idle, expanded: expanded, rowLimit: rowLimit, columns: columns,
                               isChosen: isChosen)
    }

    var body: some View {
        let idle = part == .projects ? idleProjects : []
        let summaries = part == .projects ? summaries(leaving: idle) : []
        let layout = layout(summaries, idle: idle)

        Group {
            switch part {
            case .folder:
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(layout.folderRows) { row in
                        NewTaskHomeRow(isHighlighted: isHighlighted(.row(.folder, row.id)),
                                       action: { onAction(row.action) }) {
                            folderRow(row)
                        }
                    }
                }
            case .desk:
                EmptyView()
            case .projects:
                if summaries.isEmpty && idle.isEmpty {
                    if !recentSessions.isEmpty {
                        recentTasks
                    } else if let importAction {
                        importButton(importAction)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        columns(layout)
                        if layout.hiddenProjects > 0 || layout.showsAllProjects {
                            NewTaskHomeRow(isHighlighted: isHighlighted(.toggle(.moreProjects)), showsChevron: false,
                                           action: { toggle(.moreProjects) }) {
                                Text(layout.showsAllProjects ? L10n.string("Show less")
                                     : L10n.format("Show %lld more", layout.hiddenProjects))
                                    .font(.system(size: 12 * interfaceScale))
                                    .foregroundStyle(.secondaryText)
                            }
                        }
                    }
                    .task(id: summaries.compactMap(\.project?.primaryRoot)) { await readGit(of: summaries) }
                }
            }
        }
        .task(id: part == .projects ? idleCandidates.map(\.project.primaryRoot) : []) {
            guard part == .projects else { return }
            await readLeftWork(of: idleCandidates.map(\.project))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable(!layout.entries.isEmpty, interactions: .edit)
        .focused(focus, equals: part)
        .focusEffectDisabled()
        .onMacKeyPress(.previousItem) { handle(.up, layout: layout) }
        .onMacKeyPress(.nextItem) { handle(.down, layout: layout) }
        .onMacKeyPress(.chooseItem) { handle(.return, layout: layout) }
        .onKeyPress { press in
            guard MacShortcut.nextGroup.matches(press) || MacShortcut.previousGroup.matches(press) else { return .ignored }
            return handle(.tab, layout: layout)
        }
        .onChange(of: layout.entries, initial: true) { _, entries in onListed(part, entries) }
        .onChange(of: NewTaskHomeProjectFacts(summaries: summaries, idle: idle), initial: true) { _, facts in
            if part == .projects { onFacts?(facts) }
        }
        .onChange(of: summaries.map(\.id), initial: true) { _, ids in
            places = NewTaskHomeListsProjection.places(places, listing: ids)
        }
        .task(id: part == .projects ? pullRequestTargets : []) {
            guard part == .projects else { return }
            pullRequests?.showHome(pullRequestTargets, screen: screenID)
        }
        .onDisappear { if part == .projects { pullRequests?.showHome([], screen: screenID) } }
    }

    private func columns(_ layout: Layout) -> some View {
        let count = max(1, columns)
        let items = layout.items
        return HStack(alignment: .top, spacing: NewTaskHomeLayout.columnSpacing) {
            ForEach(0..<count, id: \.self) { column in
                VStack(alignment: .leading, spacing: 34) {
                    ForEach(Array(items.enumerated()).filter { $0.offset % count == column }, id: \.element.id) { item in
                        switch item.element {
                        case let .project(project): panel(project)
                        case let .idle(idle): idlePanel(idle)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private func readGit(of summaries: [NewTaskProjectSummary]) async {
        for project in summaries.compactMap(\.project) where projectGit[project.id] == nil {
            let state = await readFolderGit(project.primaryRoot)
            guard !Task.isCancelled else { return }
            projectGit[project.id] = state
        }
    }

    private func readLeftWork(of projects: [Project]) async {
        for project in projects where leftWork[project.id] == nil {
            let work = await readLeftWork(project.primaryRoot)
            guard !Task.isCancelled else { return }
            leftWork[project.id] = work ?? GitLeftWork()
        }
    }

    private func idlePanel(_ idle: Layout.Idle) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 16)
                Text(L10n.string("Left for a while"))
                    .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(idle.projects) { project in
                NewTaskHomeRow(isHighlighted: isHighlighted(.row(.idle, project.id.uuidString)),
                               markRead: activity.onSetAside.map { setAside in { setAside(project.id, project.lastActive) } },
                               markReadLabel: L10n.string("Dismiss until it is active again"), action: {
                    if NSEvent.modifierFlags.contains(.command), let pr = project.pullRequests.first {
                        openURL(pr.pullRequest.url)
                    } else {
                        onAction(Layout.action(project, opens: (NSApp.currentEvent?.clickCount ?? 1) > 1))
                    }
                }) {
                    idleLine(project)
                }
                .help(L10n.format("Start a task in %@", project.project.name) + "\n"
                      + L10n.format("Double-click to open “%@”", project.latestTask.title))
            }
            if idle.hidden > 0 || idle.isExpanded {
                NewTaskHomeRow(isHighlighted: isHighlighted(.toggle(.idle)), showsChevron: false,
                               action: { toggle(.idle) }) {
                    Text(idle.isExpanded ? L10n.string("Show less") : L10n.format("Show %lld more", idle.hidden))
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .padding(.leading, 23)
                }
            }
        }
    }

    private func idleLine(_ idle: NewTaskIdleProject) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "folder")
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    Text(idle.project.name)
                        .font(.system(size: 13 * interfaceScale, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    NewTaskHomeTime(date: idle.lastActive)
                }
                Text(idle.workLeft.joined(separator: " · "))
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.vertical, 5)
    }

    private func panel(_ panel: Layout.Panel) -> some View {
        let summary = panel.summary
        let section = panel.section
        return VStack(alignment: .leading, spacing: 1) {
            NewTaskHomeRow(isHighlighted: isHighlighted(.row(section, NewTaskHomeListKeyboard.headerID)),
                           showsChevron: false, action: {
                if NSEvent.modifierFlags.contains(.command), let pr = summary.pullRequests.first {
                    openURL(pr.pullRequest.url)
                } else {
                    onAction(Layout.choose(summary))
                }
            }) {
                header(summary, isChosen: panel.isChosen)
            }
            .help(Layout.chooseHelp(summary))
            .accessibilityValue(panel.isChosen ? L10n.string("New tasks start here") : "")
            Rectangle()
                .fill(ParityTheme.separator.opacity(0.7))
                .frame(height: 1)
                .padding(.horizontal, 10)
                .padding(.bottom, 3)
            ForEach(panel.tasks) { task in
                let answers = Layout.answersInPlace(task)
                NewTaskHomeRow(isHighlighted: isHighlighted(.row(section, task.id.uuidString)),
                               isAnswering: replyTaskID == task.id,
                               symbol: answers ? "arrowshape.turn.up.left" : "chevron.right",
                               markRead: Layout.canMarkRead(task) ? { activity.onMarkRead([task.id]) } : nil,
                               action: {
                    if NSEvent.modifierFlags.contains(.command), let pr = pullRequest(task.id), pr.hasState {
                        openURL(pr.url)
                    } else {
                        onAction(Layout.action(task, opens: (NSApp.currentEvent?.clickCount ?? 1) > 1))
                    }
                }) {
                    taskLine(task)
                }
                .accessibilityAddTraits(replyTaskID == task.id ? .isSelected : [])
            }
            ForEach(panel.upcoming) { row in
                NewTaskHomeRow(isHighlighted: isHighlighted(.row(section, row.id)),
                               action: { onAction(Layout.action(row)) }) {
                    upcomingLine(row)
                }
            }
            if panel.hidden > 0 || panel.isExpanded {
                NewTaskHomeRow(isHighlighted: isHighlighted(.toggle(section)), showsChevron: false,
                               action: { toggle(section) }) {
                    Text(panel.isExpanded ? L10n.string("Show less") : L10n.format("Show %lld more", panel.hidden))
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .padding(.leading, 23)
                }
            }
        }
    }

    private func header(_ summary: NewTaskProjectSummary, isChosen: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: summary.project == nil ? "bubble.left" : "folder.fill")
                .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                .foregroundStyle(isChosen ? AnyShapeStyle(ParityTheme.accent) : AnyShapeStyle.secondaryText)
                .frame(width: 16)
                .centeredOnCapHeight(ofTextSize: ParityType.body.size * interfaceScale)
            Text(summary.name)
                .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(isChosen ? AnyShapeStyle(ParityTheme.accentText) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .layoutPriority(1)
            if let facts = facts(summary, isChosen: isChosen) {
                Text(facts)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if let first = summary.pullRequests.first {
                pill(first)
                    .centeredOnCapHeight(ofTextSize: ParityType.body.size * interfaceScale)
                if summary.pullRequests.count > 1 {
                    Text(verbatim: "+\(summary.pullRequests.count - 1)")
                        .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                        .fixedSize()
                        .help(summary.pullRequests.dropFirst().map { "#\($0.pullRequest.number) \($0.pill.title)" }
                            .joined(separator: "\n"))
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func facts(_ summary: NewTaskProjectSummary, isChosen: Bool) -> String? {
        let state = summary.project.flatMap { project in
            isChosen && folder.map({ Project.isSamePath($0, project.primaryRoot) }) == true ? git : projectGit[project.id]
        }
        return Layout.facts(summary, git: state)
    }

    @ViewBuilder
    private func taskLine(_ task: NewTaskProjectTask) -> some View {
        switch task {
        case let .attention(row) where row.waitsOnPerson:
            let status = row.status == .awaitingApproval ? row.status.asking(activity.requestLine(row.session)) : row.status
            let tint: Color = switch status {
            case .awaitingApproval: .successTint
            case .failed: .badTint
            default: .warningTint
            }
            SidebarTaskStatusView(status: status)
                .accessibilityHidden(true)
            Text(status.homeName)
                .font(.system(size: 12 * interfaceScale, weight: .semibold))
                .foregroundStyle(ThemeContrast.readableTint(tint, over: ThemeSurface.canvas.resolve(in: environment), in: environment))
                .lineLimit(1)
                .fixedSize()
            taskName(row.session, weight: .medium)
            if let detail = row.status.homeDetail {
                Text(detail)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
            }
            pullRequestNumber(row.session)
            Spacer(minLength: 8)
            NewTaskHomeTime(date: row.session.updatedAt)
        case let .attention(row):
            SidebarTaskStatusView(status: row.status)
                .accessibilityHidden(true)
            withAnswer(row.answerLine) {
                taskName(row.session, weight: .semibold)
                pullRequestNumber(row.session)
                Spacer(minLength: 8)
                NewTaskHomeTime(date: row.session.updatedAt)
            }
        case let .running(row):
            SidebarTaskStatusView(status: .running)
                .accessibilityHidden(true)
            taskName(row.session, weight: .medium)
            if row.subtasks > 0 {
                Text(row.subtasks == 1 ? L10n.string("1 subtask") : L10n.format("%lld subtasks", row.subtasks))
                    .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                    .foregroundStyle(.secondaryText)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .fixedSize()
            }
            Spacer(minLength: 8)
            NewTaskHomeElapsed(since: row.since)
        case let .recent(session, answerLine):
            Color.clear.frame(width: 14, height: 14)
            withAnswer(answerLine) {
                taskName(session, weight: .regular)
                pullRequestNumber(session)
                Spacer(minLength: 8)
                NewTaskHomeTime(date: session.updatedAt)
            }
        }
    }

    private func withAnswer<Line: View>(_ answer: String?, @ViewBuilder line: () -> Line) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) { line() }
            if let answer {
                Text(answer)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 21)
            }
        }
        .padding(.vertical, answer == nil ? 0 : 5)
    }

    @ViewBuilder
    private func upcomingLine(_ row: NewTaskUpcomingRow) -> some View {
        switch row {
        case let .schedule(schedule, nextRun):
            Image(systemName: "clock")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 14, height: 14)
            HarnessIdentityIcon(harness: schedule.destination.harness, size: 14)
                .accessibilityLabel(schedule.destination.harness.displayName)
            Text(schedule.name)
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            Text(Layout.nextRunText(nextRun, now: activity.now))
                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .fixedSize()
        case let .suggestion(suggestion, task):
            Image(systemName: "lightbulb")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 14, height: 14)
            Text(suggestion.title)
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Text(L10n.format("Suggested in %@", task.title))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private func folderRow(_ row: NewTaskFolderRow) -> some View {
        Image(systemName: row.systemImage)
            .font(.system(size: 10.5 * interfaceScale, weight: .medium))
            .foregroundStyle(row.tint)
            .frame(width: 14, height: 14)
        Text(row.title)
            .foregroundStyle(.primary)
            .font(.system(size: 13 * interfaceScale))
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
        if let detail = row.detail {
            Text(detail)
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
        }
        Spacer(minLength: 8)
    }

    private func taskName(_ session: SessionRecord, weight: Font.Weight) -> some View {
        HStack(spacing: 7) {
            HarnessIdentityIcon(harness: session.harness, size: 14)
                .accessibilityHidden(false)
                .accessibilityLabel(session.harness.displayName)
            Text(session.title)
                .foregroundStyle(.primary)
                .font(.system(size: 13 * interfaceScale, weight: weight))
                .lineLimit(1)
        }
        .layoutPriority(1)
    }

    @ViewBuilder
    private func pullRequestNumber(_ session: SessionRecord) -> some View {
        if let pr = pullRequests?.pullRequest(for: session.id), pr.hasState {
            Text(verbatim: "#\(pr.number)")
                .font(.system(size: 12 * interfaceScale).monospacedDigit())
                .foregroundStyle(.secondaryText)
                .fixedSize()
        }
    }

    private func pill(_ row: NewTaskPullRequestRow) -> some View {
        let pill = row.pill
        return HStack(spacing: 4) {
            Text(verbatim: "#\(row.pullRequest.number)").monospacedDigit()
            Text(pill.title)
        }
        .font(.parity(.caption, weight: .medium, scale: interfaceScale))
        .foregroundStyle(TaskPullRequestBadgeView.color(pill.tone))
        .padding(.horizontal, 6)
        .frame(height: 18 * interfaceScale)
        .background(TaskPullRequestBadgeView.color(pill.tone).opacity(0.12), in: Capsule())
        .fixedSize()
        .help(row.pullRequest.url.absoluteString)
    }

    private var importAction: (title: String, help: String, perform: () -> Void)? {
        if let onImportFromOtherApps {
            return (L10n.string("Import Conversations from Other Apps…"),
                    L10n.string("Bring in the conversations open in the Claude and Codex apps."), onImportFromOtherApps)
        }
        if let onImportConversation {
            return (L10n.string("Import conversation…"),
                    L10n.string("Continue a conversation started in another app or CLI."), onImportConversation)
        }
        return nil
    }

    private func importButton(_ action: (title: String, help: String, perform: () -> Void)) -> some View {
        Button(action: action.perform) {
            Label(action.title, systemImage: "square.and.arrow.down")
                .font(.parity(.control, scale: interfaceScale))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(ParityTheme.accentText)
        .parityPointer()
        .help(action.help)
        .padding(.horizontal, 10)
    }

    private var recentTasks: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                ParitySectionTitle(title: L10n.string("Recent tasks"))
                if let onImportConversation {
                    Button(L10n.string("Import conversation…"), action: onImportConversation)
                        .buttonStyle(.borderless)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .help(L10n.string("Continue a conversation started in another app or CLI."))
                }
                if let onImportFromOtherApps {
                    Button(L10n.string("Import Conversations from Other Apps…"), action: onImportFromOtherApps)
                        .buttonStyle(.borderless)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .help(L10n.string("Bring in the conversations open in the Claude and Codex apps."))
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            ForEach(recentSessions) { session in
                RecentTaskButton(session: session, projectName: projectName(session)) {
                    onSelectSession(session)
                }
            }
        }
    }

    private func isHighlighted(_ entry: NewTaskHomeListKeyboard.Entry) -> Bool {
        focus.wrappedValue == part && keyboard.highlightedEntry == entry
    }

    private func toggle(_ section: NewTaskHomeSection) {
        if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
    }

    private func handle(_ key: NewTaskHomeListKeyboard.Key, layout: Layout) -> KeyPress.Result {
        switch keyboard.press(key) {
        case .handled:
            if let entry = keyboard.highlightedEntry, entry.part != part { focus.wrappedValue = entry.part }
            return .handled
        case .ignored: return .ignored
        case .returnToComposer:
            onReturnToComposer()
            return .handled
        case let .perform(entry):
            switch entry {
            case let .toggle(section):
                toggle(section)
            case let .row(section, id):
                guard let action = action(section: section, id: id, layout: layout) else { return .ignored }
                onAction(action)
            }
            return .handled
        }
    }

    private func action(section: NewTaskHomeSection, id: String, layout: Layout) -> NewTaskHomeAction? {
        switch section {
        case .folder:
            return layout.folderRows.first { $0.id == id }?.action
        case .moreProjects, .desk:
            return nil
        case .idle:
            return layout.idle?.projects.first { $0.id.uuidString == id }.map { Layout.action($0, opens: false) }
        case let .project(projectID):
            guard let panel = layout.panels.first(where: { $0.summary.id == projectID }) else { return nil }
            if id == NewTaskHomeListKeyboard.headerID { return Layout.choose(panel.summary) }
            if let task = panel.tasks.first(where: { $0.id.uuidString == id }) {
                return Layout.action(task, opens: task.id == replyTaskID)
            }
            return panel.upcoming.first { $0.id == id }.map(Layout.action)
        }
    }
}

extension NewTaskHomeListKeyboard.Entry {
    var part: NewTaskHomeLists.Part {
        switch self {
        case .row(.folder, _), .toggle(.folder): .folder
        case .row(.desk, _), .toggle(.desk): .desk
        default: .projects
        }
    }
}

private extension NewTaskFolderRow {
    var tint: Color {
        switch self {
        case .waiting(_, .approval): .successTint
        case .waiting(_, .input): .warningTint
        case .runningHere: .warningTint
        case .failingChecks: .badTint
        case .continueBranch, .resume: ParityTheme.text2
        }
    }
}

struct NewTaskHomeTime: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let date: Date

    var body: some View {
        Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
            .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
            .foregroundStyle(.secondaryText)
            .lineLimit(1)
            .fixedSize()
    }
}

struct NewTaskHomeElapsed: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 60)) { context in
            Text(L10n.format("%@ so far", Self.duration(from: since, to: context.date)))
                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .fixedSize()
        }
    }

    static func duration(from start: Date, to end: Date) -> String {
        NewTaskHomeListsLayout.duration(from: start, to: end)
    }
}

struct NewTaskHomeRow<Content: View>: View {
    var isHighlighted = false
    var isAnswering = false
    var showsChevron = true
    var symbol = "chevron.right"
    var markRead: (() -> Void)? = nil
    var markReadLabel = L10n.string("Mark task as read")
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let revealsSymbol = (isHovering || isHighlighted || isAnswering) && !(isHovering && markRead != nil)
        ZStack(alignment: .trailing) {
            Button(action: action) {
                HStack(spacing: 7) {
                    content
                    if showsChevron {
                        Image(systemName: symbol)
                            .font(.yardlet(.caption2, scale: interfaceScale).weight(.semibold))
                            .foregroundStyle(isAnswering ? AnyShapeStyle(ParityTheme.accent) : AnyShapeStyle.secondaryText)
                            .opacity(revealsSymbol ? 1 : 0)
                            .animation(ParityMotion.easeOut(reduceMotion: reduceMotion, duration: 0.1), value: revealsSymbol)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 32 * interfaceScale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .parityPointer()

            if isHovering, let markRead {
                Button(action: markRead) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9 * interfaceScale, weight: .semibold))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .help(markReadLabel)
                .accessibilityLabel(markReadLabel)
                .padding(.trailing, 6)
            }
        }
        .background(
            isAnswering ? AnyShapeStyle(ParityTheme.accentSoftFill)
                : (isHighlighted ? AnyShapeStyle(ParityTheme.selectedFill)
                   : (isHovering ? AnyShapeStyle(ParityTheme.hoverFill) : AnyShapeStyle(.clear))),
            in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
        )
        .overlay {
            if isAnswering {
                RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                    .strokeBorder(ParityTheme.accent.opacity(0.22), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onHover { isHovering = $0 }
    }
}

private struct RecentTaskButton: View {
    let session: SessionRecord
    let projectName: String
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                HarnessIdentityIcon(harness: session.harness, size: 16 * interfaceScale)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .font(.yardlet(.callout, scale: interfaceScale).weight(.medium))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(projectName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("· \(session.harness.displayName)")
                            .fixedSize()
                    }
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                }
                Spacer()
                Text(session.status.displayName)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(session.status == .failed ? .badTint : ParityTheme.text2)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.yardlet(.caption2, scale: interfaceScale).weight(.semibold))
                    .foregroundStyle(.tertiaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 48 * interfaceScale)
            .contentShape(Rectangle())
            .background(
                isHovering ? ParityTheme.hoverFill : .clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onHover { isHovering = $0 }
    }
}
