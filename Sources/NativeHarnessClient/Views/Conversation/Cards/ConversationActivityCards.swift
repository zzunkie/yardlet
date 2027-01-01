import AppKit
import SwiftUI

struct ConversationSubagentCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let subagent: ConversationSubagent
    let phase: ConversationItemPhase
    let actions: ConversationActions
    var copyDetails: String? = nil
    var isHistoryMatch = false

    var body: some View {
        ConversationActivityDisclosure(
            title: subagent.title, kindLabel: subagent.kind ?? L10n.string("Subagent"), phase: phase,
            isApproved: subagent.isApproved, copyDetails: copyDetails, isHistoryMatch: isHistoryMatch,
            hasDetails: hasDetails, harnessModel: .some(subagent.model), harnessLabel: subagent.harnessLabel
        ) {
            if let detail = subagent.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11 * interfaceScale, design: .monospaced)).fontDesign(nil)
                    .foregroundStyle(ConversationDesign.secondary)
                    .textSelection(.enabled)
            }
            if let input = subagent.input, !input.isEmpty {
                ConversationActivitySection(title: L10n.string("Input"), text: input,
                                            accessibilityLabel: L10n.string("Tool input"))
            }
            if let output = subagent.output, !output.isEmpty {
                ConversationActivitySection(title: L10n.string("Output"), text: output,
                                            accessibilityLabel: L10n.string("Tool output"))
            }
        } controls: {
            controls
        }
    }

    private var hasDetails: Bool {
        [subagent.detail, subagent.input, subagent.output].contains { $0?.isEmpty == false }
    }

    @ViewBuilder
    private var controls: some View {
        let routes = subagent.routes
        if !routes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    ForEach(Array(routes.enumerated()), id: \.offset) { _, route in
                        routeControls(route)
                    }
                }
                .parityLinkButton()
                .parityPointer()
                .font(.yardlet(.caption, scale: interfaceScale))
                ForEach(Array(routes.enumerated()), id: \.offset) { _, route in
                    if case let .harnessSubtask(_, activityID) = route,
                       let error = actions.subtaskControls?.error(activityID) {
                        Text(error).foregroundStyle(.badTint).font(.yardlet(.caption, scale: interfaceScale)).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func routeControls(_ route: ConversationSubagentRoute) -> some View {
        switch route {
        case let .codexThread(threadID):
            Button {
                actions.openCodexSubagent(threadID)
            } label: {
                HarnessSubtaskActionLabel(title: "Open child task", systemName: "arrow.right.circle")
            }
        case let .harnessSubtask(reference, activityID):
            if let controls = actions.subtaskControls {
                let activity = HarnessActivity(id: activityID, kind: subagent.kind ?? "", title: subagent.title,
                                               subtask: reference)
                if reference.hasConversation {
                    Button { controls.open(activity) } label: {
                        HarnessSubtaskActionLabel(title: "Open child task", systemName: "arrow.right.circle")
                    }
                }
                if phase == .running, reference.taskID != nil, reference.toolUseID?.isEmpty == false,
                   !subagent.isBackground, let runInBackground = controls.runInBackground {
                    Button { runInBackground(activity) } label: {
                        HarnessSubtaskActionLabel(
                            title: controls.isMovingToBackground(activityID) ? "Moving to background" : "Run in background",
                            systemName: "arrow.down.right.circle"
                        )
                    }
                    .disabled(controls.isMovingToBackground(activityID) || controls.isStopping(activityID))
                }
                if phase == .running, reference.taskID != nil, let stop = controls.stop {
                    Button { stop(activity) } label: {
                        HarnessSubtaskActionLabel(
                            title: controls.isStopping(activityID) ? "Stop requested" : "Stop task",
                            systemName: "stop.circle"
                        )
                    }
                    .disabled(controls.isStopping(activityID) || controls.isMovingToBackground(activityID))
                }
            }
        case let .yardletAgent(agentID, prompt):
            AgentRunControls(agentID: agentID, prompt: prompt)
        }
    }
}

enum ConversationActivityStatus {
    static func label(_ phase: ConversationItemPhase) -> String {
        switch phase {
        case .running: L10n.string("In progress")
        case .completed: L10n.string("Completed")
        case .failed: L10n.string("Failed")
        case .stopped: L10n.string("Stopped")
        }
    }

    static func shownLabel(_ phase: ConversationItemPhase) -> String? {
        guard NewDesign.isOn else { return label(phase) }
        return phase == .failed || phase == .stopped ? label(phase) : nil
    }
}

private struct ConversationActivityDisclosure<Details: View, Controls: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    let kindLabel: String
    let phase: ConversationItemPhase
    let isApproved: Bool
    let copyDetails: String?
    let isHistoryMatch: Bool
    let hasDetails: Bool
    let harnessModel: String??
    var harnessLabel: String? = nil
    @ViewBuilder let details: Details
    @ViewBuilder let controls: Controls

    @State private var isExpanded: Bool

    init(
        title: String, kindLabel: String, phase: ConversationItemPhase, isApproved: Bool, copyDetails: String?,
        isHistoryMatch: Bool, hasDetails: Bool, harnessModel: String?? = nil, harnessLabel: String? = nil,
        @ViewBuilder details: () -> Details,
        @ViewBuilder controls: () -> Controls
    ) {
        self.harnessModel = harnessModel
        self.harnessLabel = harnessLabel
        self.title = title
        self.kindLabel = kindLabel
        self.phase = phase
        self.isApproved = isApproved
        self.copyDetails = copyDetails
        self.isHistoryMatch = isHistoryMatch
        self.hasDetails = hasDetails
        self.details = details()
        self.controls = controls()
        _isExpanded = State(initialValue: phase == .failed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasDetails {
                DisclosureGroup(isExpanded: $isExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        details
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 7)
                } label: {
                    header
                }
            } else {
                header
            }
            controls
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .failed { isExpanded = true }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHistoryMatch ? ParityTheme.accent.opacity(0.45) : ParityTheme.separator, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(ConversationActivityAccessibility.value(phase: phase, isHistoryMatch: isHistoryMatch))
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(phase == .running ? ParityTheme.accent.opacity(0.08) : ParityTheme.subtleFill)
                Image(systemName: statusSymbol)
                    .font(.system(size: 11 * interfaceScale, weight: .semibold))
                    .foregroundStyle(phase == .failed ? ConversationDesign.failureInk : phase == .running ? ParityTheme.accent : ParityTheme.text2)
            }
            .frame(width: 26, height: 26)

            HStack(spacing: 7) {
                Text(title)
                    .font(.yardlet(.callout, scale: interfaceScale).weight(.medium))
                    .lineLimit(1)
                if kindLabel != title {
                    Text(kindLabel)
                        .font(.yardlet(.caption2, scale: interfaceScale).weight(.medium))
                        .foregroundStyle(ConversationDesign.tertiary)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(ParityTheme.subtleFill, in: Capsule())
                }
                if isApproved {
                    ConversationAllowedMark()
                }
                if let harnessLabel {
                    Text(harnessLabel)
                        .font(.system(size: 11 * interfaceScale))
                        .foregroundStyle(ConversationDesign.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                } else if case let .some(model) = harnessModel {
                    HarnessModelLabel(model: model)
                }
            }
            Spacer()
            if phase == .running {
                ConversationDesign.Spinner(controlSize: .small, isSpoken: true)
            }
            if let status = ConversationActivityStatus.shownLabel(phase) {
                Text(status)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(phase == .failed ? ParityTheme.statusBad : ParityTheme.text2)
            }
            ConversationCopyDetailsButton(details: copyDetails)
        }
    }

    private var statusSymbol: String {
        switch phase {
        case .running: "gearshape.2"
        case .completed: "checkmark"
        case .failed: "exclamationmark.triangle"
        case .stopped: "stop"
        }
    }
}

