import SwiftUI

struct BotRuleChangeCard: View {
    let proposal: BotRuleProposal
    let name: String
    var agent: String?
    let center: BotCenter
    var takesConfirm = true
    var takesEscape = true
    @Environment(\.yardletInterfaceScale) private var scale

    private var safeParts: [BotRuleProposal.Part] { proposal.safeParts }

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
            if let stops = Self.stopsReplying(proposal, agent: agent, center: center) {
                Text(stops)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 16)
                Button { center.cancel(proposal) } label: {
                    if takesEscape { DesignKeyLabel(L10n.string("Cancel"), key: "esc") } else { Text(L10n.string("Cancel")) }
                }
                .designButton(.secondary)
                .keyboardShortcut(takesEscape ? MacShortcut.dismiss.binding : nil)
                if !safeParts.isEmpty {
                    Button(safeParts.count == 1 ? L10n.format("Change only %@", Self.title(safeParts[0], proposal))
                           : L10n.string("Change all but the marked ones")) {
                        center.approve(proposal, onlySafeParts: true)
                    }
                    .designButton(.secondary)
                }
                Button { center.approve(proposal) } label: {
                    if takesConfirm, let key = MacShortcut.confirmBotCard.binding {
                        DesignKeyLabel(L10n.string("Change all"), key: key.displayText)
                    } else {
                        Text(L10n.string("Change all"))
                    }
                }
                .designButton(.primary)
                .keyboardShortcut(takesConfirm ? MacShortcut.confirmBotCard.binding : nil)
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
                        if let before = Self.value(part, before: true, proposal, center: center) {
                            Text(before)
                                .foregroundStyle(ParityTheme.text2)
                                .strikethrough()
                                .lineLimit(2)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10 * scale, weight: .semibold))
                                .foregroundStyle(ParityTheme.text2)
                        }
                        Text(Self.value(part, before: false, proposal, center: center) ?? "").fontWeight(.medium).lineLimit(3)
                    }
                }
                if part != .access, let warning = Self.warning(part, proposal) {
                    marked(warning)
                }
            }
        }
    }

    private func marked(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 11 * scale, weight: .medium))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ParityTheme.warningText)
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
        if proposal.widens(.access) {
            HStack(spacing: 6) {
                Image(systemName: "eye").font(.system(size: 11 * scale, weight: .medium))
                Text(L10n.format("It can newly see %@", (added.isEmpty ? after : added).map(\.title).joined(separator: ", ")))
            }
            .foregroundStyle(ParityTheme.warningText)
        }
    }

    static func stopsReplying(_ proposal: BotRuleProposal, agent: String?, center: BotCenter) -> String? {
        let agent = proposal.candidate.definition.agent ?? agent
        guard let agent, center.reasons(for: agent, access: proposal.before.access).isEmpty,
              !center.reasons(for: agent, access: proposal.candidate.definition.access).isEmpty else { return nil }
        return BotText.cannotReadMailOrCalendar(center.agentName(agent))
    }

    static func title(_ part: BotRuleProposal.Part, _ proposal: BotRuleProposal) -> String {
        switch part {
        case .job: L10n.string("Job")
        case .name: L10n.string("Name")
        case .look: L10n.string("Look")
        case .schedules:
            proposal.candidate.definition.schedules.count == 1
                ? proposal.candidate.definition.schedules[0].name ?? L10n.string("Schedule") : L10n.string("Schedule")
        case .events: L10n.string("Looks when")
        case .access: L10n.string("Can see")
        case .speaksFirst: L10n.string("When it speaks")
        case .agent: L10n.string("Replies with")
        case .device: L10n.string("Replies from")
        case .sendByWord: L10n.string("Send by word")
        case .memoryCleanup: L10n.string("Nightly tidy")
        case .other: L10n.string("Other")
        }
    }

    static func warning(_ part: BotRuleProposal.Part, _ proposal: BotRuleProposal) -> String? {
        guard proposal.widens(part) else { return nil }
        let names = proposal.widenings(part).compactMap { widening -> String? in
            switch widening {
            case let .schedule(name), let .event(name), let .otherField(name): name
            default: nil
            }
        }.joined(separator: ", ")
        return switch part {
        case .schedules: L10n.format("It will start on its own: %@", names)
        case .events: L10n.format("It will wake on its own: %@", names)
        case .agent: L10n.string("Another AI will read what it can see")
        case .device: L10n.string("It will work on another device")
        case .sendByWord: L10n.string("It can send when you say so in words, without this card")
        case .memoryCleanup: L10n.string("It will tidy what it knows each night on its own")
        case .other: L10n.format("Settings Yardlet doesn't show here changed in the file: %@", names)
        default: nil
        }
    }

    static func value(_ part: BotRuleProposal.Part, before: Bool, _ proposal: BotRuleProposal, center: BotCenter) -> String? {
        let definition = before ? proposal.before : proposal.candidate.definition
        switch part {
        case .job:
            let text = (before ? proposal.beforeInstructions : proposal.instructions)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? L10n.string("None") : text
        case .name: return definition.name
        case .look: return before ? nil : L10n.string("A new face")
        case .schedules: return triggers(definition.schedules)
        case .events: return triggers(definition.events)
        case .access: return BotAccessItem.items(in: definition.access).map(\.title).joined(separator: ", ")
        case .speaksFirst:
            return definition.speaksFirst == .never ? L10n.string("Only when you talk to it")
                : L10n.string("Only when there is something for you")
        case .agent: return definition.agent.map(center.agentName) ?? L10n.string("No AI chosen")
        case .device: return definition.device ?? L10n.string("None")
        case .sendByWord: return definition.sendByWord ? L10n.string("On") : L10n.string("Off")
        case .memoryCleanup: return definition.memoryCleanup == .daily ? L10n.string("On") : L10n.string("Off")
        case .other: return before ? nil : proposal.otherFields.joined(separator: ", ")
        }
    }

    private static func triggers(_ triggers: [BotTrigger]) -> String {
        let shown = triggers.filter(\.isEnabled).map { BotText.when($0.when) }
        return shown.isEmpty ? L10n.string("None") : shown.joined(separator: ", ")
    }
}
