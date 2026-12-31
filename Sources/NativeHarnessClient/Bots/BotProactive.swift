import Foundation

enum BotProactive {
    static let quietReply = "[[nothing-to-report]]"
    static let checkedNothing = "Checked, nothing to do"

    static func isQuiet(_ reply: String, for work: BotWork) -> Bool {
        (work.kind.mayStayQuiet || work.mayStayQuiet) && isQuietToken(reply)
    }

    static func isQuietToken(_ reply: String) -> Bool {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
            .subtracting(["[", "]"])
        let trimmed = reply.trimmingCharacters(in: edges)
        guard trimmed.hasPrefix("[["), trimmed.hasSuffix("]]"), trimmed.count >= 4 else { return false }
        let inner = trimmed.dropFirst(2).dropLast(2).filter { !$0.isWhitespace }
        return "[[" + inner.lowercased() + "]]" == quietReply
    }
}

enum BotProactiveNotice: Equatable, Sendable {
    enum PauseReason: String, Equatable, Sendable {
        case repeatedFailures
        case targetMissing
    }

    case promisePaused(BotPromise, PauseReason)
    case schedulePaused(botID: String, key: String, name: String)
    case digestUnopened(botID: String, source: String, title: String)
    case blocked(botID: String, name: String, message: String)
    case tidied(BotMemoryTidyRun)

    var botID: String {
        switch self {
        case let .promisePaused(promise, _): promise.botID
        case let .digestUnopened(botID, _, _), let .blocked(botID, _, _), let .schedulePaused(botID, _, _): botID
        case let .tidied(run): run.botID
        }
    }
}
