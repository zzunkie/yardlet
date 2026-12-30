import SwiftUI

struct BotRuleChangeCard: View {
    let proposal: BotRuleProposal
    let name: String
    let center: BotCenter
    @Environment(\.yardletInterfaceScale) private var scale

    private var narrowParts: [BotRuleProposal.Part] { proposal.parts.filter { $0 != .access } }
    private var splits: Bool { proposal.widensAccess && !narrowParts.isEmpty }

    var body: some View {
        DesignRequestPanel(symbol: "slider.horizontal.3", title: L10n.format("Change %@ like this?", name)) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(proposal.parts, id: \.self) { part in row(part) }
            }
            .font(.parity(.control, scale: scale))
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            HStack(spacing: 8) {
                Spacer(minLength: 16)
                Button { center.cancel(proposal) } label: { DesignKeyLabel(L10n.string("Cancel"), key: "esc") }
                    .designButton(.secondary)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
                if splits {
                    Button(narrowParts.count == 1 ? L10n.format("Change only %@", Self.title(narrowParts[0], proposal))
                           : L10n.string("Change all but what it can see")) {
                        center.approve(proposal, keeping: .access)
                    }
                    .designButton(.secondary)
                }
                Button { center.approve(proposal) } label: { DesignKeyLabel(L10n.string("Change all"), key: "↩") }
                    .designButton(.primary)
            }
        }
    }

    @ViewBuilder private func row(_ part: BotRuleProposal.Part) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Self.title(part, proposal))
                .foregroundStyle(ParityTheme.text2)
                .frame(width: 92 * scale, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                if part == .access {
                    access
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(Self.value(part, before: true, proposal))
                            .foregroundStyle(ParityTheme.text2)
                            .strikethrough()
                            .lineLimit(2)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .foregroundStyle(ParityTheme.text2)
                        Text(Self.value(part, before: false, proposal)).fontWeight(.medium).lineLimit(3)
                    }
                }
            }
        }
    }

    @ViewBuilder private var access: some View {
        let before = BotAccessItem.items(in: proposal.before.access)
        let after = BotAccessItem.items(in: proposal.candidate.definition.access)
        let added = after.filter { !before.contains($0) }
        let kept = after.filter { before.contains($0) }
        let removed = before.filter { !after.contains($0) }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !kept.isEmpty { Text(kept.map(\.title).joined(separator: ", ")).foregroundStyle(ParityTheme.text2) }
            if !removed.isEmpty { Text(removed.map(\.title).joined(separator: ", ")).foregroundStyle(ParityTheme.text2).strikethrough() }
            if !added.isEmpty { Text(added.map(\.title).joined(separator: ", ")).fontWeight(.semibold) }
        }
        if !added.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "eye").font(.system(size: 11 * scale, weight: .medium))
                Text(L10n.format("It can newly see %@", added.map(\.title).joined(separator: ", ")))
            }
            .foregroundStyle(ParityTheme.warningText)
        }
    }

    static func title(_ part: BotRuleProposal.Part, _ proposal: BotRuleProposal) -> String {
        switch part {
        case .job: L10n.string("Job")
        case .schedules:
            proposal.candidate.definition.schedules.count == 1
                ? proposal.candidate.definition.schedules[0].name ?? L10n.string("Schedule") : L10n.string("Schedule")
        case .access: L10n.string("Can see")
        case .speaksFirst: L10n.string("When it speaks")
        }
    }

    static func value(_ part: BotRuleProposal.Part, before: Bool, _ proposal: BotRuleProposal) -> String {
        let definition = before ? proposal.before : proposal.candidate.definition
        switch part {
        case .job:
            let text = (before ? proposal.beforeInstructions : proposal.instructions)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? L10n.string("None") : text
        case .schedules:
            let shown = definition.schedules.filter(\.isEnabled).map { BotText.when($0.when) }
            return shown.isEmpty ? L10n.string("None") : shown.joined(separator: ", ")
        case .access:
            return BotAccessItem.items(in: definition.access).map(\.title).joined(separator: ", ")
        case .speaksFirst:
            return definition.speaksFirst == .never ? L10n.string("Only when you talk to it")
                : L10n.string("Only when there is something for you")
        }
    }
}
