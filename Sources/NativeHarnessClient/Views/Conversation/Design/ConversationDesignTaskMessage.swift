import SwiftUI

extension EnvironmentValues {
    @Entry var taskMessageSenders: TaskMessageSenderLookup?
}

struct ConversationDesignTaskMessage: View {
    let itemID: String
    let text: String
    let message: TaskMessage

    static let maximumWidth: CGFloat = DesignTaskMessageMetrics.maximumWidth

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskSuggestionActions) private var taskActions
    @Environment(\.taskMessageSenders) private var senders

    var body: some View {
        let sender = resolvedSender
        VStack(alignment: .leading, spacing: 7) {
            header(sender)
            ConversationDesignToldBox(itemID: itemID, text: text)
            ForEach(Array(message.quotes.enumerated()), id: \.offset) { _, quote in
                quoted(quote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resolvedSender: TaskMessageSender {
        let canOpen = UUID(uuidString: message.senderID).map { id in
            taskActions?.openTask != nil && taskActions?.canOpenTask(id) == true
        } ?? false
        return senders?.sender(of: message, canOpen: canOpen)
            ?? TaskMessageSender.resolve(message, receiver: .init(), peer: nil, canOpen: canOpen)
    }

    @ViewBuilder
    private func header(_ sender: TaskMessageSender) -> some View {
        HStack(spacing: 7) {
            TaskMessageSenderFace(face: sender.face, name: sender.name, size: DesignTaskMessageMetrics.face * interfaceScale)
            name(sender)
            if let detail = sender.detail {
                Text(detail)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
    }

    @ViewBuilder
    private func name(_ sender: TaskMessageSender) -> some View {
        let label = Text(sender.name)
            .font(.parity(.control, weight: .semibold, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .lineLimit(1)
            .truncationMode(.middle)
        if let id = sender.openableTaskID, let open = taskActions?.openTask {
            Button { open(id) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .help(L10n.string("Open the task that sent this message"))
                .accessibilityHint(L10n.string("Opens the task that sent this message"))
                .conversationLinkMenu(TaskLink.url(id), text: sender.name) { open(id) }
        } else {
            label
        }
    }

    private func quoted(_ quote: TaskMessage.Quote) -> some View {
        HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 1)
                .fill(ParityTheme.separator)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(quote.text)
                    .font(ParityTheme.conversationFont(scale: interfaceScale))
                    .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(quote.label)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 2)
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
    }
}

struct TaskMessageSenderFace: View {
    let face: TaskMessageSender.Face
    let name: String
    let size: CGFloat

    var body: some View {
        Group {
            switch face {
            case let .harness(harness):
                HarnessIdentityIcon(harness: harness, size: size)
            case let .bot(_, look?):
                BotFaceView(source: look, size: size)
            case .bot:
                ZStack {
                    Circle().fill(ParityTheme.selectedFill)
                    Text(name.first.map { String($0).uppercased() } ?? "·")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(ParityTheme.text2)
                }
            case .task:
                symbol("bubble.left.and.bubble.right")
            case .schedule:
                symbol("clock")
            case .externalAgent:
                symbol("point.3.connected.trianglepath.dotted")
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.75, weight: .medium))
            .foregroundStyle(ParityTheme.text2)
    }
}

struct ConversationDesignToldBox: View {
    let itemID: String
    let text: String

    static let lineLimit = DesignTaskMessageMetrics.lines
    private static let measuredClip = ConversationMessageClip(lineCount: lineLimit + 1)

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.conversationFind) private var find
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var wholeHeight: CGFloat = 0
    @State private var foldedHeight: CGFloat = 0

    private var shown: String {
        String(text.reversed().drop(while: \.isWhitespace).reversed())
    }

    var body: some View {
        let shown = shown
        let prefix = Self.measuredClip.prefix(of: shown)
        let folds = Self.folds(isWhole: prefix.isWhole, wholeHeight: wholeHeight, foldedHeight: foldedHeight)
        let slot = find?.slot(for: .unit(itemID))
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if isExpanded || !folds {
                    TranscriptPlainText(text: shown)
                        .environment(\.conversationFindSlot, slot)
                        .textSelection(.enabled)
                } else {
                    folded(prefix.text, slot: slot)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                if prefix.isWhole { measurements(prefix.text) }
            }
            if folds { toggle }
        }
        .padding(.horizontal, DesignTaskMessageMetrics.paddingX)
        .padding(.vertical, DesignTaskMessageMetrics.paddingY)
        .frame(maxWidth: ConversationDesignTaskMessage.maximumWidth, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: DesignTaskMessageMetrics.radius, style: .continuous)
                .strokeBorder(ParityTheme.separator, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button(L10n.string("Copy message")) { TranscriptClipboard.copy(text) }
        }
        .accessibilityAction(named: L10n.string("Copy message")) { TranscriptClipboard.copy(text) }
        .onChange(of: slot?.active, initial: true) { _, active in
            if active != nil, !isExpanded { isExpanded = true }
        }
        .onChange(of: find?.scrollRequest?.token) {
            if slot?.active != nil, !isExpanded { isExpanded = true }
        }
    }

    static func folds(isWhole: Bool, wholeHeight: CGFloat, foldedHeight: CGFloat) -> Bool {
        !isWhole || (foldedHeight > 0 && wholeHeight > foldedHeight + 1)
    }

    private func folded(_ words: String, slot: ConversationFindSlot?) -> some View {
        var attributed = AttributedString(words)
        let fraction = ConversationFindStyle.mark(&attributed, query: slot?.query, active: slot?.active, key: .text,
                                                  scheme: colorScheme)
        return prose(Text(attributed))
            .lineLimit(Self.lineLimit)
            .truncationMode(.tail)
            .conversationFindAnchor(fraction)
    }

    private func prose(_ text: Text) -> some View {
        text
            .font(ParityTheme.conversationFont(scale: interfaceScale))
            .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
            .foregroundStyle(ParityTheme.text)
    }

    private func measurements(_ words: String) -> some View {
        ZStack(alignment: .topLeading) {
            measured(words, lines: nil) { if wholeHeight != $0 { wholeHeight = $0 } }
            measured(words, lines: Self.lineLimit) { if foldedHeight != $0 { foldedHeight = $0 } }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func measured(_ words: String, lines: Int?, action: @escaping (CGFloat) -> Void) -> some View {
        prose(Text(verbatim: words))
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: action)
    }

    private var toggle: some View {
        Button {
            withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { isExpanded.toggle() }
        } label: {
            Text(isExpanded ? L10n.string("Show less") : L10n.string("Show more"))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.parity(.control, weight: .medium, scale: interfaceScale))
        .foregroundStyle(ParityTheme.text2)
        .parityPointer()
    }
}
