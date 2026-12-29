import AppKit
import SwiftUI

struct ConversationSentMessage: View {
    let itemID: String
    let text: String
    let images: [TranscriptImageAttachment]
    var isSentByScheduledTask = false
    var claudeSchedule: ClaudeScheduledPrompt.Kind? = nil
    var attachments: CodexPromptAttachments? = nil
    var sentFromTask: TaskMessage? = nil
    var backgroundTaskNotice: ClaudeTaskNotification? = nil
    var isSystemNotice = false
    var phase: ConversationItemPhase = .completed
    var isHistoryMatch = false
    var recordedAt: Date? = nil

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskSuggestionActions) private var taskActions

    var body: some View {
        if let backgroundTaskNotice {
            noticeLine(backgroundTaskNotice.summary, symbol: "gearshape.2", label: L10n.string("Background task"))
        } else if isSystemNotice {
            noticeLine(text, symbol: "info.circle", label: L10n.string("Yardlet notice"))
        } else if let claudeSchedule {
            sentByClaudeSchedule(claudeSchedule)
        } else if let sentFromTask {
            receivedFromTask(sentFromTask)
        } else {
            sentByPerson
        }
    }

    private func noticeLine(_ words: String, symbol: String, label: String) -> some View {
        Label {
            ConversationNoticeText(itemID: itemID, words: words)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.yardlet(.callout, scale: interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ConversationMessageFrame(label: label, phase: phase, isHistoryMatch: isHistoryMatch))
    }

    @ViewBuilder
    private func receivedFromTask(_ message: TaskMessage) -> some View {
        if NewDesign.isOn {
            ConversationDesignTaskMessage(itemID: itemID, text: text, message: message)
                .modifier(ConversationMessageFrame(label: message.senderLabel, phase: phase,
                                                   isHistoryMatch: isHistoryMatch))
        } else {
            legacyReceivedFromTask(message)
        }
    }

    private func legacyReceivedFromTask(_ message: TaskMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            taskMessageLabel(message)
            receivedText(clip: .sentMessage)
            ForEach(Array(message.quotes.enumerated()), id: \.offset) { _, quote in
                quotedWords(quote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ConversationMessageFrame(label: message.senderLabel, phase: phase,
                                           isHistoryMatch: isHistoryMatch))
    }

    private func sentByClaudeSchedule(_ kind: ClaudeScheduledPrompt.Kind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 11 * interfaceScale))
                    .accessibilityHidden(true)
                Text(kind.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 12 * interfaceScale))
            .foregroundStyle(ConversationDesign.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            if !text.isEmpty {
                receivedText(clip: .scheduledTaskMessage)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ConversationMessageFrame(label: kind.label, phase: phase,
                                           isHistoryMatch: isHistoryMatch))
    }

    private func receivedText(clip: ConversationMessageClip) -> some View {
        ConversationClippedSentText(itemID: itemID, text: text, clip: clip)
            .padding(ConversationLayout.sentBubblePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.subtleFill.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: ConversationLayout.sentBubbleCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: ConversationLayout.sentBubbleCornerRadius)
                    .strokeBorder(ConversationDesign.sentBubbleBorder, lineWidth: 1)
            }
            .contextMenu {
                Button(L10n.string("Copy message")) {
                    TranscriptClipboard.copy(text)
                }
            }
    }

    private func quotedWords(_ quote: TaskMessage.Quote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(ParityTheme.separator)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(quote.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(quote.label)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(ConversationDesign.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 4)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sentByPerson: some View {
        let imagePaths = images.compactMap { $0.url?.isFileURL == true ? $0.url?.path(percentEncoded: false) : nil }
        let chips = attachments?.chips(imagePaths: imagePaths) ?? []
        return VStack(alignment: .trailing, spacing: 4) {
            if isSentByScheduledTask {
                scheduledTaskLabel
            }
            SentUserMessage(copyText: text, images: images, minimumLeadingSpace: ConversationLayout.sentMessageLeadingSpace,
                            recordedAt: recordedAt) {
                VStack(alignment: .trailing, spacing: 6) {
                    if !chips.isEmpty { CodexPromptAttachmentRow(chips: chips) }
                    if isSentByScheduledTask ? !text.isEmpty : (!text.isEmpty || (images.isEmpty && chips.isEmpty)) {
                        ConversationClippedSentText(
                            itemID: itemID, text: text,
                            clip: isSentByScheduledTask ? .scheduledTaskMessage : .sentMessage
                        )
                        .padding(ConversationLayout.sentBubblePadding)
                        .background(ParityTheme.userBubbleFill,
                                    in: RoundedRectangle(cornerRadius: ConversationLayout.sentBubbleCornerRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: ConversationLayout.sentBubbleCornerRadius, style: .continuous)
                                .strokeBorder(ConversationDesign.sentBubbleBorder, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .frame(maxWidth: ConversationLayout.sentBubbleMaximumWidth, alignment: .trailing)
                    }
                    if let modes = attachments?.modeTitles, !modes.isEmpty {
                        CodexPromptModes(titles: modes)
                    }
                }
            }
        }
        .modifier(ConversationMessageFrame(
            label: isSentByScheduledTask ? L10n.string("Scheduled task") : L10n.string("You"),
            phase: phase, isHistoryMatch: isHistoryMatch
        ))
    }

    @ViewBuilder
    private func taskMessageLabel(_ message: TaskMessage) -> some View {
        let label = HStack(spacing: 4) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 11 * interfaceScale))
                .accessibilityHidden(true)
            Text(message.senderLabel)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 12 * interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        if let id = UUID(uuidString: message.senderID), let taskActions, let open = taskActions.openTask,
           taskActions.canOpenTask(id) {
            Button { open(id) } label: { label }
                .buttonStyle(.plain)
                .help(L10n.string("Open the task that sent this message"))
                .accessibilityHint(L10n.string("Opens the task that sent this message"))
                .conversationLinkMenu(TaskLink.url(id), text: message.senderName) { open(id) }
        } else {
            label
        }
    }

    private var scheduledTaskLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: "clock")
                .font(.system(size: 11 * interfaceScale))
                .accessibilityHidden(true)
            Text(L10n.string("Sent by scheduled task"))
        }
        .font(.system(size: 12 * interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }
}

