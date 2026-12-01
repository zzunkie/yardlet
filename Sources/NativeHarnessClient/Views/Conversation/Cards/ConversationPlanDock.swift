import SwiftUI

/// The latest turn's checklist, kept in the composer's column while the transcript scrolls.
struct ConversationPlanDock: View, Equatable {
    let plan: ConversationPlan

    @State private var isExpanded = false
    @State private var listHeight: CGFloat = 0
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plan == rhs.plan
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.conversationPlanDock)
#endif
        VStack(spacing: 0) {
            header
            if isExpanded {
                Rectangle()
                    .fill(ParityTheme.separator)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                ScrollView {
                    VStack(alignment: .leading, spacing: ParitySpace.s8) {
                        if let explanation = plan.explanation, !explanation.isEmpty {
                            Text(explanation)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(plan.steps) { step in
                            ConversationPlanStepRow(step: step, isCurrent: step.status == .inProgress)
                        }
                    }
                    .font(.parity(.control, scale: interfaceScale))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ParitySpace.s12)
                    .padding(.vertical, ParitySpace.s8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(listHeight, 1), 160))
            }
        }
        .background(ParityTheme.elevated, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ParityTheme.separator).allowsHitTesting(false) }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ParityRadius.surface)
    }

    private var header: some View {
        let title = plan.headlineStep?.text ?? ""
        return Button { isExpanded.toggle() } label: {
            HStack(spacing: ParitySpace.s8) {
                Image(systemName: "checklist")
                    .foregroundStyle(.secondary)
                Text(title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(plan.completedCount)/\(plan.steps.count)")
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(.secondary)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.parity(.control, scale: interfaceScale))
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, ParitySpace.s4)
            .frame(minHeight: 30 * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(L10n.string("Task checklist"))
        .accessibilityValue([
            title,
            L10n.format("%lld of %lld done", Int64(plan.completedCount), Int64(plan.steps.count)),
            L10n.string(isExpanded ? "Expanded" : "Collapsed")
        ].joined(separator: ", "))
    }
}

/// A plan step as it reads in either the composer dock or the session rail.
struct ConversationPlanStepRow: View {
    let step: ConversationPlan.Step
    let isCurrent: Bool

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
            Image(systemName: symbol)
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 13 * interfaceScale)
                .accessibilityHidden(true)
            Text(step.text)
                .foregroundStyle(step.status == .completed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .fontWeight(isCurrent ? .semibold : .regular)
                .strikethrough(step.status == .completed, color: .secondary.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.text)
        .accessibilityValue(isCurrent ? L10n.string("In progress")
                            : step.status == .completed ? L10n.string("Completed") : L10n.string("Pending"))
    }

    private var symbol: String {
        switch step.status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.dotted.circle"
        case .pending, .unknown: "circle"
        }
    }

    private var tint: Color {
        if isCurrent { return ParityTheme.accent }
        return step.status == .completed ? .green : .secondary
    }
}
