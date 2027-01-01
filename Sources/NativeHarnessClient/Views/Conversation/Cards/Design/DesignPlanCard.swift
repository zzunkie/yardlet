import SwiftUI

struct DesignPlanCard: View {
    let plan: String?
    var proceed: ConversationPlanProceed?
    var waitingBehind = 0
    var floats = true
    let onProceed: (ConversationPlanProceed.Mode?) -> Void
    let onRequestChanges: ((String) -> Void)?

    @State private var showsWholePlan = false
    @State private var isRequestingChanges = false
    @State private var changes = ""
    @State private var planHeight: CGFloat = 0
    @State private var confirming: ConversationPlanProceed.Mode?
    @FocusState private var isChangesFocused: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var previewHeight: CGFloat { DesignRequestMetrics.planHeight * interfaceScale }

    var body: some View {
        DesignRequestPanel(symbol: "list.bullet.clipboard", title: L10n.string("Proceed with this plan?"),
                           waiting: waitingBehind, floats: floats) {
            if let plan, !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                preview(plan)
            }
            if isRequestingChanges {
                changesField
            } else {
                buttons
            }
        }
        .accessibilityLabel(L10n.string("Proposed plan"))
        .alert(confirmation?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { mode in
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(confirmation?.confirm ?? L10n.string("Confirm"), role: .destructive) { onProceed(mode) }
        } message: { _ in
            Text(confirmation?.message ?? "")
        }
    }

    private var confirmation: ComposerPermissionSlot.Confirmation? {
        confirming.flatMap { ComposerSessionOptionsProjection.claudePermissionConfirmations[$0.value] }
    }

    private func choose(_ mode: ConversationPlanProceed.Mode) {
        if ComposerSessionOptionsProjection.claudePermissionConfirmations[mode.value] != nil {
            confirming = mode
        } else {
            onProceed(mode)
        }
    }

    private func preview(_ plan: String) -> some View {
        TranscriptMarkdownText(text: plan)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { planHeight = $0 }
            .frame(maxHeight: showsWholePlan ? nil : previewHeight, alignment: .top)
            .clipped()
            .mask {
                if !showsWholePlan, planHeight > previewHeight {
                    LinearGradient(stops: [.init(color: .black, location: DesignRequestMetrics.planFadeStart),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                } else {
                    Color.black
                }
            }
            .padding(.horizontal, 2)
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ParitySpace.s8) {
                wholePlanButton
                Spacer(minLength: ParitySpace.s8)
                changesButton
                proceedButton
            }
            VStack(alignment: .trailing, spacing: ParitySpace.s8) {
                HStack(spacing: ParitySpace.s8) {
                    wholePlanButton
                    Spacer(minLength: 0)
                    changesButton
                }
                proceedButton
            }
        }
    }

    @ViewBuilder
    private var wholePlanButton: some View {
        if plan != nil, planHeight > previewHeight {
            Button(L10n.string(showsWholePlan ? "Show less" : "View full plan")) { showsWholePlan.toggle() }
                .designButton(.quiet)
                .padding(.leading, -12)
        }
    }

    @ViewBuilder
    private var changesButton: some View {
        if onRequestChanges != nil {
            Button(L10n.string("Request changes")) {
                isRequestingChanges = true
                isChangesFocused = true
            }
            .designButton(.secondary)
        }
    }

    @ViewBuilder
    private var proceedButton: some View {
        let before = L10n.string("Returns to the mode used before planning")
        if let proceed {
            DesignSplitButton(kind: .primary, title: L10n.string("Proceed"),
                              menuLabel: L10n.string("Proceed with another mode"),
                              action: { onProceed(nil) }) {
                Text(L10n.string("Proceed"))
            } choices: {
                Button {
                    onProceed(nil)
                } label: {
                    Text(L10n.string("Proceed"))
                    Text(before)
                }
                Divider()
                ForEach(proceed.modes) { mode in
                    Button(Self.proceedTitle(mode)) { choose(mode) }
                }
            }
            .help(before)
        } else {
            Button(L10n.string("Proceed")) { onProceed(nil) }
                .designButton(.primary)
        }
    }

    private var changesField: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            TextField(designPrompt: L10n.string("What should change?"), text: $changes, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .font(.parity(.control, scale: interfaceScale))
                .focused($isChangesFocused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
                .accessibilityLabel(L10n.string("What should change?"))
                .onSubmit(sendChanges)
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                Button(L10n.string("Cancel")) { isRequestingChanges = false }
                    .designButton(.quiet)
                Button(L10n.string("Send")) { sendChanges() }
                    .designButton(.primary)
                    .disabled(changes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func sendChanges() {
        let text = changes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let onRequestChanges else { return }
        onRequestChanges(text)
        isRequestingChanges = false
    }

    static func proceedTitle(_ mode: ConversationPlanProceed.Mode) -> String {
        L10n.format("Proceed with “%@”", mode.name)
    }
}
