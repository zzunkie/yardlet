import SwiftUI

private struct TaskSuggestionActionsKey: EnvironmentKey {
    static let defaultValue: TaskSuggestionActions? = nil
}

extension EnvironmentValues {
    var taskSuggestionActions: TaskSuggestionActions? {
        get { self[TaskSuggestionActionsKey.self] }
        set { self[TaskSuggestionActionsKey.self] = newValue }
    }
}

struct TaskSuggestionCard: View {
    let items: [ConversationItem]

    static let maximumWidth: CGFloat = 480

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskSuggestionActions) private var actions

    private var suggestions: [ConversationTaskSuggestion] {
        items.compactMap { item in
            if case let .taskSuggestion(suggestion) = item.kind { return suggestion }
            return nil
        }
    }

    var body: some View {
        let rows = TaskSuggestionList.shownRows(suggestions.map { ($0, actions?.resolution($0.id)) })
        if !rows.isEmpty {
            let started = rows.filter { $0.1?.outcome == .started }.count
            VStack(alignment: .leading, spacing: 0) {
                band(count: rows.count, started: started)
                ForEach(Array(rows.enumerated()), id: \.element.0.id) { index, row in
                    if index > 0 { Divider().overlay(ParityTheme.separator) }
                    switch row.1?.outcome {
                    case .started?:
                        if let resolution = row.1 {
                            TaskSuggestionStartedRow(suggestion: row.0, resolution: resolution, actions: actions)
                        }
                    case .sentHere?:
                        TaskSuggestionStatusRow(suggestion: row.0, status: L10n.string("Sent to this session"))
                    case .dismissed?, nil:
                        if actions?.progress(row.0.id) == .starting {
                            TaskSuggestionStatusRow(suggestion: row.0, status: L10n.string("taskSuggestion.starting"),
                                                    isActive: true)
                        } else {
                            TaskSuggestionRow(suggestion: row.0, actions: actions)
                        }
                    }
                }
            }
            .frame(maxWidth: Self.maximumWidth, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius))
            .overlay { RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius).stroke(ParityTheme.strongSeparator) }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TaskSuggestionList.countText(rows.count))
        }
    }

    private func band(count: Int, started: Int) -> some View {
        HStack(spacing: 8) {
            Text(count == 1 ? L10n.string("New session") : TaskSuggestionList.countText(count))
                .lineLimit(1)
            if count > 1, started > 0 {
                Text(L10n.format("%lld started", started))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13 * interfaceScale))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(ParityTheme.subtleFill)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }
}

private struct TaskSuggestionRow: View {
    let suggestion: ConversationTaskSuggestion
    let actions: TaskSuggestionActions?

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var showsPrompt = false
    @State private var options: (any TaskSuggestionOptionsSource)?

    private var title: String { suggestion.title ?? L10n.string("Untitled task") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button {
                    showsPrompt.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13 * interfaceScale, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let summary {
                            summary
                                .font(.system(size: 13 * interfaceScale))
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(title)
                .accessibilityValue(summaryWords)
                .popover(isPresented: $showsPrompt, arrowEdge: .bottom) {
                    TaskSuggestionPromptPopover(title: suggestion.title, prompt: suggestion.prompt)
                }
                if let actions {
                    Button {
                        actions.dismiss(suggestion.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11 * interfaceScale, weight: .medium))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondaryText)
                    .parityPointer()
                    .centeredOnCapHeight(ofTextSize: 13 * interfaceScale)
                    .help(L10n.format("Dismiss suggestion %@", title))
                    .accessibilityLabel(L10n.format("Dismiss suggestion %@", title))
                }
            }
            if case let .failed(reason)? = actions?.progress(suggestion.id) {
                Text(reason)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.badTint)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let actions {
                let busy = actions.progress(suggestion.id) == .sending
                HStack(spacing: 6) {
                    Button(L10n.string("Options")) { options = actions.optionsContext(suggestion) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondaryText)
                        .help(actions.optionsUnavailable ?? L10n.string("taskSuggestion.optionsHelp"))
                        .disabled(actions.optionsUnavailable != nil)
                        .accessibilityHint(title)
                        .popover(isPresented: Binding(get: { options != nil }, set: { if !$0 { options = nil } }),
                                 arrowEdge: .bottom) {
                            if let options {
                                TaskSuggestionOptionsPopover(context: options) { self.options = nil }
                            }
                        }
                    Spacer(minLength: 0)
                    Button(L10n.string("Do it here")) { actions.doHere(suggestion) }
                        .buttonStyle(.bordered)
                        .accessibilityHint(title)
                    Button(L10n.string("Start")) { actions.start(suggestion) }
                        .parityProminentButton()
                        .accessibilityLabel(L10n.string("Start"))
                        .accessibilityHint(title)
                }
                .controlSize(.small)
                .font(.system(size: 12 * interfaceScale))
                .parityPointer()
                .disabled(busy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var startPlace: TaskSuggestionStartPlace {
        actions?.startPlace(suggestion) ?? TaskSuggestionStartPlace(startsInWorktree: suggestion.startsInNewWorktree)
    }

    private var placeWords: [String] { startPlace.words }

    private var summaryWords: String { startPlace.summary(tldr: suggestion.tldr) }

    private var summary: Text? {
        let parts = [placeWords.isEmpty ? nil : Text(placeWords.joined(separator: " · ")).foregroundStyle(.primary),
                     startPlace.settings.map { Text($0).foregroundStyle(.tertiaryText) },
                     suggestion.tldr.map { Text($0).foregroundStyle(.secondaryText) }].compactMap { $0 }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() { line = line + Text(" · ").foregroundStyle(.secondaryText) + part }
        return line
    }
}

private struct TaskSuggestionStatusRow: View {
    let suggestion: ConversationTaskSuggestion
    let status: String
    var isActive = false

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var title: String { suggestion.title ?? L10n.string("Untitled task") }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .foregroundStyle(isActive ? AnyShapeStyle(.primary) : .secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status)
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(.secondaryText)
        }
        .font(.system(size: 13 * interfaceScale))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.format("%@: %@", title, status))
    }
}

