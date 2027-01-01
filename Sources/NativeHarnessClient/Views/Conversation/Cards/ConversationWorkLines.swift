import SwiftUI

private struct OpensDetailsForReviewKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ConversationDisclosureChoicesKey: EnvironmentKey {
    static let defaultValue: ConversationDisclosureChoices? = nil
}

extension EnvironmentValues {
    var opensDetailsForReview: Bool {
        get { self[OpensDetailsForReviewKey.self] }
        set { self[OpensDetailsForReviewKey.self] = newValue }
    }

    var conversationDisclosureChoices: ConversationDisclosureChoices? {
        get { self[ConversationDisclosureChoicesKey.self] }
        set { self[ConversationDisclosureChoicesKey.self] = newValue }
    }
}

enum ConversationStatusLineFont {
    static var size: CGFloat { ConversationDesign.workLineFontSize }
}

private struct ConversationStatusLineLabel<Trailing: View>: View {
    let words: ConversationLineWords
    let phase: ConversationItemPhase
    let isOpen: Bool
    let canOpen: Bool
    let trailing: Trailing

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static var fontSize: CGFloat { ConversationStatusLineFont.size }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !words.leading.isEmpty { subject(words.leading) }
                if !words.verb.isEmpty {
                    Text(words.verb)
                        .foregroundStyle(phase == .running ? ConversationDesign.secondary : ConversationDesign.tertiary)
                        .layoutPriority(1)
                }
                if !words.trailing.isEmpty { subject(words.trailing) }
            }
            .conversationSelectionText(words.text)
            .layoutPriority(1)
            trailing
            if canOpen {
                DisclosureCaret(isOpen: isOpen, size: 8 * interfaceScale)
                    .foregroundStyle(ConversationDesign.tertiary)
                    .centeredOnCapHeight(ofTextSize: Self.fontSize * interfaceScale)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: Self.fontSize * interfaceScale))
        .lineLimit(1)
        .frame(minHeight: 24 * interfaceScale)
        .contentShape(Rectangle())
    }

    private func subject(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(isOpen ? ConversationDesign.primary : ConversationDesign.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

struct ConversationStatusLine<Trailing: View, Actions: View, Detail: View>: View {
    let words: [ConversationLineWords]
    let phase: ConversationItemPhase
    let hasDetail: Bool
    let accessibilityLabel: String
    let opensForReview: Bool
    let isHistoryMatch: Bool
    let marksFailure: Bool
    let trailing: Trailing
    let actions: Actions
    let detail: Detail
    let images: [ConversationToolImage]
    let onToggle: ((Bool) -> Void)?

    @Environment(\.opensDetailsForReview) private var reviewOpensDetails
    @State private var isOpen: Bool

    init(
        words: [ConversationLineWords], phase: ConversationItemPhase, hasDetail: Bool, startsOpen: Bool,
        accessibilityLabel: String, opensForReview: Bool = false,
        isHistoryMatch: Bool = false, marksFailure: Bool = false,
        images: [ConversationToolImage] = [], onToggle: ((Bool) -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder actions: () -> Actions,
        @ViewBuilder detail: () -> Detail
    ) {
        self.onToggle = onToggle
        self.images = images
        self.words = words.isEmpty ? [ConversationLineWords(verb: accessibilityLabel)] : words
        self.phase = phase
        self.hasDetail = hasDetail
        self.accessibilityLabel = accessibilityLabel
        self.opensForReview = opensForReview
        self.isHistoryMatch = isHistoryMatch
        self.marksFailure = marksFailure
        self.trailing = trailing()
        self.actions = actions()
        self.detail = detail()
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        let showsDetail = isOpen && hasDetail
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 2) {
                if hasDetail {
                    Button {
                        isOpen.toggle()
                        onToggle?(isOpen)
                    } label: {
                        labels(isOpen: showsDetail)
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .accessibilityLabel(ConversationLineWording.spoken(words, marksFailure: marksFailure))
                    .accessibilityValue(L10n.string(showsDetail ? "Expanded" : "Collapsed"))
                } else {
                    labels(isOpen: false)
                        .accessibilityElement(children: .combine)
                }
                if !showsDetail {
                    ConversationToolImageThumbnails(images: images)
                }
                actions
            }
            if showsDetail {
                detail
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .padding(.bottom, 4)
            }
        }
        .background(isHistoryMatch ? ParityTheme.accent.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onChange(of: phase) { _, newPhase in
            if newPhase == .failed { isOpen = true }
        }
        .onAppear { if reviewOpensDetails, opensForReview { isOpen = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(ConversationActivityAccessibility.value(phase: phase, isHistoryMatch: isHistoryMatch))
    }

    private func labels(isOpen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, line in
                if index == 0 {
                    ConversationStatusLineLabel(words: line, phase: phase, isOpen: isOpen, canOpen: hasDetail,
                                                trailing: trailing)
                } else {
                    ConversationStatusLineLabel(words: line, phase: phase, isOpen: isOpen, canOpen: false,
                                                trailing: EmptyView())
                }
            }
        }
    }
}

struct ConversationWorkGroup<Cell: View>: View {
    let items: [ConversationItem]
    let harness: HarnessKind
    let onToggle: ((Bool) -> Void)?
    let cell: (ConversationItem) -> Cell

    @State private var isOpen: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    init(items: [ConversationItem], harness: HarnessKind, startsOpen: Bool, onToggle: ((Bool) -> Void)? = nil,
         @ViewBuilder cell: @escaping (ConversationItem) -> Cell) {
        self.items = items
        self.harness = harness
        self.onToggle = onToggle
        self.cell = cell
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        let title = ConversationWorkSummary.header(for: items, harness: harness)
        let phase = ConversationWorkSummary.phase(of: items)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 2) {
                Button {
                    isOpen.toggle()
                    onToggle?(isOpen)
                } label: {
                    ConversationStatusLineLabel(words: title, phase: phase, isOpen: isOpen, canOpen: true,
                                                trailing: ConversationRunningMark(isShown: phase == .running && !isOpen)
                                                    .centeredOnCapHeight(ofTextSize: ConversationStatusLineFont.size * interfaceScale))
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(title.text)
                .accessibilityValue(L10n.string(isOpen ? "Expanded" : "Collapsed"))
                if !isOpen {
                    ConversationToolImageThumbnails(images: items.flatMap(\.toolPreviewImages))
                }
            }
            if isOpen {
                ConversationDesign.WorkList {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0, !ConversationDesign.opensWorkOnRule {
                            Rectangle().fill(ParityTheme.separator).frame(height: 1)
                        }
                        cell(item)
                            .padding(.horizontal, ConversationDesign.opensWorkOnRule ? 0 : 8)
                            .padding(.vertical, 2)
                    }
                }
            }
        }
        .onChange(of: ConversationWorkDisclosure.failures(in: items)) { seen, failed in
            if !failed.isSubset(of: seen) { isOpen = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title.text)
        .accessibilityValue(ConversationActivityStatus.label(phase))
    }
}

struct ConversationRunningMark: View {
    let isShown: Bool

    var body: some View {
        if isShown {
            ConversationDesign.Spinner()
        }
    }
}

struct ConversationWorkLine: View, Equatable {
    let item: ConversationItem
    let harness: HarnessKind
    let workspaceURL: URL?
    var runInTerminal: ((String) -> Void)? = nil
    var subtaskControls: HarnessActivityActions? = nil
    var loadDetail: ((String) -> Void)? = nil
    private let offers: Offers

    private struct Offers: Equatable, Sendable {
        let isLiveThought: Bool
        let wording: HarnessKind
        let workspaceURL: URL?
        let canRunInTerminal: Bool
        let canStop: Bool
        let isStopping: Bool
        let canRunInBackground: Bool
        let isMovingToBackground: Bool
        let stopError: String?
    }

    init(item: ConversationItem, harness: HarnessKind, workspaceURL: URL?,
         runInTerminal: ((String) -> Void)? = nil, subtaskControls: HarnessActivityActions? = nil,
         loadDetail: ((String) -> Void)? = nil, isLiveThought: Bool = false) {
        self.item = item
        self.harness = harness
        self.workspaceURL = workspaceURL
        self.runInTerminal = runInTerminal
        self.subtaskControls = subtaskControls
        self.loadDetail = loadDetail
        let task: String? = if case let .command(command) = item.kind { command.task?.activityID } else { nil }
        offers = Offers(
            isLiveThought: isLiveThought, wording: harness, workspaceURL: workspaceURL, canRunInTerminal: runInTerminal != nil, canStop: subtaskControls?.stop != nil,
            isStopping: task.map { subtaskControls?.isStopping($0) ?? false } ?? false,
            canRunInBackground: subtaskControls?.runInBackground != nil,
            isMovingToBackground: task.map { subtaskControls?.isMovingToBackground($0) ?? false } ?? false,
            stopError: task.flatMap { subtaskControls?.error($0) }
        )
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.offers == rhs.offers
    }

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.conversationDisclosureChoices) private var choices
    @Environment(\.connectorViews) private var connectorViews

    private var startsOpen: Bool {
        ConversationWorkDisclosure.lineStartsOpen(item, choice: choices?.choice(item.id),
                                                  isLiveThought: offers.isLiveThought)
    }

    private func record(_ isOpen: Bool) {
        choices?.record(item.id, isOpen: isOpen)
        if isOpen, case let .tool(tool) = item.kind, tool.loadsDetailOnOpen { loadDetail?(item.id) }
    }

    var body: some View {
        switch item.kind {
        case let .command(command):
            commandLine(command)
        case let .fileChange(change):
            fileChangeLine(change)
        case let .tool(tool):
            toolLine(tool)
        case let .reasoning(summary, detail, isStreaming) where ConversationWorkGrouping.showsThought(item):
            let texts = [summary, detail].compactMap { $0 }.filter { !$0.isEmpty }
            ConversationStatusLine(
                words: [ConversationLineWords(verb: ConversationDesign.thoughtTitle(isStreaming: isStreaming))],
                phase: isStreaming ? .running : .completed, hasDetail: !texts.isEmpty,
                startsOpen: startsOpen,
                accessibilityLabel: ConversationDesign.thoughtTitle(isStreaming: false), opensForReview: true,
                isHistoryMatch: item.isHistoryMatch, onToggle: record
            ) {
                EmptyView()
            } actions: {
                if isStreaming {
                    StreamingCopyDetailsButton(itemID: item.id, fallbackDetails: item.copyDetails)
                } else {
                    ConversationCopyDetailsButton(details: item.copyDetails)
                }
            } detail: {
                if isStreaming {
                    StreamingThoughtDetail(itemID: item.id, fallbackTexts: texts)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                            Text(text)
                                .font(.system(size: 12 * interfaceScale))
                                .foregroundStyle(ConversationDesign.secondary)
                                .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private var marksFailure: Bool { ConversationLineWording.marksFailure(item, harness: harness) }

    private func commandLine(_ command: ConversationCommand) -> some View {
        let output = command.output ?? ""
        let words = ConversationLineWording.command(command, phase: item.phase, harness: harness)
        let showsCommand = !ConversationLineWording.showsWholeCommand(command, words: words)
            && !command.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let failedExit = command.exitCode.map { $0 != 0 } ?? false
        let stop = stopTask(command)
        let background = backgroundTask(command)
        let error = stop != nil || background != nil
            ? command.task.flatMap { subtaskControls?.error($0.activityID) } : nil
        return VStack(alignment: .leading, spacing: 2) {
            commandStatusLine(command, words: words, output: output, showsCommand: showsCommand,
                              failedExit: failedExit, stop: stop, background: background)
            if let error {
                Text(error)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(ConversationDesign.failureInk)
                    .textSelection(.enabled)
            }
        }
    }

    private func commandStatusLine(
        _ command: ConversationCommand, words: [ConversationLineWords], output: String, showsCommand: Bool,
        failedExit: Bool, stop: ConversationStopTaskButton?, background: ConversationBackgroundTaskButton?
    ) -> some View {
        ConversationStatusLine(
            words: words, phase: item.phase,
            hasDetail: !output.isEmpty || showsCommand || failedExit,
            startsOpen: startsOpen,
            accessibilityLabel: L10n.string("Command"), isHistoryMatch: item.isHistoryMatch,
            marksFailure: marksFailure, onToggle: record
        ) {
            if marksFailure { Text(L10n.string("Failed")).foregroundStyle(ConversationDesign.failureInk) }
            ConversationRunningMark(isShown: item.phase == .running)
                .centeredOnCapHeight(ofTextSize: ConversationStatusLineFont.size * interfaceScale)
            if command.isApproved { ConversationAllowedMark() }
        } actions: {
            if let background { background }
            if let stop { stop }
            if let terminalCommand = ConversationRunInTerminalButton.offer(command.command, runInTerminal) {
                ConversationRunInTerminalButton(action: terminalCommand)
            }
            ConversationCopyDetailsButton(details: item.copyDetails)
        } detail: {
            VStack(alignment: .leading, spacing: 6) {
                if showsCommand {
                    Text(verbatim: command.command)
                        .font(codeFont.font(ofSize: codeFont.size(11, scale: interfaceScale))).fontDesign(nil)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.trailing, 26)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoverCopy(L10n.string("Copy command")) { command.command }
                }
                if !output.isEmpty {
                    CodexCommandOutput(text: TerminalEscapes.stripped(output), isRunning: item.phase == .running,
                                       command: showsCommand ? nil : command.command)
                }
                if let exitCode = command.exitCode, exitCode != 0 {
                    Text(HarnessAdapterError.exitWords(exitCode))
                        .font(.yardlet(.caption2, scale: interfaceScale).monospacedDigit())
                        .foregroundStyle(ConversationDesign.failureInk)
                }
            }
        }
    }

    private func stopTask(_ command: ConversationCommand) -> ConversationStopTaskButton? {
        guard item.phase == .running, let task = command.task, task.reference.taskID != nil,
              let controls = subtaskControls, let stop = controls.stop else { return nil }
        let activity = HarnessActivity(id: task.activityID, kind: "Bash", title: command.description ?? command.command,
                                       subtask: task.reference)
        return ConversationStopTaskButton(isStopping: controls.isStopping(task.activityID),
                                          isMoving: controls.isMovingToBackground(task.activityID)) { stop(activity) }
    }

    private func backgroundTask(_ command: ConversationCommand) -> ConversationBackgroundTaskButton? {
        guard item.phase == .running, !command.isBackground, let task = command.task, task.reference.taskID != nil,
              task.reference.toolUseID?.isEmpty == false,
              let controls = subtaskControls, let runInBackground = controls.runInBackground else { return nil }
        let activity = HarnessActivity(id: task.activityID, kind: "Bash", title: command.description ?? command.command,
                                       subtask: task.reference)
        return ConversationBackgroundTaskButton(isMoving: controls.isMovingToBackground(task.activityID),
                                                isStopping: controls.isStopping(task.activityID)) {
            runInBackground(activity)
        }
    }

    private func fileChangeLine(_ change: ConversationFileChange) -> some View {
        let rows = change.placesRowsInWorkspace ? change.rows.map { $0.placed(in: workspaceURL) } : change.rows
        let first = rows.first
        let error = change.errorMessage.flatMap { $0.isEmpty ? nil : $0 }
        return ConversationStatusLine(
            words: [ConversationLineWords(verb: first?.verb ?? L10n.string("Edited"),
                                          trailing: rows.map(\.fileName).joined(separator: ", "))],
            phase: item.phase, hasDetail: rows.contains(where: \.canExpand) || error != nil,
            startsOpen: startsOpen,
            accessibilityLabel: L10n.string("File change"),
            opensForReview: true, isHistoryMatch: item.isHistoryMatch, marksFailure: marksFailure, onToggle: record
        ) {
            if rows.count == 1, let counts = first?.lineCounts {
                CodexLineCountsText(counts: counts)
                    .font(.system(size: 13 * interfaceScale).monospacedDigit())
            }
            if marksFailure { Text(L10n.string("Failed")).foregroundStyle(ConversationDesign.failureInk) }
            if change.isApproved { ConversationAllowedMark() }
        } actions: {
            ConversationCopyDetailsButton(details: item.copyDetails)
        } detail: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.filter(\.canExpand)) { row in
                    let handoff = change.handoffs.first { $0.relativePath == row.id }
                    CodexFileDiffBox(row: row) {
                        CodexFileChangeLink(row: row, handoff: handoff, label: row.displayPath)
                    }
                }
                if let error {
                    Text(error)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(ConversationDesign.failureInk)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func toolLine(_ tool: ConversationTool) -> some View {
        let texts = [tool.input, tool.output, tool.detail, tool.errorMessage].compactMap { $0 }.filter { !$0.isEmpty }
        let images = tool.previewImages
        let isLoading = tool.loadsDetailOnOpen && tool.output == nil && tool.diffs.isEmpty && tool.diff == nil
        return ConversationStatusLine(
            words: tool.kind.wordedLines ?? [ConversationLineWording.tool(tool, phase: item.phase, harness: harness, workspaceURL: workspaceURL)],
            phase: item.phase,
            hasDetail: !texts.isEmpty || tool.mcpResult?.isEmpty == false || tool.diff != nil || !tool.diffs.isEmpty
                || !tool.images.isEmpty || tool.loadsDetailOnOpen || tool.drawsView,
            startsOpen: startsOpen,
            accessibilityLabel: ConversationLineWording.toolAccessibilityLabel(tool),
            opensForReview: !tool.diffs.isEmpty, isHistoryMatch: item.isHistoryMatch, marksFailure: marksFailure,
            images: images, onToggle: record
        ) {
            if let connector = tool.connector {
                ConnectorIcon(name: connector.connector, presetID: connector.presetID, sources: connector.icons, size: 16 * interfaceScale)
                    .centeredOnCapHeight(ofTextSize: ConversationStatusLineFont.size * interfaceScale)
            }
            if let counts = tool.lineCounts {
                CodexLineCountsText(counts: counts)
                    .font(.system(size: 13 * interfaceScale).monospacedDigit())
            }
            if item.phase == .running {
                ConversationDesign.Spinner(isSpoken: true)
                    .centeredOnCapHeight(ofTextSize: ConversationStatusLineFont.size * interfaceScale)
            } else if marksFailure {
                Text(L10n.string("Failed")).foregroundStyle(ConversationDesign.failureInk)
            }
            if tool.isApproved { ConversationAllowedMark() }
        } actions: {
            ConversationCopyDetailsButton(details: item.copyDetails)
        } detail: {
            if let widget = tool.widget {
                CodexVisualizationView(widget: widget, key: "yardlet-widget:" + item.id)
            } else if let view = tool.view, let host = connectorViews, host.result(for: view) != nil {
                ConnectorViewCard(key: host.taskID.uuidString + " " + item.id, view: view, host: host) {
                    toolDetails(tool, images: images, isLoading: isLoading)
                }
            } else {
                toolDetails(tool, images: images, isLoading: isLoading)
            }
        }
        .id(tool.drawsView)
    }

    private func toolDetails(_ tool: ConversationTool, images: [ConversationToolImage], isLoading: Bool) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                if let input = tool.input, !input.isEmpty {
                    ConversationActivitySection(title: L10n.string("Input"), text: input,
                                                accessibilityLabel: L10n.string("Tool input"))
                }
                if let output = tool.output, !output.isEmpty {
                    ConversationActivitySection(title: L10n.string("Output"), text: output,
                                                accessibilityLabel: L10n.string("Tool output"))
                }
                if let detail = tool.detail, !detail.isEmpty {
                    ConversationActivityText(text: detail, accessibilityLabel: tool.name)
                }
                if let error = tool.errorMessage, !error.isEmpty {
                    Text(error)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(ConversationDesign.failureInk)
                        .textSelection(.enabled)
                }
                ConversationToolImageDetails(images: Array(images.prefix(tool.images.count)))
                if let result = tool.mcpResult, !result.isEmpty {
                    CodexMCPResultContent(projection: result)
                }
                if let diff = tool.diff {
                    CodexFileChangeRows(
                        rows: [ConversationFileChangeProjection.row(for: diff, phase: item.phase, workspaceURL: workspaceURL)],
                        handoffs: []
                    )
                }
                ForEach(Array(tool.diffs.enumerated()), id: \.offset) { _, diff in
                    let row = ConversationFileChangeProjection.row(for: diff, phase: item.phase, workspaceURL: nil)
                    if row.canExpand {
                        CodexFileDiffBox(row: row) {
                            Text(diff.path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.string("Loading"))
                        .onAppear { loadDetail?(item.id) }
                }
            }
    }
}

private struct StreamingCopyDetailsButton: View {
    let itemID: String
    let fallbackDetails: String?

    @Environment(\.conversationStreamedText) private var streamedText

    var body: some View {
        ConversationCopyDetailsButton(details: streamedText?.message(for: itemID)?.copyDetails ?? fallbackDetails)
    }
}

private struct StreamingThoughtDetail: View {
    let itemID: String
    let fallbackTexts: [String]

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.conversationStreamedText) private var streamedText

    private var shownTexts: [String] {
        if let streamed = streamedText?.message(for: itemID)?.text, !streamed.isEmpty {
            return [streamed]
        }
        return fallbackTexts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(shownTexts.enumerated()), id: \.offset) { _, text in
                Text(text)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(ConversationDesign.secondary)
                    .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
                    .textSelection(.enabled)
            }
        }
    }
}

struct ConversationBackgroundTaskButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let isMoving: Bool
    let isStopping: Bool
    let action: () -> Void

    var body: some View {
        let title = L10n.string(isMoving ? "Moving to background" : "Run in background")
        Button(action: action) {
            Image(systemName: "arrow.down.right.circle")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(ConversationDesign.tertiary)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(isMoving || isStopping)
        .accessibilityLabel(title)
        .help(title)
    }
}

struct ConversationStopTaskButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let isStopping: Bool
    let isMoving: Bool
    let action: () -> Void

    var body: some View {
        let title = L10n.string(isStopping ? "Stop requested" : "Stop task")
        Button(action: action) {
            Image(systemName: "stop.circle")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(ConversationDesign.tertiary)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(isStopping || isMoving)
        .accessibilityLabel(title)
        .help(title)
    }
}
