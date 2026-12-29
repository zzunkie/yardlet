import Foundation
import YardletAgentTools

enum ConversationArchiveSpeaker: String, Codable, Equatable, Hashable, Sendable {
    case person
    case assistant
    case task
    case externalAgent
    case scheduledTask
    case tool
    case system

    var isDirectPersonMessage: Bool {
        self == .person
    }

    static func classify(
        kind: ConversationArchiveItemKind,
        payload: ConversationArchivePayload
    ) -> ConversationArchiveSpeaker {
        switch kind {
        case .userMessage:
            let origin = payload.metadata?["origin"].flatMap(TranscriptRequestOrigin.init(rawValue:))
            let rawText = YardletContextEnvelope.personText(payload.text ?? "")
            if rawText.isEmpty, payload.attachments?.isEmpty != false, YardletContextEnvelope.parse(payload.text ?? "") != nil {
                return .system
            }
            if origin == .provider || CodexAsyncQuestionReply.isSkip(rawText) || YardletSystemNotice.parse(rawText) != nil {
                return .system
            }
            if let taskMessage = TaskMessage.parse(rawText) {
                if taskMessage.relation == .external
                    || taskMessage.senderID.hasPrefix(ExternalAgentToolCatalog.sessionPrefix) {
                    return .externalAgent
                }
                if taskMessage.relation == .itself {
                    return .scheduledTask
                }
                return .task
            }
            if ClaudeTaskNotification.parse(rawText) != nil {
                return .system
            }
            if origin == .scheduled || ConversationScheduledTaskMessage.parse(rawText) != nil {
                return .scheduledTask
            }
            if case .task = ClaudeScheduledPrompt.reading(rawText).kind {
                return .scheduledTask
            }
            return .person

        case .assistantMessage, .plan, .reasoning:
            return .assistant

        case .toolCall:
            return .tool

        case .permission, .error, .compaction, .usageLimit, .revision:
            return .system
        }
    }
}

struct ConversationArchiveSearchTerm: Equatable, Hashable, Sendable {
    let raw: String
    let exactForms: [String]
    let stems: [String]
    let lookupToken: String
    let lookupBigrams: [String]

    var isSingleCharacter: Bool {
        lookupBigrams.isEmpty
    }
}

enum ConversationArchiveSearch {
    static let defaultSnippetBeforeCharacters = 250
    static let defaultSnippetAfterCharacters = 350
    static let maxQueryTerms = 12
    static let maxTermBigrams = 6
    static let stemMatchMultiplier = 0.85

    struct MatchEvaluation: Equatable, Sendable {
        let matched: Bool
        let exactPhrase: Bool
        let score: Double
        let matchedTermCount: Int
        let bestAnchorToken: String?

        static let noMatch = MatchEvaluation(
            matched: false,
            exactPhrase: false,
            score: 0,
            matchedTermCount: 0,
            bestAnchorToken: nil
        )
    }

    struct RankKey: Equatable, Sendable {
        let exactPhrase: Bool
        let score: Double
        let isDirectPerson: Bool
        let timestamp: Date
        let sequence: Int64
    }

    private static let outerPunctuation = CharacterSet(charactersIn: ".,!?;:'\"()[]{}<>…·「」『』“”‘’")

    private static let koreanThreeCharParticles: Set<String> = [
        "에서는", "으로는", "에서도", "으로도", "에게는", "한테는",
        "까지는", "부터는", "이라는", "이라고", "이라도", "이라면",
        "이지만", "입니다", "습니다", "합니다", "했어요"
    ]

    private static let koreanTwoCharParticles: Set<String> = [
        "에서", "으로", "에게", "한테", "까지", "부터", "보다", "처럼",
        "만큼", "마저", "조차", "밖에", "이나", "이라", "이고", "이며",
        "이면", "인데", "인지", "이다", "이랑", "에는", "에도", "에만",
        "과는", "와는", "하고", "께서", "로서", "로써", "대로", "마다",
        "했다", "해서", "해요"
    ]

    private static let koreanOneCharParticles: Set<Character> = [
        "은", "는", "이", "가", "을", "를", "의", "에", "로", "도",
        "만", "과", "와", "랑", "께", "야", "요", "나", "며", "고",
        "면", "서", "라", "다", "지", "게", "씩", "쯤"
    ]

