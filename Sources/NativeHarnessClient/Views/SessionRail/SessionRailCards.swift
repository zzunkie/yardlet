import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SessionRailCardBody: View {
    let kind: SessionRailCardKind
    let content: SessionRailContent
    let actions: SessionRailActions

    var body: some View {
        switch kind {
        case .environment:
            SessionRailEnvironmentCard(environment: content.environment, actions: actions)
        case .settings:
            if let settings = content.settings { SessionRailSettingsCard(settings: settings, actions: actions) }
        case .context:
            if let summary = content.context {
                ComposerContextUsageDetails(summary: summary, usage: content.contextUsage,
                                            breakdowns: content.usageBreakdowns, compact: actions.compact,
                                            limit: .make(content.contextLimit, onChoose: actions.onChoose), isInline: true)
            }
        case .usage:
            if let usage = content.usage { SessionRailUsageCard(account: usage) }
        case .connectors:
            if let list = content.connectors { SessionRailConnectorsCard(list: list, actions: actions) }
        case .progress:
            if let progress = content.progress { SessionRailProgressCard(progress: progress) }
        case .changes:
            if let changes = content.changes { SessionRailChangesCard(changes: changes, actions: actions) }
        case .suggestions:
            SessionRailLimitedList(items: content.suggestions, limit: 5) { TaskSuggestionRailRow(suggestion: $0) }
        case .agents:
            if let agents = content.agents { SessionRailAgentsCard(agents: agents, actions: actions.agents) }
        case .backgroundTasks:
            SessionRailBackgroundTasksCard(projection: content.backgroundTasks ?? BackgroundTasksProjection(entries: []),
                                           terminals: content.backgroundTerminals, jobs: content.sessionJobs,
                                           schedules: content.schedules,
                                           actions: actions.backgroundTasks, openOutput: actions.openTaskOutput,
                                           terminalActions: actions.terminals, openSchedule: actions.openSchedule)
        case .preview:
            if let preview = content.preview { SessionRailPreviewCard(preview: preview, openBrowser: actions.openBrowser) }
        case .outputs:
            SessionRailOutputsCard(outputs: content.outputs, actions: actions)
        case .goal, .servers:
            EmptyView()
        }
    }
}

struct SessionRailOutputsCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let outputs: [SessionRailContent.Output]
    let actions: SessionRailActions
    @Environment(\.openURL) private var openURL

    var body: some View {
        SessionRailLimitedList(items: outputs, limit: 5) { output in
            Button { openURL(output.url) } label: {
                HStack(spacing: ParitySpace.s8) {
                    Image(systemName: Self.symbol(output.url))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 16 * interfaceScale)
                    Text(output.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: ParitySpace.s8)
                    if let date = output.writtenAt {
                        Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.tertiaryText)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .help(PathRules.written(output.url.path(percentEncoded: false)))
            .contextMenu {
                Button(L10n.string("Open in its app")) { actions.openURL(output.url) }
                Button(L10n.string("Show in Finder")) { actions.revealInFinder(output.url) }
                Button(L10n.string("Copy path")) { FileMenuActions.copyPath(output.url) }
            }
        }
    }

    static func symbol(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic": "photo"
        case "mp4", "mov", "webm": "film"
        case "mp3", "wav", "m4a": "waveform"
        case "pdf": "doc.richtext"
        case "csv", "tsv", "xls", "xlsx", "numbers": "tablecells"
        case "zip": "doc.zipper"
        case "html", "htm": "globe"
        default:
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .sourceCode) == true
                ? "chevron.left.forwardslash.chevron.right" : "doc.text"
        }
    }
}

struct SessionRailLimitedList<Item: Identifiable, Row: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let items: [Item]
    let limit: Int
    var moreInset: CGFloat = 0
    @ViewBuilder let row: (Item) -> Row
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(showsAll ? items : Array(items.prefix(limit))) { item in row(item) }
            if !showsAll, items.count > limit {
                Button(L10n.format("Show %lld more", Int64(items.count - limit))) { showsAll = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondaryText)
                    .font(.parity(.caption, scale: interfaceScale))
                    .parityPointer()
                    .padding(.top, 2)
                    .padding(.leading, moreInset)
            }
        }
    }
}

