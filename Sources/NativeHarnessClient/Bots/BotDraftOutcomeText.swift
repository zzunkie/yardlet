import Foundation

enum BotDraftOutcomeText {
    static func text(_ draft: BotDraft) -> String {
        let what = "\(draft.content.kind.rawValue) draft \(draft.id)"
        switch draft.status {
        case .sent:
            return "Yardlet sent the \(what) the person approved (send \(draft.sendID))."
        case .failed:
            return "Yardlet could not send the \(what): \(draft.outcome ?? "unknown reason"). "
                + "It stays a draft; the person can approve it again."
        case .uncertain:
            return "Yardlet does not know whether the \(what) went out (send \(draft.sendID)). "
                + "It asked the person to check. Do not send it again or draft it again until they answer."
        case .discarded:
            return "The person declined the \(what); Yardlet did not send it. Do not send it another way."
        case .waiting, .counting, .sending:
            return "The \(what) is \(draft.status.rawValue)."
        }
    }

    static func proposed(_ draft: BotDraft) -> String {
        var text = "Shown to the person as \(draft.content.kind.rawValue) draft \(draft.id). Nothing was sent. "
            + "Yardlet sends exactly this draft only after the person approves it, and the result comes back as a "
            + "later message. Do not ask again or send it another way."
        if draft.tainted {
            text += " This draft came from a turn that read outside content, so it needs the person's button press."
        }
        return text
    }
}
