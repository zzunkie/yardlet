import SwiftUI

struct HarnessSwitchPickerNote: View {
    let harness: HarnessKind
    let text: String

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 8) {
            HarnessIdentityIcon(harness: harness, size: 14 * interfaceScale)
            Text(text)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

struct HarnessSwitchBar: View {
    let services: HarnessSwitchServices

    @State private var showsPreview = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let state = services.state
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 12 * interfaceScale, weight: .medium))
                .accessibilityHidden(true)
            if state.stage == .planned {
                Text(state.pickerNote ?? "").font(.parity(.control, scale: interfaceScale)).lineLimit(1)
                Spacer(minLength: 8)
                link(L10n.string("Cancel")) { services.cancelPlan() }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        title(state)
                        if let summary = state.barSummary {
                            Text(summary)
                                .font(.parity(.caption, scale: interfaceScale))
                                .foregroundStyle(ParityTheme.text2)
                                .fixedSize()
                        }
                    }
                    title(state)
                }
                Spacer(minLength: 8)
                link(L10n.string("View")) { showsPreview = true }
                    .popover(isPresented: $showsPreview, arrowEdge: .top) {
                        HarnessSwitchPreview(
                            title: L10n.format("What %@ receives", state.target.displayName), text: state.context,
                            notes: state.notes, mode: state.carry == nil ? nil : state.mode,
                            setMode: services.setMode, reading: services.reading(nil))
                    }
            }
        }
        .foregroundStyle(ParityTheme.text)
        .padding(.horizontal, 12)
        .frame(minHeight: 36 * interfaceScale)
        .background(ParityTheme.well, in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func title(_ state: HarnessHandoffState) -> some View {
        Text(state.barTitle).font(.parity(.control, scale: interfaceScale)).lineLimit(1)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .fixedSize()
            .parityPointer()
    }
}

struct HarnessSwitchDeliveryCard: View {
    let services: HarnessSwitchServices

    @State private var isWorking = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let state = services.state
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(ParityTheme.statusWarning)
                    .accessibilityHidden(true)
                Text(state.deliveryTitle)
                    .font(.parity(.control, weight: .medium, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.string("Nothing was sent again. If it arrived, continue here; otherwise go back and your message returns to the message box."))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L10n.format("Stay with %@", state.target.displayName)) { run(services.keep) }
                    .designButton(.primary, height: DesignMetrics.small)
                Button(L10n.format("Go back to %@", state.origin.displayName)) { run(services.undo) }
                    .designButton(.secondary, height: DesignMetrics.small)
            }
            .disabled(isWorking)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.well, in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        isWorking = true
        Task {
            await action()
            isWorking = false
        }
    }
}

struct HarnessSwitchComposerHeader: View {
    let services: HarnessSwitchServices

    var body: some View {
        switch services.state.stage {
        case .planned, .prepared: HarnessSwitchBar(services: services)
        case .uncertain: HarnessSwitchDeliveryCard(services: services)
        case .none, .sending, .deliveredWithoutReply: EmptyView()
        }
    }
}