struct SessionRailEnvironmentCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let environment: SessionRailContent.Environment
    let actions: SessionRailActions
    private static let visibleInstructionSourceLimit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SessionRailRow(systemName: environment.worktreeName == nil ? "laptopcomputer" : "arrow.triangle.branch",
                           title: environment.locationTitle) {
                if let name = environment.worktreeName {
                    Text(name).foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.middle)
                }
            }
            if let folderURL = environment.folderURL {
                Button { actions.revealInFinder(folderURL) } label: {
                    SessionRailRow(systemName: "folder", title: environment.folderName).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .help(PathRules.written(folderURL.path(percentEncoded: false)))
                .accessibilityHint(L10n.string("Show in Finder"))
                .contextMenu {
                    Button(L10n.string("Show in Finder")) { actions.revealInFinder(folderURL) }
                    Button(L10n.string("Copy path")) { Self.copy(PathRules.written(folderURL.path(percentEncoded: false))) }
                }
            } else {
                SessionRailRow(systemName: "folder", title: environment.folderName)
            }
            if !environment.additionalRoots.isEmpty {
                SessionRailRow(systemName: "folder.badge.plus", title: L10n.string("Additional folders")) {
                    Text(String(environment.additionalRoots.count)).foregroundStyle(.secondaryText)
                }
                .help(environment.additionalRoots.joined(separator: "\n"))
            }
            if let branch = environment.branch {
                Button {
                    if let url = environment.branchURL { actions.openURL(url) } else { Self.copy(branch) }
                } label: {
                    SessionRailRow(systemName: "arrow.triangle.pull", title: branch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .help(environment.branchURL == nil ? L10n.string("Copy branch name")
                                                   : L10n.string("Open branch on GitHub"))
                .contextMenu {
                    if let url = environment.branchURL {
                        Button(L10n.string("Open branch on GitHub")) { actions.openURL(url) }
                    }
                    Button(L10n.string("Copy branch name")) { Self.copy(branch) }
                }
            }
            instructionSources
            HarnessIdentityLabel(harness: environment.harness, size: 14)
                .foregroundStyle(.secondaryText)
                .padding(.top, ParitySpace.s4)
        }
    }

    @ViewBuilder private var instructionSources: some View {
        let sources = environment.instructionSources
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string(sources.origin == .provider ? "Applied instruction files" : "Instruction files present"))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                ForEach(sources.paths.prefix(Self.visibleInstructionSourceLimit), id: \.self) { path in
                    Text(ProjectSidebarPresentation.abbreviatedPath(for: URL(filePath: path)))
                        .font(.parity(.caption, scale: interfaceScale))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
                if sources.paths.count > Self.visibleInstructionSourceLimit {
                    Text(L10n.format("%lld more", sources.paths.count - Self.visibleInstructionSourceLimit))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                }
            }
            .padding(.top, ParitySpace.s4)
            .accessibilityElement(children: .combine)
        }
    }

    static func copy(_ text: String) {
        TranscriptClipboard.copy(text)
    }
}

struct SessionRailSettingsCard: View {
    let settings: SessionRailContent.Settings
    let actions: SessionRailActions
    @State private var isPreparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            if let model = settings.model {
                row(L10n.string("Model")) {
                    ComposerModelControl(menu: model.menu, onPrepare: actions.onPrepareSettings, prepareModels: actions.prepareModels, onSetOption: { id, value in
                        if let choice = model.apply.choice(id: id, value: value) { actions.onChoose(choice) }
                    }, registersTaskFocus: false)
                }
            }
            if case let .selector(selector, canChoose, apply)? = settings.mode {
                row(selector.name) {
                    ComposerModeControl(selector: selector, canChoose: canChoose, isPreparing: $isPreparing,
                                        isDisabled: false, onPrepare: actions.onPrepareSettings) { id, value in
                        if let choice = apply.choice(id: id, value: value) { actions.onChoose(choice) }
                    }
                }
            }
            if let permission = settings.permission {
                row(L10n.string("Permissions")) {
                    ComposerPermissionControl(slot: permission, isPreparing: $isPreparing, isDisabled: false,
                                              onChoose: actions.onChoose, onPrepare: actions.onPrepareSettings,
                                              registersTaskFocus: false)
                }
            }
            if let account = settings.accountName {
                row(L10n.string("Account")) {
                    if let menu = actions.accountMenu {
                        Menu { SessionRailAccountMenuItems(menu: menu, currentName: account) } label: {
                            ParityComposerControl(title: account, systemName: nil, showsChevron: true)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .parityPointer()
                        .help(account)
                        .accessibilityLabel(L10n.string("Account"))
                        .accessibilityValue(account)
                    } else {
                        Text(account).foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 7)
                    }
                }
            }
        }
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: ParitySpace.s8) {
            Text(title)
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: ParitySpace.s4)
            control()
                .lineLimit(1)
        }
        .frame(minHeight: 28)
    }
}

