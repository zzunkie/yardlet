import SwiftUI
import YardletMobileCore
import YardletRemote

struct HarnessSwitchHeader: View {
    let session: HostSession
    let taskID: String
    let state: RemoteHarnessSwitchState
    let returned: (String) -> Void
    @State private var isWorking = false
    @State private var preview: HandoffSheet.Source?

    var body: some View {
        switch state.phase {
        case .planned:
            bar {
                Text(HarnessSwitchWords.pickerNote(state) ?? "")
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .prepared:
            bar {
                VStack(alignment: .leading, spacing: 2) {
                    Text(HarnessSwitchWords.barTitle(state))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(YardletPalette.onSurface)
                    if let summary = HarnessSwitchWords.summary(state) {
                        Text(summary).font(.caption).foregroundStyle(YardletPalette.onSurfaceVariant)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .sheet(item: $preview) { HandoffSheet(session: session, taskID: taskID, source: $0) }
        case .uncertain:
            deliveryCard
        case .none, .sending, .deliveredWithoutReply:
            EmptyView()
        }
    }

    private func bar(@ViewBuilder _ text: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption.weight(.medium))
                .foregroundStyle(YardletPalette.onSurfaceVariant)
                .accessibilityHidden(true)
            text()
            Spacer(minLength: 4)
            if state.phase == .prepared, let switchID = state.id {
                Button("View") { preview = .waiting(switchID: switchID) }
            }
            if let switchID = state.id {
                Button("Cancel") { run { _ = await session.switchHarness(taskID, .cancel(switchID: switchID)) } }
            }
        }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.borderless)
        .disabled(isWorking)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var deliveryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(String(localized: "Yardlet couldn't tell whether your message reached \(state.targetName)"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(YardletPalette.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "questionmark.circle").foregroundStyle(YardletPalette.warningText)
            }
            Text("Nothing was sent again. If it arrived, continue here; otherwise go back and your message returns to the message box.")
                .font(.caption)
                .foregroundStyle(YardletPalette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            if let switchID = state.id {
                FlowLayout(spacing: 8) {
                    Button(String(localized: "Stay with \(state.targetName)")) {
                        run { _ = await session.switchHarness(taskID, .resolve(.keep, switchID: switchID)) }
                    }
                    .prominentButton()
                    Button(String(localized: "Go back to \(state.originName)")) {
                        run {
                            if let message = await session.undoHarnessSwitch(taskID, switchID: switchID) { returned(message) }
                        }
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(YardletPalette.onSurface)
                }
                .controlSize(.small)
                .disabled(isWorking)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        isWorking = true
        Task {
            await action()
            isWorking = false
        }
    }
}

struct HarnessSwitchDivider: View {
    let mark: RemoteHarnessSwitchMark
    let context: ItemContext
    @State private var preview: HandoffSheet.Source?

    var body: some View {
        HStack(spacing: 10) {
            rule
            HStack(spacing: 6) {
                Text(HarnessSwitchWords.markTitle(mark)).foregroundStyle(YardletPalette.onSurfaceVariant)
                if mark.hasHandoff == true {
                    Text(verbatim: "·").foregroundStyle(YardletPalette.onSurfaceVariant).accessibilityHidden(true)
                    Button(HarnessSwitchWords.markLink(mark)) { preview = .mark(mark) }
                        .buttonStyle(.plain)
                        .fontWeight(.medium)
                        .foregroundStyle(context.opensHandoffs ? YardletPalette.onSurface : YardletPalette.onSurfaceVariant)
                        .disabled(!context.opensHandoffs)
                }
            }
            .font(.footnote)
            .lineLimit(1)
            .fixedSize()
            rule
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
        .sheet(item: $preview) { HandoffSheet(session: context.session, taskID: context.taskID, source: $0) }
    }

    private var rule: some View {
        Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5)
    }
}

struct HarnessChoicesSection: View {
    let session: HostSession
    let taskID: String
    let state: RemoteHarnessSwitchState
    let refused: (String?) -> Void
    @State private var choosing: String?

    var body: some View {
        Section {
            ForEach(state.shownChoices, id: \.harness) { choice in
                if state.canChoose(choice) {
                    Button {
                        choose(choice)
                    } label: {
                        row(choice)
                    }
                    .disabled(choosing != nil)
                } else {
                    row(choice)
                }
            }
        } header: {
            Text("AI")
        } footer: {
            if let note = HarnessSwitchWords.pickerNote(state) { Text(note) }
        }
    }

    private func row(_ choice: RemoteHarnessSwitchChoice) -> some View {
        let isSelected = state.isSelected(choice)
        let isNormal = state.canChoose(choice) || isSelected
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.harnessName)
                    .foregroundStyle(isNormal ? YardletPalette.onSurface : YardletPalette.onSurfaceVariant)
                if let detail = detail(choice) {
                    Text(detail.text).font(.footnote).foregroundStyle(detail.isWarning ? YardletPalette.warningText : YardletPalette.onSurfaceVariant)
                }
            }
            Spacer(minLength: 8)
            if choosing == choice.harness {
                ProgressView().controlSize(.small)
            } else if choice.working == true {
                Text("Working").font(.caption).foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            if isSelected {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(YardletPalette.onSurface)
                    .accessibilityLabel(Text("Current"))
                    .accessibilityHidden(choice.current != true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func detail(_ choice: RemoteHarnessSwitchChoice) -> (text: String, isWarning: Bool)? {
        if let block = choice.block { return (HarnessSwitchWords.block(block), block == .limit) }
        guard let limit = choice.lowestLimit else { return nil }
        let remaining = UsageLimitRemaining(remainingPercent: limit.remainingPercent)
        return ("\(limit.name) \(remaining.text)", remaining.isLow)
    }

    private func choose(_ choice: RemoteHarnessSwitchChoice) {
        choosing = choice.harness
        refused(nil)
        Task {
            refused(await session.chooseHarness(taskID, choice.harness))
            choosing = nil
        }
    }
}
