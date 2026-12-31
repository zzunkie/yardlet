import SwiftUI

struct BotCallFace: View {
    let party: BotParty
    let center: BotCenter?
    var size: CGFloat = 20

    var body: some View {
        if party.kind == .bot, let bot = center?.bot(party.id) {
            BotFaceView(source: bot.face, size: size, name: bot.name)
        } else if party.kind == .otherAI, let descriptor = HarnessCatalog.descriptor(for: HarnessKind(rawValue: party.id)) {
            HarnessLogoView(descriptor: descriptor, size: size)
        } else {
            Image(systemName: party.kind == .task ? "text.bubble" : "person.crop.circle")
                .font(.system(size: size * 0.72, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct BotCallSpeaker: View {
    let party: BotParty
    let center: BotCenter?
    var label: String?
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            BotCallFace(party: party, center: center, size: 20 * scale)
            Text(label ?? party.name)
                .font(.parity(.body, scale: scale).weight(.semibold))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
        }
    }
}

struct BotGuestReply: View {
    let callee: BotCallee
    let center: BotCenter?
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        if !(callee.round > 1 && callee.isQuiet) {
            reply
        }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 6) {
            BotCallSpeaker(party: callee.party, center: center)
            switch callee.status {
            case .answered:
                TranscriptMarkdownText(text: callee.reply ?? "")
            case .waiting:
                HStack(spacing: 10) {
                    status(L10n.string("Working on it…"))
                    if let center, center.leadsWaiting(callee) {
                        Button(L10n.string("Stop")) { center.stopCall(callee.callID) }.designButton(.quiet)
                    }
                }
            case .failed:
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    status(L10n.format("Couldn't reply: %@", callee.reply?.isEmpty == false ? callee.reply ?? ""
                        : L10n.string("It didn't answer.")))
                    if let center, center.mayRetry(callee) {
                        Button(L10n.string("Retry")) { center.retry(callee) }.designButton(.quiet)
                    }
                }
            case .held:
                status(L10n.string("Waits until you continue."))
            case .stopped:
                status(L10n.string("Stopped."))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.parity(.control, scale: scale))
            .foregroundStyle(ParityTheme.text2)
    }
}

struct BotIncomingMessage: View {
    let party: BotParty
    let text: String
    let center: BotCenter?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BotCallSpeaker(party: party, center: center, label: L10n.format("From %@", party.name))
            TranscriptMarkdownText(text: text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BotContinueCard: View {
    let held: Int
    let onContinue: () -> Void
    let onStop: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.format("They talked %lld times without you. Keep going?", BotLimits.exchangesWithoutPerson))
                .font(.parity(.body, scale: scale).weight(.semibold))
                .foregroundStyle(ParityTheme.text)
            Text(held == 1 ? L10n.string("One message waits until you decide.")
                : L10n.format("%lld messages wait until you decide.", held))
                .font(.parity(.control, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            HStack(spacing: 8) {
                Spacer()
                Button(L10n.string("Stop"), action: onStop).designButton(.quiet)
                Button(L10n.string("Continue"), action: onContinue).designButton(.primary)
            }
        }
        .padding(14)
        .designFloating()
    }
}
