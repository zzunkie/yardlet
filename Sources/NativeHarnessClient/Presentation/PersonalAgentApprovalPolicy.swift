import Foundation

enum PersonalAgentApprovalPolicy {
    static let answerWindow: TimeInterval = 30 * 60

    struct Term: Equatable, Sendable {
        enum Kind: Int, Equatable, Sendable { case amount, recipient, target }
        let kind: Kind
        let key: String
        let label: String
        let values: [String]
    }

    struct Scope: Equatable, Sendable {
        let action: String
        let terms: [Term]
    }

    struct Change: Equatable, Sendable, Identifiable {
        let kind: Term.Kind
        let key: String
        let index: Int
        let name: String
        let before: String?
        let after: String?
        var difference: String? = nil
        var id: String { key + "\u{0}" + String(index) }
    }

    static func isSensitiveWrite(_ approval: DotsApproval) -> Bool {
        if approval.presentation.isHighRisk || approval.isExecutionBound { return true }
        if scope(of: approval)?.terms.contains(where: { $0.kind != .target }) == true { return true }
        let names = words(approval.rawToolName ?? "").union(words(approval.toolName ?? ""))
        return !writeActions.isDisjoint(with: names)
    }

    static func offeredPersist(_ approval: DotsApproval) -> [DotsApproval.Persist] {
        isSensitiveWrite(approval) ? [] : approval.persist
    }

    static func scope(of approval: DotsApproval) -> Scope? {
        let action: String
        if approval.family == .tool, approval.connectorID != nil || approval.connectorName != nil
            || approval.rawToolName != nil || approval.toolName != nil {
            action = ["tool", approval.connectorID ?? approval.connectorName ?? "",
                      approval.rawToolName ?? approval.toolName ?? ""].joined(separator: "\u{0}")
        } else if let origin = approval.origin {
            action = "site\u{0}" + origin
        } else {
            return nil
        }
        var labels: [String: String] = [:]
        for detail in approval.details { if let key = detail.key, labels[key] == nil { labels[key] = detail.name } }
        var terms: [Term] = []
        var covered: Set<String> = []
        for (key, value) in (approval.parameters?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            let label = labels[key] ?? key
            guard let kind = kind(of: key) ?? kind(of: label) else { continue }
            covered.insert(key)
            terms.append(Term(kind: kind, key: key, label: label, values: values(value)))
        }
        var shown: [String: [String]] = [:]
        var order: [String] = []
        for detail in approval.details where !covered.contains(detail.key ?? "\u{0}" + detail.name) {
            let key = detail.key ?? detail.name
            if shown[key] == nil { order.append(key) }
            shown[key, default: []].append(detail.value)
            labels[key] = labels[key] ?? detail.name
        }
        for key in order {
            let label = labels[key] ?? key
            guard let kind = kind(of: key) ?? kind(of: label) else { continue }
            terms.append(Term(kind: kind, key: key, label: label, values: shown[key] ?? []))
        }
        return Scope(action: action, terms: terms)
    }

    private static func values(_ value: JSONValue) -> [String] {
        if case let .array(items) = value { return items.map(DotsJSONText.plain) }
        return [DotsJSONText.plain(value)]
    }

    static func changes(from before: Scope, to after: Scope) -> [Change] {
        guard before.action == after.action else { return [] }
        var changes: [Change] = []
        func compare(_ kind: Term.Kind, key: String, label: String, _ old: [String], _ new: [String]) {
            for index in 0..<max(old.count, new.count) {
                let was = old.indices.contains(index) ? old[index] : nil
                let now = new.indices.contains(index) ? new[index] : nil
                guard was != now else { continue }
                var change = Change(kind: kind, key: key, index: index, name: label, before: was, after: now)
                if kind == .amount, let was, let now { change.difference = difference(from: was, to: now) }
                changes.append(change)
            }
        }
        for term in after.terms {
            compare(term.kind, key: term.key, label: term.label, before.terms.first { $0.key == term.key }?.values ?? [], term.values)
        }
        for term in before.terms where !after.terms.contains(where: { $0.key == term.key }) {
            compare(term.kind, key: term.key, label: term.label, term.values, [])
        }
        return changes
    }