struct SessionRailUsageCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let account: SessionRailAccount

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            Text(account.name)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(account.windows) { window in
                VStack(alignment: .leading, spacing: ParitySpace.s4) {
                    HStack(spacing: ParitySpace.s8) {
                        Text(window.name).foregroundStyle(.secondaryText).lineLimit(1)
                        Spacer(minLength: ParitySpace.s8)
                        Text(window.remainingText)
                            .monospacedDigit()
                            .foregroundStyle(window.isLow ? AnyShapeStyle(.warningTint) : AnyShapeStyle(.primary))
                    }
                    SessionRailMeter(fraction: window.remainingFraction ?? 0,
                                     tint: window.isLow ? .warningTint : ParityTheme.text2)
                        .frame(height: 4)
                    if let resetsAt = window.resetsAt {
                        Text(L10n.format("Resets %@", ProviderNoticeText.resetTime(resetsAt)))
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.tertiaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let checkedAt = account.checkedAt {
                Text(L10n.format("Checked %@", checkedAt.formatted(.relative(presentation: .named))))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.tertiaryText)
            }
        }
    }
}

struct SessionRailConnectorsCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let list: ComposerConnectorList
    let actions: SessionRailActions

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SessionRailLimitedList(items: list.rows, limit: 3) { row in
                ComposerConnectorRow(row: row, onSwitch: actions.connectors?.setOn,
                                     onReconnect: actions.connectors?.reconnect)
                    .padding(.horizontal, -6)
            }
            ForEach(ComposerConnectorsMenu.footnotes(list: list, switches: actions.connectors?.setOn != nil),
                    id: \.self) { note in
                Text(note)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: ParitySpace.s16) {
                if let add = actions.connectors?.addConnector {
                    Button(L10n.string("Add connectors"), action: add)
                }
                if let open = actions.connectors?.openSettings {
                    Button(L10n.string("Manage connectors"), action: open)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondaryText)
            .parityPointer()
            .padding(.top, ParitySpace.s4)
        }
        .task(id: list) {
            await Self.follow(list, refresh: actions.refreshConnectors) { pause in
                try await Task.sleep(for: pause)
            }
        }
    }

    static func follow(_ list: ComposerConnectorList, refresh: () async -> Void,
                       pause: (Duration) async throws -> Void) async {
        await list.follow(refresh: refresh, pause: pause)
    }
}

struct SessionRailProgressCard: View {
    let progress: SessionRailContent.Progress

    var body: some View {
        let currentStepID = progress.currentStepID
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            if let explanation = progress.plan.explanation, !explanation.isEmpty {
                Text(explanation)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(progress.plan.steps) { step in
                ConversationPlanStepRow(step: step, isCurrent: step.id == currentStepID)
            }
        }
        .textSelection(.enabled)
    }
}

@MainActor
struct SessionRailTerminalActions {
    var open: (CodexBackgroundTerminal) -> Void = { _ in }
    var canOpen = true
    var stop: (CodexBackgroundTerminal) -> Void = { _ in }
    var stopAll: () -> Void = {}
    var isStopping: (String) -> Bool = { _ in false }
}

