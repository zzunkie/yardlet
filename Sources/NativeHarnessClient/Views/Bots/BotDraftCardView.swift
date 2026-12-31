import SwiftUI

struct BotDraftCardView: View {
    let card: BotDraftCard
    let center: BotCenter
    var takesConfirm = false
    var takesEscape = true
    var edit: () -> Void = {}
    @Environment(\.yardletInterfaceScale) private var scale

    private var content: BotDraftContent { card.draft.content }

    private var isMessage: Bool { content.kind == .message }

    private var who: String {
        if isMessage { return content.subject }
        let first = content.recipients.first ?? content.channel
        return content.everyone.count > 1 ? L10n.format("%@ and %lld others", first, Int64(content.everyone.count - 1)) : first
    }

    private var title: String {
        switch (card.stage, content.kind) {
        case (.leaving, .invite): L10n.format("Sending the invitation to %@ soon", who)
        case (.leaving, .message): L10n.format("Sending to %@ soon", who)
        case (_, .message): L10n.format("Send this to %@?", who)
        case (.leaving, _): L10n.format("Sending mail to %@ soon", who)
        case (_, .invite): L10n.format("Send this invitation to %@?", who)
        default: L10n.format("Send this mail to %@?", who)
        }
    }

    var body: some View {
        DesignRequestPanel(symbol: content.kind == .invite ? "calendar.badge.plus" : isMessage ? "bubble.left" : "envelope", title: title) {
            if case .leaving = card.stage {} else { well }
            if card.changed || card.problem != nil {
                Text(card.problem ?? L10n.string("It changed since you saw it. Check it again."))
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
    }

    private var well: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isMessage {
                line(L10n.string("To"), content.everyone.joined(separator: ", "),
                     note: card.draft.firstTimeRecipients.isEmpty ? nil : L10n.string("First mail to this person"))
                if content.everyone.count > 1 {
                    line(L10n.string("People"), L10n.format("%lld people", Int64(content.everyone.count)))
                }
                line(L10n.string("Subject"), content.subject)
            }
            if !content.attachments.isEmpty {
                line(L10n.string("Attached"), content.attachments.map(\.name).joined(separator: ", "))
            }
            Text(content.body)
                .font(.parity(.body, scale: scale))
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
        }
        .foregroundStyle(ParityTheme.text)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func line(_ label: String, _ text: String, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(ParityTheme.text2).frame(width: 66 * scale, alignment: .leading)
            Text(text).lineLimit(2)
            if let note { Text(note).foregroundStyle(ParityTheme.warningText).fixedSize() }
        }
        .font(.parity(.control, scale: scale))
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch card.stage {
            case let .leaving(until):
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(BotText.countdown(until: until, now: context.date))
                        .font(.parity(.caption, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(ParityTheme.text2)
                }
                Spacer(minLength: 16)
                Button { center.stopSending(card) } label: {
                    if takesEscape { DesignKeyLabel(L10n.string("Cancel sending"), key: "esc") } else { Text(L10n.string("Cancel sending")) }
                }
                .designButton(.secondary)
                .keyboardShortcut(takesEscape ? MacShortcut.dismiss.binding : nil)
            case .first, .again:
                if card.stage == .again, card.mayOfferSendByWord {
                    Toggle(L10n.string("Allow sending by word"), isOn: Binding(get: { card.allowsWord },
                                                                                set: { center.allowWord($0, on: card) }))
                        .toggleStyle(.designCheckbox)
                        .font(.parity(.control, scale: scale))
                        .fixedSize()
                }
                Spacer(minLength: 16)
                Button(L10n.string("Don't send")) { center.dontSend(card) }
                    .designButton(.quiet)
                    .disabled(card.isAnswering)
                Button(L10n.string("Edit"), action: edit)
                    .designButton(.secondary)
                    .disabled(card.isAnswering)
                Button { center.send(card) } label: {
                    if takesConfirm, let key = MacShortcut.confirmBotCard.binding {
                        DesignKeyLabel(L10n.string("Send"), key: key.displayText)
                    } else {
                        Text(L10n.string("Send"))
                    }
                }
                .designButton(.primary)
                .keyboardShortcut(takesConfirm ? MacShortcut.confirmBotCard.binding : nil)
                .disabled(card.isAnswering)
            }
        }
    }
}