private struct ConversationNoticeText: View {
    let itemID: String
    let words: String

    @Environment(\.conversationFind) private var find
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let slot = find?.slot(for: .unit(itemID))
        var text = AttributedString(words)
        let fraction = ConversationFindStyle.mark(&text, query: slot?.query, active: slot?.active, key: .text,
                                                  scheme: colorScheme)
        return Text(text).conversationFindAnchor(fraction)
    }
}

private struct ConversationClippedSentText: View {
    let itemID: String
    let text: String
    let clip: ConversationMessageClip

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.conversationFind) private var find
    @State private var isExpanded = false
    @State private var height: CGFloat = 0
    @State private var heightAtLineCount: CGFloat = 0
    @State private var heightAtVisibleLines: CGFloat = 0

    var body: some View {
        let prefix = clip.prefix(of: text)
        let clips = clip.clips(isWhole: prefix.isWhole, height: height, heightAtLineCount: heightAtLineCount)
        let isFolded = clips && !isExpanded
        VStack(alignment: .leading, spacing: 0) {
            words(isExpanded ? text : prefix.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight in
                    if height != measuredHeight { height = measuredHeight }
                }
                .frame(height: isFolded && heightAtVisibleLines > 0 ? heightAtVisibleLines : nil, alignment: .top)
                .clipped()
                .background(alignment: .topLeading) {
                    if !isExpanded { measurements(prefix.text) }
                }
            if isFolded, clip.showsEllipsisLine {
                Text(verbatim: "…")
                    .font(ParityTheme.conversationFont(scale: interfaceScale))
                    .padding(.top, ParityTheme.proseLineSpacing * interfaceScale)
                    .accessibilityHidden(true)
            }
            if clips {
                toggle
                    .padding(.top, 6)
            }
        }
        .onChange(of: find?.slot(for: .unit(itemID)).active, initial: true) { _, active in
            if active != nil, !isExpanded,
               clip.clips(isWhole: prefix.isWhole, height: height, heightAtLineCount: heightAtLineCount) {
                isExpanded = true
            }
        }
    }

    private func words(_ shown: String) -> some View {
        TranscriptPlainText(text: shown)
            .environment(\.conversationFindSlot, find?.slot(for: .unit(itemID)))
    }

    private func measurements(_ folded: String) -> some View {
        ZStack(alignment: .topLeading) {
            measured(folded, lines: clip.lineCount) { height in
                if heightAtLineCount != height { heightAtLineCount = height }
            }
            measured(folded, lines: clip.visibleLineCount) { height in
                if heightAtVisibleLines != height { heightAtVisibleLines = height }
            }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func measured(_ folded: String, lines: Int, action: @escaping (CGFloat) -> Void) -> some View {
        Text(verbatim: folded)
            .font(ParityTheme.conversationFont(scale: interfaceScale))
            .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: action)
    }

    private var toggle: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(isExpanded ? L10n.string("Show less of a sent message") : L10n.string("Show more"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(ParityTheme.conversationFont(scale: interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .parityPointer()
    }
}

struct ConversationAgentMessage: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let itemID: String
    let harness: HarnessKind
    let text: String
    let isCommentary: Bool
    let isStreaming: Bool
    var providerPhase: String? = nil
    var isSummary = false
    var phase: ConversationItemPhase = .completed
    var copyDetails: String? = nil
    var isHistoryMatch = false
    var recordedAt: Date? = nil

    @Environment(\.conversationFind) private var find
    @Environment(\.conversationMessageActions) private var messageActions
    @Environment(\.conversationStreamedText) private var streamedText

    private var dialect: TranscriptMarkdownDialect { TranscriptMarkdownDialect(messagesOf: harness) }

    private var streamed: ConversationStreamedText.Message? {
        isStreaming ? streamedText?.message(for: itemID) : nil
    }

    private var shownText: String { streamed?.text ?? text }

    private var shownCopyDetails: String? { streamed.map(\.copyDetails) ?? copyDetails }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if isCommentary || isSummary {
                    label
                } else if let providerPhase {
                    Text(providerPhase)
                        .font(.yardlet(.caption2, scale: interfaceScale).monospaced()).fontDesign(nil)
                        .foregroundStyle(ConversationDesign.tertiary)
                }
                TranscriptMarkdownText(text: shownText, characterLimit: ConversationLayout.messageCharacterLimit,
                                       dialect: dialect)
                    .environment(\.conversationFindSlot, find?.slot(for: .unit(itemID)))
                    .environment(\.transcriptCopyDetails, shownCopyDetails)
                    .environment(\.transcriptItemID, itemID)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !isStreaming {
                HStack(spacing: 12) {
                    HoverRevealedAction {
                        TranscriptCopyButton(title: L10n.string("Copy response")) { dialect.copyText(text) }
                    }
                    ConversationMessageActionButtons(actions: messageActions)
                    if let recordedAt {
                        ConversationMessageTime(date: recordedAt)
                    }
                }
            }
        }
        .modifier(RevealsActionsOnHover())
        .padding(.vertical, 2)
        .contextMenu {
            if let copyDetails = shownCopyDetails {
                Button(L10n.string("Copy item details")) { TranscriptClipboard.copy(copyDetails) }
            }
        }
        .modifier(ConversationMessageFrame(label: harness.displayName, phase: phase, isHistoryMatch: isHistoryMatch))
        .accessibilityActions {
            if !isStreaming {
                Button(L10n.string("Copy response")) { TranscriptClipboard.copy(dialect.copyText(text)) }
                ForEach(messageActions) { action in
                    Button(action.title, action: action.perform)
                }
            }
        }
    }

    private var label: some View {
        let words = [isCommentary ? L10n.string("Commentary") : nil, isSummary ? L10n.string("Summarized") : nil]
            .compactMap { $0 }
        return HStack(spacing: 4) {
            if isCommentary {
                Text(L10n.string("Commentary"))
                    .font(.yardlet(.caption2, scale: interfaceScale).weight(.medium))
                    .foregroundStyle(ConversationDesign.secondary)
            }
            if isSummary {
                if isCommentary { Text(verbatim: "·").font(.yardlet(.caption2, scale: interfaceScale)).foregroundStyle(ConversationDesign.tertiary) }
                Text(L10n.string("Summarized"))
                    .font(.yardlet(.caption2, scale: interfaceScale))
                    .foregroundStyle(ConversationDesign.tertiary)
                    .help(L10n.string("A summary that came as thinking. Claude's own wording did not come through."))
            }
        }
        .conversationSelectionText(words.joined(separator: " · "))
    }
}

private struct ConversationMessageFrame: ViewModifier {
    let label: String
    let phase: ConversationItemPhase
    let isHistoryMatch: Bool

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 2)
            .background(isHistoryMatch ? ParityTheme.accent.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityValue(ConversationActivityAccessibility.value(phase: phase, isHistoryMatch: isHistoryMatch))
    }
}