struct SessionRailBackgroundTasksCard: View {
    let projection: BackgroundTasksProjection
    var terminals: [CodexBackgroundTerminal] = []
    var jobs: [ClaudeSessionJob] = []
    var schedules: [ScheduledTask] = []
    let actions: HarnessActivityActions?
    var openOutput: ((HarnessActivity) -> Void)? = nil
    var terminalActions: SessionRailTerminalActions? = nil
    var openSchedule: ((UUID) -> Void)? = nil
    @State private var stopAll = BackgroundTasksStopAll()
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private enum Item: Identifiable {
        case job(ClaudeSessionJob)
        case schedule(ScheduledTask)
        case task(BackgroundTasksProjection.Row)
        case terminal(CodexBackgroundTerminal)

        var id: String {
            switch self {
            case let .job(job): "job:\(job.id)"
            case let .schedule(schedule): "schedule:\(schedule.id)"
            case let .task(row): "task:\(row.id)"
            case let .terminal(terminal): "terminal:\(terminal.id)"
            }
        }
    }

    private var items: [Item] {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let timed = jobs.map { ($0.nextRun(after: now)?.date, Item.job($0)) }
            + schedules.map { (ScheduleRunPolicy.nextRun(of: $0, now: now, calendar: calendar), Item.schedule($0)) }
        let soonest = timed.enumerated().sorted { a, b in
            let x = a.element.0 ?? .distantFuture, y = b.element.0 ?? .distantFuture
            return x != y ? x < y : a.offset < b.offset
        }
        return soonest.map(\.element.1) + projection.rows.map(Item.task) + terminals.map(Item.terminal)
    }

