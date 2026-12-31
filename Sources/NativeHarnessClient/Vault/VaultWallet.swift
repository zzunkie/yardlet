import Foundation

struct VaultWallet: Codable, Equatable, Sendable {
    var addresses: [VaultAddress] = []
    var cards: [VaultCard] = []

    var isEmpty: Bool { addresses.isEmpty && cards.isEmpty }
}

struct VaultAddress: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var organization = ""
    var street = ""
    var city = ""
    var region = ""
    var postalCode = ""
    var country = ""
    var phone = ""
    var email = ""

    var values: [String: String] {
        let lines = street.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let names = Self.names(in: name)
        return ["name": name, "given-name": names.given, "family-name": names.family,
                "organization": organization, "street-address": lines.joined(separator: "\n"),
                "address-line1": lines.first ?? "", "address-line2": lines.dropFirst().joined(separator: " "),
                "address-level2": city, "address-level1": region, "postal-code": postalCode, "country": country,
                "tel": phone, "email": email].filter { !$1.isEmpty }
    }

    init?(values: [String: String]) {
        func value(_ key: String) -> String { (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let lines = [value("street-address")] + ["address-line1", "address-line2", "address-line3"].map(value)
        street = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        name = value("name").isEmpty ? Self.name(given: value("given-name"), family: value("family-name")) : value("name")
        organization = value("organization")
        city = value("address-level2")
        region = value("address-level1")
        postalCode = value("postal-code")
        country = value("country")
        phone = value("tel")
        email = value("email")
        guard !street.isEmpty, !city.isEmpty || !postalCode.isEmpty else { return nil }
    }

    init(name: String = "", organization: String = "", street: String = "", city: String = "", region: String = "",
         postalCode: String = "", country: String = "", phone: String = "", email: String = "") {
        self.name = name
        self.organization = organization
        self.street = street
        self.city = city
        self.region = region
        self.postalCode = postalCode
        self.country = country
        self.phone = phone
        self.email = email
    }

    static func names(in name: String) -> (given: String, family: String) {
        let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, parts.allSatisfy(isHangul), parts[1].count > 1,
           parts[0].count == 1 || longFamilyNames.contains(parts[0]) {
            return (parts[1], parts[0])
        }
        guard parts.count == 1, isHangul(name), (2...5).contains(name.count) else {
            return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
        let family = name.count > 2 && longFamilyNames.contains(String(name.prefix(2))) ? 2 : 1
        return (String(name.dropFirst(family)), String(name.prefix(family)))
    }

    static func name(given: String, family: String) -> String {
        let joined = family + given
        if isHangul(joined), names(in: joined) == (given, family) { return joined }
        return [given, family].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let longFamilyNames: Set<String> = ["남궁", "황보", "제갈", "사공", "선우", "서문", "독고", "동방"]

    private static func isHangul(_ text: String) -> Bool {
        let letters = text.precomposedStringWithCanonicalMapping.unicodeScalars
        return !letters.isEmpty && letters.allSatisfy { (0xAC00...0xD7A3).contains($0.value) }
    }

    var summary: String {
        [name, place].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var place: String {
        [street.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", city, postalCode]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func isSame(as other: VaultAddress) -> Bool {
        func plain(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace && $0 != "," } }
        return plain(street) == plain(other.street) && plain(postalCode) == plain(other.postalCode)
            && (plain(name) == plain(other.name) || Self.names(in: name) == Self.names(in: other.name))
    }
}

struct VaultCard: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var number = ""
    var expiryMonth = 0
    var expiryYear = 0
    var nickname = ""

    init(name: String = "", number: String, expiryMonth: Int, expiryYear: Int, nickname: String = "") {
        self.name = name
        self.number = VaultCard.digits(number)
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear < 100 ? 2000 + expiryYear : expiryYear
        self.nickname = nickname
    }

    static func digits(_ text: String) -> String { text.filter(\.isASCII).filter(\.isNumber) }

    static func isCardNumber(_ text: String) -> Bool {
        let digits = Self.digits(text).compactMap(\.wholeNumberValue)
        guard (12...19).contains(digits.count) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { sum, pair in
            guard pair.offset % 2 == 1 else { return sum + pair.element }
            let doubled = pair.element * 2
            return sum + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0
    }

    var network: String {
        let prefix = { (length: Int) in Int(number.prefix(length)) ?? 0 }
        switch true {
        case number.hasPrefix("4"): return "Visa"
        case (51...55).contains(prefix(2)) || (2221...2720).contains(prefix(4)): return "Mastercard"
        case number.hasPrefix("34") || number.hasPrefix("37"): return "American Express"
        case number.hasPrefix("6011") || number.hasPrefix("65") || (644...649).contains(prefix(3)): return "Discover"
        case (3528...3589).contains(prefix(4)): return "JCB"
        case number.hasPrefix("62"): return "UnionPay"
        default: return L10n.string("Card")
        }
    }

    var lastFour: String { String(number.suffix(4)) }

    var expiry: String { String(format: "%02d/%02d", expiryMonth, expiryYear % 100) }

    var label: String { "\(nickname.isEmpty ? network : nickname) •••• \(lastFour)" }

    var values: [String: String] {
        ["cc-name": name, "cc-number": number, "cc-exp": expiry, "cc-exp-month": String(format: "%02d", expiryMonth),
         "cc-exp-year": String(expiryYear)].filter { !$1.isEmpty }
    }

    var spellings: [String] {
        let groups = number.count == 15 ? [4, 6, 5] : Array(repeating: 4, count: (number.count + 3) / 4)
        var parts: [String] = []
        var rest = Substring(number)
        for size in groups where !rest.isEmpty {
            parts.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return [number, parts.joined(separator: " "), parts.joined(separator: "-"), expiry,
                String(format: "%02d/%d", expiryMonth, expiryYear)]
    }
}