    static func deadline(seenAt: Date, offered: Date?) -> Date {
        min(seenAt.addingTimeInterval(answerWindow), offered ?? .distantFuture)
    }

    static func difference(from before: String, to after: String) -> String? {
        guard let old = amount(before), let new = amount(after), old.prefix == new.prefix, old.suffix == new.suffix
        else { return nil }
        let delta = new.value - old.value
        guard delta != 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.minimumFractionDigits = max(old.fraction, new.fraction)
        formatter.maximumFractionDigits = max(old.fraction, new.fraction)
        guard let number = formatter.string(from: NSDecimalNumber(decimal: delta < 0 ? -delta : delta)) else { return nil }
        return (delta > 0 ? "+" : "−") + new.prefix + number + new.suffix
    }

    private struct Amount { let value: Decimal; let fraction: Int; let prefix: String; let suffix: String }

    private static func amount(_ text: String) -> Amount? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var negative = false
        if let first = trimmed.first, first == "-" || first == "−" { negative = true; trimmed.removeFirst() }
        let pattern = #"[0-9][0-9,]*(\.[0-9]+)?"#
        guard let range = trimmed.range(of: pattern, options: .regularExpression),
              trimmed[range.upperBound...].range(of: "[0-9]", options: .regularExpression) == nil
        else { return nil }
        var prefix = String(trimmed[..<range.lowerBound])
        if let last = prefix.last, last == "-" || last == "−" { negative.toggle(); prefix.removeLast() }
        guard prefix.range(of: "[0-9]", options: .regularExpression) == nil else { return nil }
        let digits = trimmed[range].replacingOccurrences(of: ",", with: "")
        guard let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let fraction = digits.split(separator: ".").dropFirst().first?.count ?? 0
        return Amount(value: negative ? -value : value, fraction: fraction, prefix: prefix,
                      suffix: String(trimmed[range.upperBound...]))
    }

    static func kind(of name: String) -> Term.Kind? {
        let tokens = words(name)
        if !tokens.isDisjoint(with: amountWords) { return .amount }
        if !tokens.isDisjoint(with: recipientWords) { return .recipient }
        if !tokens.isDisjoint(with: targetWords) { return .target }
        return nil
    }

    static func words(_ text: String) -> Set<String> {
        var words: Set<String> = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.insert(current) }
                current = ""
                continue
            }
            if !current.isEmpty, character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if previous.isLowercase || previous.isNumber
                    || previous.isUppercase && next?.isLowercase == true {
                    words.insert(current)
                    current = ""
                }
            }
            current.append(contentsOf: character.lowercased())
        }
        if !current.isEmpty { words.insert(current) }
        return words
    }

    private static let amountWords: Set<String> = [
        "amount", "price", "total", "subtotal", "cost", "fee", "fees", "tip", "charge", "payment", "currency", "sum",
        "usd", "eur", "krw", "jpy"
    ]
    private static let recipientWords: Set<String> = [
        "to", "cc", "bcc", "recipient", "recipients", "payee", "email", "emails", "phone", "attendee", "attendees",
        "invitee", "invitees", "assignee", "assignees", "channel", "members", "address", "sms"
    ]
    private static let targetWords: Set<String> = [
        "target", "scope", "scopes", "permission", "permissions", "role", "roles", "path", "file", "url", "resource",
        "repository", "repo", "item", "items", "product", "quantity", "date", "time", "destination", "account"
    ]
    private static let writeActions: Set<String> = [
        "send", "post", "publish", "reply", "forward", "pay", "purchase", "buy", "order", "checkout", "transfer",
        "refund", "book", "reserve", "subscribe", "delete", "remove", "destroy", "erase", "trash", "share", "invite",
        "grant", "revoke", "deploy", "charge"
    ]
}

enum PersonalAgentHandoff {
    static func url(_ raw: String?) -> URL? {
        guard let raw, raw.count <= 4096,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
              }),
              let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              let host = components.host, !host.isEmpty, components.percentEncodedHost == host,
              host != ".", host != "..", !host.contains(where: { "/\\@%".contains($0) }),
              let url = components.url, !PersonalAgentOutputScan.namesItsOwnComputer(url) else { return nil }
        return url
    }
}
