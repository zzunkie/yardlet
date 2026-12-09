import Foundation

enum PersonalAgentApprovalPolicy {
    static let answerWindow: TimeInterval = 30 * 60

    struct Term: Equatable, Sendable {
        enum Kind: Int, Equatable, Sendable { case amount, recipient, target }
        let kind: Kind
        let name: String
        let value: String
    }

    struct Scope: Equatable, Sendable {
        let action: String
        let terms: [Term]
    }

    struct Change: Equatable, Sendable, Identifiable {
        let kind: Term.Kind
        let name: String
        let before: String?
        let after: String?
        var difference: String? = nil
        var id: String { name }
    }

    static func isSensitiveWrite(_ approval: DotsApproval) -> Bool {
        if approval.presentation.isHighRisk || approval.isExecutionBound { return true }
        if scope(of: approval)?.terms.contains(where: { $0.kind != .target }) == true { return true }
        return !writeActions.isDisjoint(with: words(approval.toolName ?? ""))
    }

    static func offeredPersist(_ approval: DotsApproval) -> [DotsApproval.Persist] {
        isSensitiveWrite(approval) ? [] : approval.persist
    }

    static func scope(of approval: DotsApproval) -> Scope? {
        let action: String
        if approval.family == .tool, approval.connectorName != nil || approval.toolName != nil {
            action = "tool:" + (approval.connectorName ?? "") + "/" + (approval.toolName ?? "")
        } else if let origin = approval.origin {
            action = "site:" + origin
        } else {
            return nil
        }
        let pairs: [(String, String)] = approval.details.isEmpty
            ? (approval.parameters?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, DotsJSONText.plain($0.value)) }
            : approval.details.map { ($0.name, $0.value) }
        let terms = pairs.compactMap { name, value in kind(of: name).map { Term(kind: $0, name: name, value: value) } }
        return Scope(action: action, terms: terms)
    }

    static func changes(from before: Scope, to after: Scope) -> [Change] {
        guard before.action == after.action else { return [] }
        var changes: [Change] = []
        for term in after.terms {
            let old = before.terms.first { $0.name == term.name }
            guard old?.value != term.value else { continue }
            var change = Change(kind: term.kind, name: term.name, before: old?.value, after: term.value)
            if term.kind == .amount, let old { change.difference = difference(from: old.value, to: term.value) }
            changes.append(change)
        }
        for term in before.terms where !after.terms.contains(where: { $0.name == term.name }) {
            changes.append(Change(kind: term.kind, name: term.name, before: term.value, after: nil))
        }
        return changes
    }

    static func deadline(seenAt: Date, offered: Date?) -> Date {
        min(seenAt.addingTimeInterval(answerWindow), offered ?? .distantFuture)
    }

    static func difference(from before: String, to after: String) -> String? {
        guard let old = amount(before), let new = amount(after) else { return nil }
        let delta = new.value - old.value
        guard delta != 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = max(old.fraction, new.fraction)
        formatter.maximumFractionDigits = max(old.fraction, new.fraction)
        guard let number = formatter.string(from: abs(delta) as NSDecimalNumber) else { return nil }
        return (delta > 0 ? "+" : "−") + new.prefix + number + new.suffix
    }

    private struct Amount { let value: Decimal; let fraction: Int; let prefix: String; let suffix: String }

    private static func amount(_ text: String) -> Amount? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"-?[0-9][0-9,]*(\.[0-9]+)?"#, options: .regularExpression) else { return nil }
        let digits = trimmed[range].replacingOccurrences(of: ",", with: "")
        guard let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let fraction = digits.split(separator: ".").dropFirst().first?.count ?? 0
        return Amount(value: value, fraction: fraction, prefix: String(trimmed[..<range.lowerBound]),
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
        var previousIsLower = false
        for character in text {
            if character.isLetter || character.isNumber {
                if character.isUppercase, previousIsLower, !current.isEmpty { words.insert(current); current = "" }
                current.append(contentsOf: character.lowercased())
                previousIsLower = character.isLowercase
            } else {
                if !current.isEmpty { words.insert(current) }
                current = ""
                previousIsLower = false
            }
        }
        if !current.isEmpty { words.insert(current) }
        return words
    }

    private static let amountWords: Set<String> = [
        "amount", "price", "total", "subtotal", "cost", "fee", "fees", "tip", "charge", "payment", "currency", "sum"
    ]
    private static let recipientWords: Set<String> = [
        "to", "cc", "bcc", "recipient", "recipients", "payee", "email", "emails", "phone", "attendee", "attendees",
        "invitee", "invitees", "assignee", "assignees", "channel", "members", "address"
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
        guard let raw, raw.count <= 4096, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              let url = components.url else { return nil }
        return url
    }
}
