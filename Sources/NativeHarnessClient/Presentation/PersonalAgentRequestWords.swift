import Foundation

@MainActor
struct PersonalAgentRequestWords {
    enum Mark { case done, refused, expired, unknown, elsewhere, question, approval }

    struct Answer: Identifiable {
        let id: String
        let title: String
        let result: DotsInputResult?
        var isDestructive = false
        var isPrimary = false
    }

    let item: PersonalAgentInputRequest

    init(_ item: PersonalAgentInputRequest) { self.item = item }

    var isWaiting: Bool { item.phase == .answerable || item.phase == .sending }

    var title: String {
        switch item.request.kind {
        case let .approval(approval) where approval.family == .tool:
            [approval.toolName, approval.connectorName].compactMap { $0 }.first ?? L10n.string("Tool request")
        case let .approval(approval): approval.message
        case .form: message ?? L10n.string("Information requested")
        case let .unsupported(request):
            request.message.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.string("Request from your dot")
        }
    }

    private var message: String? { item.request.params["message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }

    private var isQuestion: Bool {
        if case .form = item.request.kind { return true }
        return false
    }

    var state: String {
        switch item.phase {
        case .closed(.allowed): isQuestion ? L10n.string("Answered") : L10n.string("Allowed")
        case .closed(.denied): isQuestion ? L10n.string("Declined") : L10n.string("Denied")
        case .closed(.answered), .closed(.resolved): L10n.string("Resolved")
        case .closed(.expired), .closed(.lapsed): L10n.string("Expired")
        case .unconfirmed: L10n.string("Status unknown")
        default:
            switch item.request.kind {
            case .unsupported: L10n.string("Can't be answered here")
            case .form: L10n.string("Answer required")
            case .approval: L10n.string("Approval required")
            }
        }
    }

    var mark: Mark {
        switch item.phase {
        case .closed(.allowed), .closed(.answered), .closed(.resolved): .done
        case .closed(.denied): .refused
        case .closed(.expired), .closed(.lapsed): .expired
        case .unconfirmed: .unknown
        default:
            switch item.request.kind {
            case .unsupported: .elsewhere
            case .form: .question
            case .approval: .approval
            }
        }
    }

    func limit(of approval: DotsApproval) -> (words: String, locksIt: Bool)? {
        guard isWaiting else { return nil }
        if approval.approveDisabled {
            return (L10n.string("Yardlet can't confirm what this change would do, so it can't be allowed here. You can deny it, or open the dot on the web."), false)
        }
        if approval.isExecutionBound {
            return (L10n.string("This change runs once. Allowing it can't be remembered."), false)
        }
        guard !approval.persist.isEmpty, item.offeredPersist.isEmpty else { return nil }
        return (item.changes.isEmpty
                ? L10n.string("This sends, pays, deletes or changes access, so it can only be allowed once.")
                : L10n.string("The details changed, so this needs a new answer and can only be allowed once."), true)
    }

    var answers: [Answer] {
        switch item.request.kind {
        case let .approval(approval):
            var answers = [Answer(id: "deny", title: L10n.string("Deny"), result: approval.deny, isDestructive: true)]
            if let cancel = approval.cancel {
                answers.append(.init(id: "cancel", title: L10n.string("Cancel"), result: cancel))
            }
            if item.offeredPersist.contains(.always), let allow = approval.allow(.always) {
                answers.append(.init(id: "always", title: L10n.string("Always allow"), result: allow))
            }
            if item.offeredPersist.contains(.session), let allow = approval.allow(.session) {
                answers.append(.init(id: "session", title: L10n.string("Allow this conversation"), result: allow))
            }
            let once = approval.family == .tool || !approval.persist.isEmpty
            answers.append(.init(id: "allow", title: once ? L10n.string("Allow once") : L10n.string("Allow"),
                                 result: approval.allow(), isPrimary: true))
            return answers
        case let .form(form, _):
            return [
                .init(id: "decline", title: L10n.string("Decline"), result: .decline, isDestructive: true),
                .init(id: "cancel", title: L10n.string("Cancel"), result: .cancel),
                .init(id: "submit", title: L10n.string("Submit"), result: DotsInputResult.submit(form, item.formInput),
                      isPrimary: true)
            ]
        case .unsupported:
            return []
        }
    }

    var missed: String {
        item.deadlineIsProviders
            ? L10n.string("The time to answer this request has run out, so Yardlet no longer takes an answer. Nothing was sent.")
            : L10n.string("Yardlet stops taking answers 30 minutes after a request arrives, so an old request isn't answered by mistake. Nothing was sent.")
    }

    static func timeLeft(until deadline: Date, now: Date) -> String {
        let minutes = Int(saturating: (deadline.timeIntervalSince(now) / 60).rounded(.up))
        return minutes <= 1 ? L10n.string("Expires in less than a minute") : L10n.format("Expires in %lld min", Int64(minutes))
    }

    static func problem(_ attempt: PersonalAgentInputRequest.Attempt) -> String {
        switch attempt {
        case let .notSent(failure): L10n.format("The answer was not sent. %@", failure.message)
        case .storage: L10n.string("Yardlet couldn't record this answer, so it was not sent.")
        case .uncertain: L10n.string("Couldn't confirm this request's status.")
        }
    }

    static func reason(_ reason: DotsUnsupportedRequest.Reason) -> String {
        switch reason {
        case .location: L10n.string("This request asks for your location. Yardlet can't share it.")
        case .userVerification: L10n.string("This request needs verification on your device. Yardlet can't complete it.")
        case .link: L10n.string("This request opens a sign-in or web page. Yardlet doesn't open it from here.")
        case .openAIForm, .form: L10n.string("This form has fields Yardlet can't fill in yet.")
        case .wallet: L10n.string("This request sets up a payment method. Yardlet can't complete it.")
        case .browserSignIn: L10n.string("This request signs in to a site in your dot's browser. Yardlet can't complete it.")
        case .emailCode: L10n.string("This request fills in an email verification code. Yardlet can't complete it.")
        case .toolSetup: L10n.string("This request connects or turns on a tool. Yardlet can't set it up yet.")
        case .unknownApproval, .unrecognized: L10n.string("Yardlet can't answer this kind of request yet.")
        }
    }
}

enum PersonalAgentConfirmation: Identifiable, Hashable {
    case stopWaiting(String)
    case keepUnreadableAnswer

    var id: Self { self }

    var title: String {
        self == .keepUnreadableAnswer ? L10n.string("Keep the unreadable answer as a backup?")
            : L10n.string("Stop waiting for this answer?")
    }

    var message: String {
        self == .keepUnreadableAnswer ? L10n.string("The unreadable answer will be kept as a backup beside it. Nothing is sent.")
            : L10n.string("The answer may already have arrived. Check the conversation before choosing again.")
    }

    var action: String {
        self == .keepUnreadableAnswer ? L10n.string("Keep as a backup") : L10n.string("Stop waiting")
    }
}

extension PersonalAgentOptionReply {
    var waitingWords: String {
        if needsRecovery {
            return L10n.string("A saved answer to a question could not be read. Keep it as a backup to answer questions again.")
        }
        if storageFailed { return PersonalAgentFailure.draftStorage.message }
        return L10n.string("An answer to a question that is no longer shown could not be confirmed. It may already have arrived.")
    }

    static func words(for problem: Problem) -> String {
        switch problem {
        case .changed: L10n.string("This question has changed or has already been answered.")
        case .unchecked: L10n.string("The question could not be checked. Try again.")
        case let .failure(failure): failure.message
        }
    }

    static func words(whileWaiting problem: Problem) -> String {
        problem == .failure(.deliveryUnknown)
            ? L10n.string("Delivery of your answer could not be confirmed. Refresh the conversation or send the same answer again.")
            : words(for: problem)
    }
}

struct PersonalAgentOptionState: Equatable {
    let picker: DotsOptionPicker
    let chosen: Int?
    let isAnswered: Bool
}

extension PersonalAgentConversation {
    var showsWaitingQuestion: Bool {
        let id = optionReply.pending?.replyToMessageID
        return visibleMessages.contains {
            $0.id == id && !$0.isDeleted && $0.author == .agent && DotsOptionPicker(metadata: $0.metadata) != nil
        }
    }

    var showsOptionStatus: Bool {
        optionReply.storageFailed || optionReply.pending != nil && !showsWaitingQuestion
    }

    func optionState(of message: PersonalAgentMessage) -> PersonalAgentOptionState? {
        guard let picker = DotsOptionPicker(metadata: message.metadata) else { return nil }
        let answers = visibleMessages.filter {
            !$0.isDeleted && $0.replyToMessageID == message.id && DotsOptionPicker.selection($0.metadata) != nil
        } + replies.optionAnswers(to: message.id)
        let chosen = picker.selected.flatMap { $0 >= 0 ? $0 : nil }
            ?? answers.last.flatMap { DotsOptionPicker.selection($0.metadata) }
        return PersonalAgentOptionState(picker: picker, chosen: chosen, isAnswered: picker.selected != nil || !answers.isEmpty)
    }
}
