import SwiftUI

struct MailAIDraftCard: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    @FocusState private var isPromptFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var choices: [MailAIDraftAgentChoice] { center.availableDraftAgents() }

    private var selectedChoice: MailAIDraftAgentChoice? {
        if let id = window.aiDraft.selectedHarnessID, let found = choices.first(where: { $0.id == id }) {
            return found
        }
        return choices.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField(
                    L10n.string("Describe how you'd like to reply"),
                    text: Binding(
                        get: { window.aiDraft.promptText },
                        set: { window.aiDraft.promptText = $0 }
                    ),
                    prompt: Text(L10n.string("Describe how you'd like to reply"))
                        .foregroundStyle(ParityTheme.text2)
                )
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .focused($isPromptFocused)
                .disabled(window.aiDraft.isDrafting)
                .onSubmit { window.startAIDraft(in: center) }
                .accessibilityLabel(L10n.string("Drafting instructions"))

                DesignIconButton(systemName: "xmark", help: L10n.string("Close"), size: 26) {
                    window.aiDraft.closePrompt()
                }
            }
            .padding(.leading, 5)

            if let error = window.aiDraft.errorMessage {
                Text(error)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 5)
            }

            HStack(spacing: 6) {
                if window.aiDraft.isDrafting {
                    DesignSpinner(size: 12, label: L10n.string("Drafting…"))
                    Text(L10n.string("Drafting reply…"))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                } else {
                    Text(L10n.string("Tell the agent what to say, or leave blank for a quick draft."))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)

                if let selected = selectedChoice {
                    agentPicker(selected)
                }

                if window.aiDraft.isDrafting {
                    Button(L10n.string("Stop")) {
                        window.cancelAIDraft()
                    }
                    .designButton(.secondary, height: DesignMetrics.small)
                } else {
                    DesignIconButton(systemName: "arrow.up", help: L10n.string("Draft message"),
                                     isProminent: true, size: 30) {
                        window.startAIDraft(in: center)
                    }
                    .disabled(selectedChoice == nil)
                }
            }
            .padding(.leading, 5)
        }
        .padding(.leading, 13)
        .padding(.trailing, 10)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .designFloating(ParityRadius.composer)
        .onAppear { isPromptFocused = true }
    }

    @ViewBuilder private func agentPicker(_ selected: MailAIDraftAgentChoice) -> some View {
        let descriptor = HarnessCatalog.descriptor(for: HarnessKind(rawValue: selected.id))
        if choices.count > 1 {
            Menu {
                ForEach(choices) { choice in
                    Button {
                        window.aiDraft.selectedHarnessID = choice.id
                    } label: {
                        HStack {
                            Text(choice.modelTitle ?? choice.name)
                            if choice.id == selected.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                agentLabel(descriptor: descriptor, title: selected.modelTitle ?? selected.name, showsChevron: true)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .parityPointer()
            .disabled(window.aiDraft.isDrafting)
            .accessibilityLabel(L10n.string("Choose AI harness"))
            .accessibilityValue(selected.modelTitle ?? selected.name)
        } else {
            agentLabel(descriptor: descriptor, title: selected.modelTitle ?? selected.name, showsChevron: false)
        }
    }

    private func agentLabel(descriptor: HarnessDescriptor?, title: String, showsChevron: Bool) -> some View {
        HStack(spacing: 5) {
            if let descriptor {
                HarnessLogoView(descriptor: descriptor, size: 14 * scale)
            }
            Text(title)
                .font(.parity(.caption, weight: .medium, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5 * scale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26 * scale)
        .background(ParityTheme.selectedFill, in: Capsule())
    }
}