    private var stoppableCount: Int {
        let tasks = actions.flatMap { actions in
            actions.stop == nil ? nil : projection.stopAllTargets(isStopping: actions.isStopping).count
        } ?? 0
        let codex = terminalActions == nil ? 0 : terminals.filter { !(terminalActions?.isStopping($0.id) ?? false) }.count
        return tasks + codex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            SessionRailLimitedList(items: items, limit: 4) { item in
                switch item {
                case let .job(job):
                    SessionJobRailRow(job: job)
                case let .schedule(schedule):
                    ScheduleRailRow(schedule: schedule, open: openSchedule)
                case let .task(row):
                    BackgroundTaskRowView(row: row, actions: actions, leadingInset: 0, openOutput: openOutput)
                        .padding(.trailing, -8)
                case let .terminal(terminal):
                    terminalRow(terminal)
                }
            }
            if stoppableCount > 1 {
                Button(L10n.string("Stop all")) { stopAll.request() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondaryText)
                    .font(.parity(.caption, scale: interfaceScale))
                    .parityPointer()
                    .padding(.top, 2)
                    .help(L10n.string("Stop all running tasks?"))
            }
        }
        .confirmationDialog(
            L10n.string("Stop all running tasks?"),
            isPresented: Binding(get: { stopAll.isConfirming }, set: { if !$0 { stopAll.cancel() } })
        ) {
            Button(L10n.string("Stop all"), role: .destructive) {
                if let actions { stopAll.confirm(projection, actions: actions) } else { stopAll.cancel() }
                if !terminals.isEmpty { terminalActions?.stopAll() }
            }
            Button(L10n.string("Keep running"), role: .cancel) { stopAll.cancel() }
        }
    }

    private func terminalRow(_ terminal: CodexBackgroundTerminal) -> some View {
        let isStopping = terminalActions?.isStopping(terminal.id) == true
        return HStack(spacing: ParitySpace.s8) {
            Button { terminalActions?.open(terminal) } label: {
                HStack(spacing: ParitySpace.s8) {
                    Image(systemName: "terminal")
                        .font(.system(size: 11 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                    Text(terminal.command.isEmpty ? L10n.string("Background terminal") : terminal.command)
                        .font(.system(size: ParityType.caption.size * interfaceScale, design: .monospaced)).fontDesign(nil)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .help(terminal.command)
            .disabled(terminalActions?.canOpen != true)
            Spacer(minLength: ParitySpace.s8)
            if isStopping {
                Text(L10n.string("Stopping…"))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .fixedSize()
            }
            if let terminalActions {
                BackgroundTasksGhostButton(action: { terminalActions.stop(terminal) }) {
                    Image(systemName: "stop.circle")
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 22, height: 22)
                }
                .disabled(isStopping)
                .help(L10n.string("Stop process"))
                .accessibilityLabel(L10n.string("Stop process"))
            }
        }
        .padding(.trailing, 0)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

struct SessionJobRailRow: View {
    let job: ClaudeSessionJob
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let detail = SessionJobText.detail(job, now: context.date)
            HStack(alignment: .top, spacing: ParitySpace.s8) {
                Image(systemName: job.kind == .once ? "clock" : "arrow.clockwise")
                    .font(.system(size: 11 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 16 * interfaceScale)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(SessionJobText.title(job))
                        .font(.parity(.caption, scale: interfaceScale))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .help(job.prompt)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SessionJobText.title(job))
            .accessibilityValue(detail)
        }
    }
}

struct ScheduleRailRow: View {
    let schedule: ScheduledTask
    var open: ((UUID) -> Void)? = nil
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let nextRun = ScheduleRunPolicy.nextRun(of: schedule, now: context.date, calendar: .autoupdatingCurrent)
            let detail = ScheduleText.railDetail(schedule, nextRun: nextRun, now: context.date)
            Button { open?(schedule.id) } label: {
                HStack(alignment: .top, spacing: ParitySpace.s8) {
                    Image(systemName: schedule.trigger.isRecurring ? "arrow.clockwise" : "clock")
                        .font(.system(size: 11 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 16 * interfaceScale)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(schedule.name)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(schedule.isEnabled ? AnyShapeStyle(.primary) : .secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s4) {
                            ScheduleStateMark(schedule: schedule)
                                .centeredOnCapHeight(ofTextSize: 12 * interfaceScale)
                            Text(detail)
                                .font(.parity(.caption, scale: interfaceScale))
                                .foregroundStyle(.secondaryText)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .disabled(open == nil)
            .help(L10n.format("Open %@ in Scheduled tasks", schedule.name))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(schedule.name)
            .accessibilityValue(detail)
            .accessibilityHint(L10n.format("Open %@ in Scheduled tasks", schedule.name))
            .accessibilityAddTraits(.isButton)
        }
    }
}

struct SessionRailPreviewCard: View {
    let preview: SessionRailPreview
    var openBrowser: (() -> Void)? = nil
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.openImageViewer) private var openImageViewer

    private static let height: CGFloat = 156

    var body: some View {
        if case .hostBrowser = preview.source { hostBrowser } else { picture }
    }

    private var hostBrowser: some View {
        Button { openBrowser?() } label: {
            caption
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .disabled(openBrowser == nil)
        .help(L10n.string("Open in the browser panel"))
        .accessibilityLabel(L10n.format("%@ preview", preview.title))
        .accessibilityValue(preview.caption)
    }

    private var caption: some View {
        HStack(spacing: ParitySpace.s8) {
            Circle().fill(Color.green).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(preview.caption)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var picture: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            frame
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.control))
                .overlay { RoundedRectangle(cornerRadius: ParityRadius.control).stroke(ParityTheme.separator) }
            caption
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.format("%@ preview", preview.title))
        .accessibilityValue(preview.caption)
    }

    @ViewBuilder
    private var frame: some View {
        switch preview.source {
        case .hostBrowser:
            EmptyView()
        case let .browser(tab):
            if MacBrowserHost.isAvailable {
                Button { openBrowser?() } label: {
                    BrowserFramePreview(tab: tab)
                        .allowsHitTesting(false)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .disabled(openBrowser == nil)
                .help(L10n.string("Open in the browser panel"))
            } else {
                Color.clear
            }
        case let .computer(frame):
            if let image = NSImage(data: frame.data) {
                Button {
                    openImageViewer(ImageViewerRequest(
                        items: [ImageViewerItem(name: preview.title, source: .data(frame.data))], index: 0))
                } label: {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ParityTheme.canvas)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .help(L10n.string("View the image"))
                .contextMenu {
                    let item = ImageViewerItem(name: preview.title, source: .data(frame.data))
                    ImageContextMenu(item) { openImageViewer(ImageViewerRequest(items: [item], index: 0)) }
                }
            } else {
                Color.clear
            }
        }
    }
}