struct ConversationActivitySection: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    let text: String
    let accessibilityLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.yardlet(.caption2, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(ConversationDesign.tertiary)
            ConversationActivityText(text: text, accessibilityLabel: accessibilityLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ConversationActivityText: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    let text: String
    let accessibilityLabel: String

    var body: some View {
        let text = TerminalEscapes.stripped(text)
        if TranscriptCodeWindow(text, lineLimit: 12, characterLimit: 2_400).isTruncated {
            TranscriptTextReader(text: text, fontSize: 11 * interfaceScale, accessibilityLabel: accessibilityLabel)
                .frame(height: 280 * interfaceScale)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(text)
                .font(codeFont.font(ofSize: codeFont.size(11, scale: interfaceScale))).fontDesign(nil)
                .foregroundStyle(ConversationDesign.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ConversationAllowedMark: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(ConversationDesign.additionInk)
            Text(L10n.string("Allowed"))
        }
        .font(.yardlet(.caption2, scale: interfaceScale).weight(.medium))
        .foregroundStyle(ConversationDesign.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct ConversationCopyDetailsButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let details: String?
    @State private var didCopy = false

    var body: some View {
        if let details {
            Button {
                TranscriptClipboard.copy(TerminalEscapes.stripped(details))
                didCopy = true
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(ConversationDesign.tertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .accessibilityLabel(L10n.string("Copy item details"))
            .accessibilityValue(didCopy ? L10n.string("Copied item details") : "")
            .help(L10n.string("Copy item details"))
        }
    }
}

struct ConversationRunInTerminalButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let action: () -> Void

    static func offer(_ command: String, _ runInTerminal: ((String) -> Void)?) -> (() -> Void)? {
        guard let runInTerminal, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return { runInTerminal(command) }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "apple.terminal")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(ConversationDesign.tertiary)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel(L10n.string("Run in terminal"))
        .help(L10n.string("Run in terminal"))
    }
}

enum ConversationActivityAccessibility {
    static func value(phase: ConversationItemPhase, isHistoryMatch: Bool) -> String {
        [ConversationActivityStatus.label(phase), isHistoryMatch ? L10n.string("History match") : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}
