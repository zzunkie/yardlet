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
        let names = name.split(separator: " ", maxSplits: 1).map(String.init)
        return ["name": name, "given-name": names.first ?? "", "family-name": names.count > 1 ? names[1] : "",
                "organization": organization, "street-address": lines.joined(separator: "\n"),
                "address-line1": lines.first ?? "", "address-line2": lines.dropFirst().joined(separator: " "),
                "address-level2": city, "address-level1": region, "postal-code": postalCode, "country": country,
                "tel": phone, "email": email].filter { !$1.isEmpty }
    }

    init?(values: [String: String]) {
        func value(_ key: String) -> String { (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let lines = [value("street-address")] + ["address-line1", "address-line2", "address-line3"].map(value)
        street = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        name = value("name").isEmpty ? [value("given-name"), value("family-name")].filter { !$0.isEmpty }.joined(separator: " ")
            : value("name")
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
            && plain(name) == plain(other.name)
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
