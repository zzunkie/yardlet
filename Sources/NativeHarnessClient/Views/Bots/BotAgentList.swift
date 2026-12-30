import SwiftUI

struct BotAgentList: View {
    let agents: [BotAgentChoice]
    let selected: String?
    let reasons: (String) -> [BotAgentFitReason]
    let choose: (String) -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                if index > 0 { DesignRule().padding(.horizontal, 14) }
                row(agent)
            }
            if agents.isEmpty {
                Text(L10n.string("Connect an AI in Settings to reply with"))
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
    }

    private func row(_ agent: BotAgentChoice) -> some View {
        let why = reasons(agent.id).first.map(BotText.reason)
        return Button { choose(agent.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                HarnessIdentityIcon(harness: HarnessKind(rawValue: agent.id), size: 16 * scale)
                    .padding(.top, 1)
                    .opacity(why == nil ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.name).foregroundStyle(why == nil ? ParityTheme.text : ParityTheme.text2)
                    if let why {
                        Text(why)
                            .font(.parity(.caption, scale: scale))
                            .foregroundStyle(ParityTheme.text2)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if agent.id == selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundStyle(ParityTheme.text)
                        .accessibilityLabel(L10n.string("Chosen"))
                }
            }
            .font(.parity(.control, scale: scale))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(why != nil)
        .help(why ?? agent.name)
    }
}
