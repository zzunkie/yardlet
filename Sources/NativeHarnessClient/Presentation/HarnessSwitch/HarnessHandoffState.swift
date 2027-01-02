import Foundation

struct HarnessHandoffCarry: Equatable {
    var mode: HarnessSwitchContextMode
    var userMessages = 0
    var omittedUserMessages = 0
    var agentReplies = 0
    var omittedAgentReplies = 0
    var changedFiles = 0
    var attachedImages = 0
    var sendsImagesAsPaths = false
    var includesTerminalTurns = true
}

extension HarnessHandoffCarry {
    init(_ carry: HarnessSwitchCarry, negotiatedImageInput: Bool?) {
        self.init(mode: carry.mode, userMessages: carry.userMessages, omittedUserMessages: carry.omittedUserMessages,
                  agentReplies: carry.agentReplies ?? 0, omittedAgentReplies: carry.omittedAgentReplies,
                  changedFiles: carry.changedFileCount,
                  attachedImages: carry.reattachedImages(negotiated: negotiatedImageInput).count,
                  sendsImagesAsPaths: carry.sendsImagesAsPaths(negotiated: negotiatedImageInput),
                  includesTerminalTurns: carry.readsOriginAppTurns)
    }
}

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
    var carry: HarnessHandoffCarry?
    var context = ""
    var message: String?

    static func make(record: SessionRecord, planned: HarnessKind?, negotiatedImageInput: Bool? = nil) -> HarnessHandoffState {
        let chain = record.sessionChain
        if let chain, let pending = chain.pending {
            var state = HarnessHandoffState(origin: chain.entry(pending.originEntryID)?.harness ?? record.harness,
                                           target: record.harness, isReturn: pending.isReturn,
                                           carry: pending.carry.map { .init($0, negotiatedImageInput: negotiatedImageInput) },
                                           context: pending.context, message: pending.send?.messageText)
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
                + L10n.counted(carry.changedFiles, "%lld changed file", "%lld changed files"),
        ]
        if carry.omittedUserMessages > 0 { parts.append(Self.omittedMessages(carry.omittedUserMessages)) }
        return parts.joined(separator: " · ")
    }

    var notes: [String] {
        guard let carry else { return [] }
        if carry.mode == .none { return [L10n.string("No record goes this time. The new AI receives only this message.")] }
        var notes: [String] = []
        if !carry.includesTerminalTurns {
            notes.append(L10n.string("Conversations held separately in the terminal aren't included."))
        }
        if carry.omittedUserMessages > 0 { notes.append(Self.omittedMessages(carry.omittedUserMessages)) }
        if carry.omittedAgentReplies > 0 {
            notes.append(carry.agentReplies == 0 ? Self.omittedReplies(carry.omittedAgentReplies)
                : L10n.counted(carry.agentReplies, "Only the latest AI reply is sent.", "Only the latest %lld AI replies are sent."))
        }
        if carry.sendsImagesAsPaths {
            notes.append(L10n.string("This AI doesn't take images, so only their locations go."))
        } else if carry.attachedImages > 0 {
            notes.append(L10n.counted(carry.attachedImages, "%lld image from your last message is attached again.",
                                      "%lld images from your last message are attached again."))
        }
        return notes
    }

    static func omittedMessages(_ count: Int) -> String {
        L10n.counted(count, "%lld older message was left out.", "%lld older messages were left out.")
    }

    static func omittedReplies(_ count: Int) -> String {
        L10n.counted(count, "%lld older AI reply was left out.", "%lld older AI replies were left out.")
    }

    var deliveryTitle: String {
        L10n.format("Yardlet couldn't tell whether your message reached %@", target.displayName)
    }
}

extension HarnessSwitchContextMode {
    var title: String {
        switch self {
        case .full: L10n.string("Key record")
        case .short: L10n.string("Shorter")
        case .none: L10n.string("Don't send")
        }
    }
}