private struct TaskSuggestionStartedRow: View {
    let suggestion: ConversationTaskSuggestion
    let resolution: TaskSuggestionResolution
    let actions: TaskSuggestionActions?

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var title: String { suggestion.title ?? L10n.string("Untitled task") }

    var body: some View {
        let target = resolution.startedTaskID.flatMap { id in actions?.canOpenTask(id) == true ? id : nil }
        Button {
            if let target { actions?.openTask?(target) }
        } label: {
            HStack(spacing: 10) {
                Text(title)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.string("Started"))
                    .font(.system(size: 11 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                if target != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9 * interfaceScale, weight: .semibold))
                        .foregroundStyle(.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 13 * interfaceScale))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .parityPointer()
        .accessibilityLabel(L10n.format("%@: %@", title, L10n.string("Started")))
        .help(target == nil ? "" : L10n.format("Open session %@", title))
        .conversationLinkMenu(target.map(TaskLink.url), text: title) {
            if let target { actions?.openTask?(target) }
        }
    }
}

struct TaskSuggestionRailRow: View {
    let suggestion: ConversationTaskSuggestion

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskSuggestionActions) private var actions
    @State private var showsPrompt = false

    private var title: String { suggestion.title ?? L10n.string("Untitled task") }

    var body: some View {
        let progress = actions?.progress(suggestion.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { showsPrompt.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.bubble")
                            .font(.system(size: 11 * interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .frame(width: 16 * interfaceScale)
                            .accessibilityHidden(true)
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .help(title)
                .accessibilityLabel(title)
                .accessibilityValue(summaryWords)
                .popover(isPresented: $showsPrompt, arrowEdge: .leading) {
                    TaskSuggestionPromptPopover(title: suggestion.title, prompt: suggestion.prompt)
                }
                if progress == .starting {
                    Text(L10n.string("taskSuggestion.starting"))
                        .font(.system(size: 11.5 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                        .fixedSize()
                } else if let actions {
                    Button(L10n.string("Start")) { actions.start(suggestion) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .font(.system(size: 11.5 * interfaceScale))
                        .parityPointer()
                        .disabled(progress == .sending)
                        .accessibilityHint(title)
                    BackgroundTasksGhostButton(action: { actions.dismiss(suggestion.id) }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10 * interfaceScale, weight: .medium))
                            .foregroundStyle(.secondaryText)
                            .frame(width: 22, height: 22)
                    }
                    .help(L10n.format("Dismiss suggestion %@", title))
                    .accessibilityLabel(L10n.format("Dismiss suggestion %@", title))
                }
            }
            .frame(minHeight: 24)
            if let summary {
                summary
                    .font(.system(size: 11.5 * interfaceScale))
                    .lineLimit(2)
                    .padding(.leading, 16 * interfaceScale + 6)
            }
            if case let .failed(reason)? = progress {
                Text(reason)
                    .font(.system(size: 11.5 * interfaceScale))
                    .foregroundStyle(.badTint)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.leading, 16 * interfaceScale + 6)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var startPlace: TaskSuggestionStartPlace {
        actions?.startPlace(suggestion) ?? TaskSuggestionStartPlace(startsInWorktree: suggestion.startsInNewWorktree)
    }

    private var placeWords: [String] { startPlace.words }

    private var summaryWords: String { startPlace.summary(tldr: suggestion.tldr) }

    private var summary: Text? {
        let parts = [placeWords.isEmpty ? nil : Text(placeWords.joined(separator: " · ")).foregroundStyle(.secondaryText),
                     startPlace.settings.map { Text($0).foregroundStyle(.tertiaryText) }].compactMap { $0 }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() { line = line + Text(" · ").foregroundStyle(.tertiaryText) + part }
        return line
    }
}

private struct TaskSuggestionPromptPopover: View {
    let title: String?
    let prompt: String

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("taskSuggestion.popoverLabel"))
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
            if let title {
                Text(title)
                    .font(.system(size: 13 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                Text(prompt)
                    .font(.system(size: 12 * interfaceScale))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 360)
        }
        .padding(14)
        .frame(width: TaskSuggestionCard.maximumWidth)
    }
}
