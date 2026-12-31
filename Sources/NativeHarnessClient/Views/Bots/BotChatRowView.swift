import SwiftUI

struct BotChatRowView: View {
    let row: BotChatRow
    let botID: String
    let center: BotCenter
    var isFocused = false
    var change: (String) -> Void = { _ in }
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        content
            .background {
                if isFocused {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ParityTheme.accentSoftFill).padding(-6)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch row.kind {
        case let .person(text):
            Text(text)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(ParityTheme.userBubbleFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.leading, 64)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case let .bot(text):
            TranscriptMarkdownText(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
        case let .remembered(memory):
            BotNoted(symbol: "bookmark", text: L10n.format("Remembered: %@", memory.text),
                     action: L10n.string("Undo")) { center.undo(memory, in: botID) }
        case let .promised(promise):
            BotNoted(symbol: "alarm", text: L10n.format("Promised: %@ · %@", promise.title, BotText.when(promise)),
                     action: L10n.string("Change")) { change(L10n.format("Change the promise “%@”: ", promise.title)) }
        case let .action(activity):
            BotNoted(symbol: activity.kind.hasPrefix("sent.") ? "paperplane" : "checkmark.circle",
                     text: BotText.activity(activity) ?? activity.summary, action: L10n.string("View")) { center.aboutBotID = botID }
        case let .notSent(item):
            VStack(alignment: .trailing, spacing: 5) {
                Text(item.text)
                    .font(.parity(.body, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(ParityTheme.userBubbleFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                HStack(spacing: 5) {
                    Image(systemName: "wifi.slash")
                    Text(L10n.string("Not sent. It goes out when the device is back."))
                }
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            }
            .padding(.leading, 64)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case let .failed(message):
            BotNoted(symbol: "exclamationmark.circle", text: L10n.format("Couldn't reply: %@", message))
        case let .guest(callee):
            BotGuestReply(callee: callee, center: center)
        case let .asked(callee, text):
            BotNoted(symbol: "arrow.turn.up.right", text: L10n.format("Asked %@: %@", callee.party.name,
                                                                       BotCallText.oneLine(text)))
        case let .incoming(party, text):
            BotIncomingMessage(party: party, text: text, center: center)
        }
    }
}

struct BotNoted: View {
    let symbol: String
    let text: String
    var action: String?
    var perform: () -> Void = {}
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12 * scale, weight: .medium))
                .frame(width: 17 * scale)
                .accessibilityHidden(true)
            Text(text).lineLimit(1).truncationMode(.tail)
            if let action {
                Button(action, action: perform)
                    .designButton(.quiet, height: 24)
                    .padding(.leading, -4)
            }
        }
        .font(.parity(.control, scale: scale))
        .foregroundStyle(ParityTheme.text2)
    }
}

struct BotDateRule: View {
    let date: Date
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 12) {
            DesignRule()
            Text(BotText.dateRule(date))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize()
            DesignRule()
        }
    }
}
