import SwiftUI

struct CodexWorkSummaryLabel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let isRunning: Bool
    let startedAt: Date?
    let finishedTitle: String
    let isExpanded: Bool
    let canExpand: Bool

    @State private var firstObservedAt = Date()

    init(turn: CodexTurnState, isExpanded: Bool, canExpand: Bool) {
        isRunning = turn.status == .inProgress
        startedAt = turn.startedAt
        finishedTitle = CodexTurnProgressProjection.finishedTitle(
            status: turn.status,
            duration: CodexTurnProgressProjection.completedDuration(
                durationMilliseconds: turn.durationMilliseconds,
                startedAt: turn.startedAt,
                completedAt: turn.completedAt
            )
        )
        self.isExpanded = isExpanded
        self.canExpand = canExpand
    }

    init(turn: ConversationTurn, isExpanded: Bool, canExpand: Bool) {
        isRunning = turn.status == .running
        startedAt = turn.timing.startedAt
        finishedTitle = turn.workTimeTitle
        self.isExpanded = isExpanded
        self.canExpand = canExpand
    }

    static var fontSize: CGFloat { ConversationDesign.summaryFontSize }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsedSeconds = CodexTurnProgressProjection.elapsedSeconds(
                        startedAt: startedAt ?? firstObservedAt,
                        now: context.date
                    )
                    Text(L10n.format("Working for %lld seconds", elapsedSeconds))
                        .monospacedDigit()
                }
            } else {
                Text(finishedTitle)
                    .conversationSelectionText(finishedTitle)
            }

            if canExpand {
                DisclosureCaret(isOpen: isExpanded, size: 8 * interfaceScale)
                    .centeredOnCapHeight(ofTextSize: Self.fontSize * interfaceScale)
            }
        }
        .font(.system(size: Self.fontSize * interfaceScale))
        .foregroundStyle(ParityTheme.text2)
        .accessibilityElement(children: .combine)
    }
}