    static func termSpecs(from normalizedQuery: String) -> [ConversationArchiveSearchTerm] {
        var specs: [ConversationArchiveSearchTerm] = []
        var seen: Set<String> = []
        for raw in ConversationArchiveSearchTokenizer.terms(in: normalizedQuery) {
            guard seen.insert(raw).inserted else { continue }
            let core = trimOuterPunctuation(raw)
            var exactForms = [raw]
            if !core.isEmpty, core != raw {
                exactForms.append(core)
            }
            let stemSource = core.isEmpty ? raw : core
            let stems = koreanStems(of: stemSource).filter { !exactForms.contains($0) }
            let lookupToken = stems.last ?? stemSource
            let lookupBigrams = sampledBigrams(of: lookupToken, limit: maxTermBigrams)
            specs.append(ConversationArchiveSearchTerm(
                raw: raw,
                exactForms: exactForms,
                stems: stems,
                lookupToken: lookupToken,
                lookupBigrams: lookupBigrams
            ))
            if specs.count >= maxQueryTerms { break }
        }
        return specs
    }

    static func koreanStems(of token: String) -> [String] {
        let chars = Array(token)
        guard chars.count >= 3, let last = chars.last, isHangulSyllable(last) else { return [] }

        var result: [String] = []
        func appendIfNew(_ candidate: String) {
            guard candidate.count >= 2, !result.contains(candidate) else { return }
            result.append(candidate)
        }

        if chars.count >= 3, koreanOneCharParticles.contains(last) {
            appendIfNew(String(chars.dropLast(1)))
        }
        if chars.count >= 4 {
            let tail2 = String(chars.suffix(2))
            if koreanTwoCharParticles.contains(tail2) {
                appendIfNew(String(chars.dropLast(2)))
            }
        }
        if chars.count >= 5 {
            let tail3 = String(chars.suffix(3))
            if koreanThreeCharParticles.contains(tail3) {
                appendIfNew(String(chars.dropLast(3)))
            }
        }
        if result.isEmpty, chars.allSatisfy(isHangulSyllable) {
            appendIfNew(String(chars.dropLast(1)))
        }
        return result.sorted { $0.count > $1.count }
    }

