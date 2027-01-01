import Foundation

struct HarnessHandoffState: Equatable {
    enum Stage: Equatable {
        case none
        case planned
        case prepared
        case sending
        case uncertain
        case deliveredWithoutReply
    }

    var stage: Stage = .none
    var origin: HarnessKind
    var target: HarnessKind
    var isReturn = false
    var carry: HarnessSwitchCarry?
    var context = ""
    var message: String?
    var negotiatedImageInput: Bool?

    static func make(record: SessionRecord, planned: HarnessKind?, negotiatedImageInput: Bool? = nil) -> HarnessHandoffState {
        let chain = record.sessionChain
        if let chain, let pending = chain.pending {
            var state = HarnessHandoffState(origin: chain.entry(pending.originEntryID)?.harness ?? record.harness,
                                           target: record.harness, isReturn: pending.isReturn, carry: pending.carry,
                                           context: pending.context, message: pending.send?.messageText,
                                           negotiatedImageInput: negotiatedImageInput)
            state.stage = switch pending.phase {
            case .prepared: .prepared
            case .sent: .sending
            case .uncertain: .uncertain
            case .deliveredWithoutReply: .deliveredWithoutReply
            }
            return state
        }
        guard let planned, planned != record.harness else { return HarnessHandoffState(origin: record.harness, target: record.harness) }
        let returns = chain?.entries.contains { $0.harness == planned && $0.providerSessionID != nil && $0.sessionGone != true }
        return HarnessHandoffState(stage: .planned, origin: record.harness, target: planned, isReturn: returns == true)
    }


    var mode: HarnessSwitchContextMode { carry?.mode ?? .full }

    var pickerNote: String? {
        switch stage {
        case .planned:
            L10n.format("%@ takes over when the current work ends.", target.displayName)
        case .prepared where mode == .none:
            L10n.format("From the next message, %@ takes over, without the conversation so far.", target.displayName)
        case .prepared:
            isReturn
                ? L10n.format("From the next message, %@ picks up again. Only what happened since goes with it.",
                              target.displayName)
                : L10n.format("From the next message, %@ takes over. The key record so far goes with it.",
                              target.displayName)
        default:
            nil
        }
    }

    var barTitle: String {
        if mode == .none { return L10n.string("The conversation so far stays behind") }
        return isReturn ? L10n.string("Only what happened since goes with it")
            : L10n.string("The conversation so far goes with this message")
    }

    var barSummary: String? {
        guard mode != .none, let carry else { return nil }
        var parts = [
            L10n.counted(carry.userMessages, "%lld message from you", "%lld messages from you") + ", "
                + L10n.counted(carry.changedFileCount, "%lld changed file", "%lld changed files"),
        ]
        if let omitted = omittedNote(carry) { parts.append(omitted) }
        return parts.joined(separator: " · ")
    }

    var notes: [String] {
        guard let carry else { return [] }
        if carry.mode == .none { return [L10n.string("No record goes this time. The new AI receives only this message.")] }
        var notes: [String] = []
        if !carry.readsOriginAppTurns { notes.append(L10n.string("Conversations held separately in the terminal aren't included.")) }
        if let omitted = omittedNote(carry) { notes.append(omitted) }
        let images = carry.reattachedImages(negotiated: negotiatedImageInput)
        if carry.sendsImagesAsPaths(negotiated: negotiatedImageInput) {
            notes.append(L10n.string("This AI doesn't take images, so only their locations go."))
        } else if !images.isEmpty {
            notes.append(L10n.counted(images.count, "%lld image from your last message is attached again.",
                                      "%lld images from your last message are attached again."))
        }
        notes.append(L10n.string("Reasoning, raw tool output and approvals never go."))
        return notes
    }

    private func omittedNote(_ carry: HarnessSwitchCarry) -> String? {
        guard carry.omittedMessages > 0 else { return nil }
        return L10n.counted(carry.omittedMessages, "%lld older message was left out.", "%lld older messages were left out.")
    }

    var deliveryTitle: String {
        L10n.format("Yardlet couldn't tell whether your message reached %@", target.displayName)
    }
}

extension HarnessSwitchContextMode {
    var title: String {
        switch self {
        case .full: L10n.string("Key record")
        case .short: L10n.string("Short summary")
        case .none: L10n.string("Don't send")
        }
    }
}
