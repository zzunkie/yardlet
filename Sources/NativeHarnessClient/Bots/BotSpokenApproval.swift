import Foundation

enum BotSpokenApproval {
    enum Reading: Equatable, Sendable {
        case unrelated
        case approval
        case unclear
    }

    enum Decision: Equatable, Sendable {
        case notApproval
        case send(BotDraft)
        case showAgain([BotDraft], offerSendByWord: Bool)
    }

    static func read(_ text: String) -> Reading {
        let folded = text.precomposedStringWithCanonicalMapping.lowercased()
        let words = folded.unicodeScalars.split { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
        }.map { String(String.UnicodeScalarView($0)) }
        let mentionsSending = words.contains { word in sendStems.contains { word.hasPrefix($0) } }
        guard mentionsSending else { return .unrelated }
        let asks = folded.contains("?") || folded.contains("？")
            || words.contains { word in questionEndings.contains { word.hasSuffix($0) } }
        let pure = !asks && words.allSatisfy { sendWords.contains($0) || agreeWords.contains($0) }
            && words.contains { sendWords.contains($0) }
        return pure ? .approval : .unclear
    }

    static func decide(_ work: BotWork, receivedAt: Date, open: [BotDraft], sendByWord: Bool) -> Decision {
        guard read(work.text) == .approval, !open.isEmpty, work.kind == .person, work.senderID == nil else {
            return .notApproval
        }
        let waiting = open.filter { $0.status == .waiting }
        let single = open.count == 1 && waiting.count == 1 && !waiting[0].tainted && !work.readsExternalContent
            && !waiting[0].content.kind.sendsOnlyByButton
            && receivedAt > waiting[0].shownAt
        guard sendByWord, single, let draft = waiting.first else {
            return .showAgain(open.filter { $0.status != .counting }, offerSendByWord: !sendByWord && single)
        }
        return .send(draft)
    }

    private static let questionEndings = ["까", "까요", "니", "나요", "냐"]

    private static let sendStems = ["보내", "전송", "발송", "send"]

    private static let sendWords: Set<String> = [
        "보내", "보내줘", "보내줘요", "보내요", "보내세요", "보내주세요", "보내자", "보내도", "보내도돼", "보내도돼요",
        "보내라", "전송", "전송해", "전송해줘", "전송해주세요", "발송", "발송해", "발송해줘", "발송해주세요",
        "send"
    ]

    private static let agreeWords: Set<String> = [
        "응", "네", "예", "그래", "좋아", "좋아요", "오케이", "ㅇㅇ", "ㅇㅋ", "그럼", "이제", "지금", "바로", "그대로", "그거",
        "이거", "줘", "주세요", "돼", "돼요", "해", "해줘", "해주세요", "고마워", "부탁해", "ok", "okay", "yes", "yep", "yeah",
        "sure", "please", "go", "ahead", "and", "it", "now", "that", "this", "one", "thanks", "you"
    ]
}