    static func isHangulSyllable(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return false
        }
        return (0xAC00...0xD7A3).contains(scalar.value)
    }

    static func idf(documentFrequency: Int, totalDocuments: Int) -> Double {
        let total = Double(max(1, totalDocuments))
        let df = Double(max(0, min(documentFrequency, max(1, totalDocuments))))
        return log((total + 1.0) / (df + 1.0)) + 1.0
    }

    static func evaluate(
        normalizedText: String,
        normalizedQuery: String,
        terms: [ConversationArchiveSearchTerm],
        idfByTerm: [Double]
    ) -> MatchEvaluation {
        guard !terms.isEmpty else { return .noMatch }
        let exactPhrase = !normalizedQuery.isEmpty && normalizedText.contains(normalizedQuery)
        var score = 0.0
        var matchedCount = 0
        var bestAnchor: String?
        var bestAnchorWeight = -1.0

        for (index, term) in terms.enumerated() {
            let weight = index < idfByTerm.count ? idfByTerm[index] : 1.0
            if let matchedExact = term.exactForms.first(where: { normalizedText.contains($0) }) {
                matchedCount += 1
                score += weight
                if weight > bestAnchorWeight {
                    bestAnchorWeight = weight
                    bestAnchor = matchedExact
                }
            } else if let matchedStem = term.stems.first(where: { normalizedText.contains($0) }) {
                matchedCount += 1
                let stemWeight = weight * stemMatchMultiplier
                score += stemWeight
                if stemWeight > bestAnchorWeight {
                    bestAnchorWeight = stemWeight
                    bestAnchor = matchedStem
                }
            }
        }

        if matchedCount == 0, !exactPhrase {
            return .noMatch
        }
        return MatchEvaluation(
            matched: true,
            exactPhrase: exactPhrase,
            score: score,
            matchedTermCount: max(matchedCount, exactPhrase ? 1 : 0),
            bestAnchorToken: bestAnchor
        )
    }

    static func ranksBefore(_ lhs: RankKey, _ rhs: RankKey) -> Bool {
        if lhs.exactPhrase != rhs.exactPhrase { return lhs.exactPhrase }
        if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
        if lhs.isDirectPerson != rhs.isDirectPerson { return lhs.isDirectPerson }
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
        return lhs.sequence > rhs.sequence
    }

    static func snippet(
        from originalText: String,
        normalizedQuery: String,
        preferredAnchor: String?,
        terms: [ConversationArchiveSearchTerm],
        beforeCharacters: Int = defaultSnippetBeforeCharacters,
        afterCharacters: Int = defaultSnippetAfterCharacters
    ) -> (snippet: String, matchRange: Range<Int>?) {
        let scrubbed = CredentialText.scrub(originalText)
        let collapsed = collapseWhitespacePreservingCase(scrubbed)
        guard !collapsed.isEmpty else { return ("", nil) }

        let composed = collapsed.precomposedStringWithCanonicalMapping
        let chars = Array(composed)
        let totalWindow = max(1, beforeCharacters + afterCharacters)
        let matchRange = findMatchRange(
            in: composed,
            normalizedQuery: normalizedQuery,
            preferredAnchor: preferredAnchor,
            terms: terms
        )

        guard let matchRange else {
            let end = min(chars.count, totalWindow)
            let body = String(chars[0..<end])
            let text = end < chars.count ? body + "…" : body
            return (text, nil)
        }

        let matchStartOffset = composed.distance(from: composed.startIndex, to: matchRange.lowerBound)
        let matchEndOffset = composed.distance(from: composed.startIndex, to: matchRange.upperBound)

        var windowStart = max(0, matchStartOffset - beforeCharacters)
        var windowEnd = min(chars.count, matchEndOffset + afterCharacters)
        if chars.count <= totalWindow {
            windowStart = 0
            windowEnd = chars.count
        } else if windowEnd - windowStart < totalWindow {
            if windowStart == 0 {
                windowEnd = min(chars.count, totalWindow)
            } else if windowEnd == chars.count {
                windowStart = max(0, chars.count - totalWindow)
            }
        }

        let prefix = windowStart > 0 ? "…" : ""
        let suffix = windowEnd < chars.count ? "…" : ""
        let slice = String(chars[windowStart..<windowEnd])
        let snippetText = prefix + slice + suffix

        let prefixCount = prefix.count
        let relativeStart = prefixCount + (matchStartOffset - windowStart)
        let relativeEnd = prefixCount + (matchEndOffset - windowStart)
        let range = relativeStart < relativeEnd ? relativeStart..<relativeEnd : nil
        return (snippetText, range)
    }

    static func searchInMemory(
        items: [ConversationArchiveItem],
        searchableTextBySequence: [Int64: String]? = nil,
        query: ConversationArchiveSearchQuery
    ) -> [ConversationArchiveSearchHit] {
        let normalizedQuery = ConversationArchiveSearchTokenizer.normalize(query.query)
        let terms = termSpecs(from: normalizedQuery)
        let allowed = Set(query.scope.taskIDs)
        guard !terms.isEmpty, !allowed.isEmpty else { return [] }
        if let kinds = query.kinds, kinds.isEmpty { return [] }

        let scoped = items.filter { item in
            allowed.contains(item.taskID) && (query.kinds?.contains(item.kind) ?? true)
        }
        guard !scoped.isEmpty else { return [] }

        let normalizedTexts: [(item: ConversationArchiveItem, raw: String, norm: String)] = scoped.map { item in
            let raw = searchableTextBySequence?[item.sequence] ?? searchableText(for: item)
            return (item, raw, ConversationArchiveSearchTokenizer.normalize(raw))
        }

        var dfByTerm = Array(repeating: 0, count: terms.count)
        for entry in normalizedTexts {
            for (index, term) in terms.enumerated() {
                if entry.norm.contains(term.lookupToken)
                    || term.exactForms.contains(where: { entry.norm.contains($0) }) {
                    dfByTerm[index] += 1
                }
            }
        }
        let idfByTerm = dfByTerm.map { idf(documentFrequency: $0, totalDocuments: scoped.count) }

        struct Candidate {
            let item: ConversationArchiveItem
            let rawText: String
            let speaker: ConversationArchiveSpeaker
            let eval: MatchEvaluation
            let rank: RankKey
        }

        var candidates: [Candidate] = []
        for entry in normalizedTexts {
            let eval = evaluate(
                normalizedText: entry.norm,
                normalizedQuery: normalizedQuery,
                terms: terms,
                idfByTerm: idfByTerm
            )
            guard eval.matched else { continue }
            let speaker = ConversationArchiveSpeaker.classify(kind: entry.item.kind, payload: entry.item.payload)
            candidates.append(Candidate(
                item: entry.item,
                rawText: entry.raw,
                speaker: speaker,
                eval: eval,
                rank: RankKey(
                    exactPhrase: eval.exactPhrase,
                    score: eval.score,
                    isDirectPerson: speaker.isDirectPersonMessage,
                    timestamp: entry.item.timestamp,
                    sequence: entry.item.sequence
                )
            ))
        }

        candidates.sort { ranksBefore($0.rank, $1.rank) }
        return candidates.prefix(query.limit).map { candidate in
            let snippetResult = snippet(
                from: candidate.rawText,
                normalizedQuery: normalizedQuery,
                preferredAnchor: candidate.eval.bestAnchorToken,
                terms: terms
            )
            return ConversationArchiveSearchHit(
                taskID: candidate.item.taskID,
                sequence: candidate.item.sequence,
                itemKey: candidate.item.itemKey,
                version: candidate.item.version,
                position: candidate.item.position,
                kind: candidate.item.kind,
                speaker: candidate.speaker,
                timestamp: candidate.item.timestamp,
                snippet: snippetResult.snippet,
                matchRangeInSnippet: snippetResult.matchRange
            )
        }
    }

    static func searchableText(for item: ConversationArchiveItem) -> String {
        var parts: [String] = []
        if let text = item.payload.text.map({ item.kind == .userMessage ? YardletContextEnvelope.personText($0) : $0 }),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(text)
        }
        if let tool = item.payload.toolCall {
            parts.append(tool.toolName)
            if let args = tool.arguments, !args.isEmpty { parts.append(args) }
            if let out = tool.output, !out.isEmpty { parts.append(out) }
        }
        if let attachments = item.payload.attachments {
            for attachment in attachments {
                if let name = attachment.name, !name.isEmpty { parts.append(name) }
                if let location = attachment.location, !location.isEmpty { parts.append(location) }
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func trimOuterPunctuation(_ token: String) -> String {
        token.trimmingCharacters(in: outerPunctuation)
    }

    private static func sampledBigrams(of token: String, limit: Int) -> [String] {
        let chars = Array(token)
        guard chars.count >= 2 else { return [] }
        var ordered: [String] = []
        var seen: Set<String> = []
        for index in 0..<(chars.count - 1) {
            let gram = String([chars[index], chars[index + 1]])
            if seen.insert(gram).inserted {
                ordered.append(gram)
            }
        }
        guard ordered.count > limit else { return ordered }
        var sampled: [String] = []
        let lastIndex = ordered.count - 1
        for slot in 0..<limit {
            let pick = (slot * lastIndex) / (limit - 1)
            sampled.append(ordered[pick])
        }
        return sampled
    }

    private static func collapseWhitespacePreservingCase(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func findMatchRange(
        in composed: String,
        normalizedQuery: String,
        preferredAnchor: String?,
        terms: [ConversationArchiveSearchTerm]
    ) -> Range<String.Index>? {
        if !normalizedQuery.isEmpty, let exact = composed.range(of: normalizedQuery, options: [.caseInsensitive]) {
            return exact
        }
        if let preferredAnchor, !preferredAnchor.isEmpty,
           let anchorHit = composed.range(of: preferredAnchor, options: [.caseInsensitive]) {
            return anchorHit
        }
        for term in terms {
            for form in term.exactForms {
                if let hit = composed.range(of: form, options: [.caseInsensitive]) {
                    return hit
                }
            }
        }
        for term in terms {
            for stem in term.stems {
                if let hit = composed.range(of: stem, options: [.caseInsensitive]) {
                    return hit
                }
            }
        }
        return nil
    }
}
