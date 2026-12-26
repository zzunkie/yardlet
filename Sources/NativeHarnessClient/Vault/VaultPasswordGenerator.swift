import Foundation

struct PasswordRules: Equatable, Sendable {
    var required: [Set<Character>] = []
    var allowed: Set<Character> = []
    var minLength: Int?
    var maxLength: Int?
    var maxConsecutive: Int?

    static let asciiPrintable = Set((0x21...0x7e).map { Character(UnicodeScalar(UInt8($0))) })
    static let upper = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let lower = Set("abcdefghijklmnopqrstuvwxyz")
    static let digit = Set("0123456789")
    static let special = asciiPrintable.subtracting(upper).subtracting(lower).subtracting(digit)

    init(required: [Set<Character>] = [], allowed: Set<Character> = [], minLength: Int? = nil, maxLength: Int? = nil,
         maxConsecutive: Int? = nil) {
        self.required = required
        self.allowed = allowed
        self.minLength = minLength
        self.maxLength = maxLength
        self.maxConsecutive = maxConsecutive
    }

    init?(_ text: String) {
        var found = false
        for rule in text.split(separator: ";") {
            guard let colon = rule.firstIndex(of: ":") else { continue }
            let name = rule[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(rule[rule.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            switch name {
            case "required":
                let classes = Self.classes(value)
                guard !classes.isEmpty else { continue }
                required.append(classes)
            case "allowed":
                allowed.formUnion(Self.classes(value))
            case "minlength":
                guard let length = Int(value), length > 0 else { continue }
                minLength = max(minLength ?? 0, length)
            case "maxlength":
                guard let length = Int(value), length > 0 else { continue }
                maxLength = min(maxLength ?? .max, length)
            case "max-consecutive":
                guard let count = Int(value), count > 0 else { continue }
                maxConsecutive = min(maxConsecutive ?? .max, count)
            default:
                continue
            }
            found = true
        }
        guard found else { return nil }
    }

    private static func classes(_ value: String) -> Set<Character> {
        var characters = Set<Character>()
        var rest = Substring(value)
        while let first = rest.first {
            if first == "[" {
                let body = rest.dropFirst()
                var close = body.firstIndex(of: "]") ?? body.endIndex
                if close < body.endIndex, body[body.index(after: close)...].first == "]" { close = body.index(after: close) }
                characters.formUnion(body[..<close].filter { asciiPrintable.contains($0) })
                rest = close < body.endIndex ? body[body.index(after: close)...] : ""
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                switch rest[..<end].trimmingCharacters(in: .whitespaces).lowercased() {
                case "upper": characters.formUnion(upper)
                case "lower": characters.formUnion(lower)
                case "digit": characters.formUnion(digit)
                case "special": characters.formUnion(special)
                case "ascii-printable", "unicode": characters.formUnion(asciiPrintable)
                default: break
                }
                rest = rest[end...]
            }
            rest = rest.drop { $0 == "," || $0 == " " }
        }
        return characters
    }
}

enum VaultPasswordGenerator {
    typealias RandomBytes = @Sendable (_ count: Int) -> [UInt8]?

    static let systemRandomBytes: RandomBytes = { count in
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    static let defaultLength = 15
    static let maximumLength = 256
    static let lower = Set("abcdefghijkmnpqrstuvwxyz")
    static let upper = Set("ABCDEFGHJKLMNPQRSTUVWXYZ")
    static let digits = Set("23456789")
    static let symbols = Set("-_.:!")
    static let lookAlikes = Set("lIoO01")

    static let defaultRules = PasswordRules(required: [lower, upper, digits, symbols],
                                            allowed: lower.union(upper).union(digits))

    static func generate(rules: PasswordRules?, fieldMinLength: Int = 0, fieldMaxLength: Int = 0,
                         random: @escaping RandomBytes) -> String? {
        var rules = rules ?? defaultRules
        if rules.required.isEmpty && rules.allowed.isEmpty {
            rules.required = defaultRules.required
            rules.allowed = defaultRules.allowed
        }
        let required = rules.required.map(withoutLookAlikes)
        let alphabet = withoutLookAlikes(rules.required.reduce(rules.allowed) { $0.union($1) })
        let longest = [rules.maxLength, fieldMaxLength > 0 ? fieldMaxLength : nil].compactMap { $0 }.min()
        let shortest = max(rules.minLength ?? 0, fieldMinLength)
        var length = min(max(defaultLength, shortest), maximumLength)
        if let longest { length = min(length, longest) }
        length = max(length, 1)

        var draw = UnbiasedDraw(random: random)
        var password: [Character] = []
        for _ in 0..<1000 {
            guard let made = make(length: length, required: required, alphabet: alphabet, draw: &draw) else { return nil }
            password = made
            if let most = rules.maxConsecutive, longestRun(made) > most { continue }
            if String(made).contains("--") || String(made).contains("__") { continue }
            break
        }
        return String(password)
    }

    private static func make(length: Int, required: [Set<Character>], alphabet: Set<Character>,
                             draw: inout UnbiasedDraw) -> [Character]? {
        let alphabet = alphabet.sorted()
        var characters: [Character] = []
        for set in required.prefix(length) {
            guard let pick = draw.element(of: set.sorted()) else { return nil }
            characters.append(pick)
        }
        while characters.count < length {
            guard let pick = draw.element(of: alphabet) else { return nil }
            characters.append(pick)
        }
        for index in stride(from: characters.count - 1, to: 0, by: -1) {
            guard let other = draw.index(below: index + 1) else { return nil }
            characters.swapAt(index, other)
        }
        return characters
    }

    private static func withoutLookAlikes(_ set: Set<Character>) -> Set<Character> {
        let kept = set.subtracting(lookAlikes)
        return kept.isEmpty ? set : kept
    }

    private static func longestRun(_ characters: [Character]) -> Int {
        var longest = 0, run = 0
        var previous: Character?
        for character in characters {
            run = character == previous ? run + 1 : 1
            longest = max(longest, run)
            previous = character
        }
        return longest
    }
}

struct UnbiasedDraw {
    let random: VaultPasswordGenerator.RandomBytes
    private var buffer: [UInt8] = []

    init(random: @escaping VaultPasswordGenerator.RandomBytes) {
        self.random = random
    }

    mutating func index(below count: Int) -> Int? {
        guard count > 0 else { return nil }
        let range = UInt64(count)
        let limit = (UInt64(1) << 32) / range * range
        while true {
            guard let value = next() else { return nil }
            if UInt64(value) < limit { return Int(UInt64(value) % range) }
        }
    }

    mutating func element<T>(of elements: [T]) -> T? {
        index(below: elements.count).map { elements[$0] }
    }

    private mutating func next() -> UInt32? {
        if buffer.count < 4 {
            guard let more = random(256), more.count == 256 else { return nil }
            buffer += more
        }
        let value = buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        buffer.removeFirst(4)
        return value
    }
}
