import Foundation

enum BotMemoryBudget {
    static func tokens(_ text: String) -> Int {
        var ascii = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII { ascii += 1 } else { other += 1 }
        }
        return (ascii + 3) / 4 + other
    }

    static func tokens(of memories: [BotMemory]) -> Int {
        memories.filter { $0.status != .forgotten }.reduce(0) { $0 + tokens($1.text) }
    }

    static func overflow(adding text: String, replacing id: String? = nil, in memories: [BotMemory]) -> Int? {
        let kept = memories.filter { $0.id != id }
        let total = tokens(of: kept) + tokens(text)
        return total > BotLimits.memoryTokenBudget ? total : nil
    }
}

enum BotMemorySimilarity {
    static func score(_ left: String, _ right: String) -> Double {
        let a = grams(left)
        let b = grams(right)
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return 2 * Double(a.intersection(b).count) / Double(a.count + b.count)
    }

    static func similar(to text: String, among memories: [BotMemory], excluding id: String? = nil,
                        limit: Int = BotLimits.similarMemoriesShown) -> [BotMemory] {
        memories.filter { $0.status != .forgotten && $0.id != id }
            .map { ($0, score(text, $0.text)) }
            .filter { $0.1 >= BotLimits.similarMemoryScore }
            .sorted { $0.1 > $1.1 }
            .prefix(limit).map(\.0)
    }

    static func forgottenMatch(for text: String, among memories: [BotMemory]) -> BotMemory? {
        let key = BotMemoryText.normalizedKey(text)
        return memories.first { memory in
            memory.status == .forgotten
                && (memory.normalizedKey == key || score(text, memory.text) >= BotLimits.forgottenMatchScore)
        }
    }

    private static func grams(_ text: String) -> Set<String> {
        let key = BotMemoryText.normalizedKey(text)
        let grams = ConversationArchiveSearchTokenizer.bigrams(of: key)
        return grams.isEmpty ? Set(key.split(separator: " ").map(String.init)) : grams
    }
}

enum BotMemorySecrets {
    static func holdsSecret(_ text: String) -> Bool {
        CredentialText.scrub(text) != text || VaultSetupText.scrub(text) != text || namesSecretValue(text)
    }

    private static func namesSecretValue(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return codeNearby.firstMatch(in: text, range: range) != nil
            || passwordValue.firstMatch(in: text, range: range) != nil
    }

    private static let codeWords = #"otp|2fa|mfa|one[- ]time (?:code|password|passcode)|(?:verification|security|auth(?:entication)?|login|sign[- ]in|confirmation) code|passcode|pin|인증\s*(?:코드|번호)|보안\s*코드|확인\s*코드|일회용\s*(?:코드|비밀번호)|otp\s*번호"#

    private static let passwordWords = #"password|passwd|passphrase|pin|비밀번호|비번|암호|패스워드"#

    private static let codeNearby = try! NSRegularExpression(
        pattern: #"(?:(?<![\p{L}\p{N}])(?:"# + codeWords + #")[^\n\d]{0,24}(?<!\d)\d(?:[ -]?\d){3,9}(?!\d))"#
            + #"|(?:(?<!\d)\d(?:[ -]?\d){3,9}(?!\d)[^\n\d]{0,12}(?:"# + codeWords + #"))"#,
        options: [.caseInsensitive])

    private static let passwordValue = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])(?:"# + passwordWords + #")(?:\s*(?:[:=]|is|was|은|는|이|가)\s*|\s+)"#
            + #"["'“‘]?(?=\S*\d|\S*[^\p{L}\p{N}\s"'”’.,!?])[^\s"'”’]{4,}"#,
        options: [.caseInsensitive])
}
