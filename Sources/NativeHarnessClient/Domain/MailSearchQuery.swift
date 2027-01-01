import Foundation

struct MailSearchQuery: Codable, Hashable, Sendable {
    var text = ""
    var from: String?
    var to: String?
    var subject: String?
    var hasAttachment = false
    var after: Date?
    var before: Date?
    var accountID: UUID?
    var folderID: String?

    var isEmpty: Bool {
        words(text).isEmpty && [from, to, subject].allSatisfy { ($0 ?? "").isEmpty } && !hasAttachment
            && after == nil && before == nil
    }

    var plainWords: String {
        ([text] + [subject, from, to].compactMap { $0 }).map(Self.trimmed).filter { !$0.isEmpty }.joined(separator: " ")
    }

    func admits(_ thread: MailThreadSummary) -> Bool {
        let typed = Typed(text)
        if (hasAttachment || typed.hasAttachment), !thread.hasAttachments { return false }
        if let after, thread.date < after { return false }
        if let before, thread.date >= before { return false }
        if let from = Self.value(from), !thread.senders.contains(where: { Self.matches($0, from) }) { return false }
        if let subject = Self.value(subject), !thread.subject.localizedCaseInsensitiveContains(subject) { return false }
        return true
    }

    func gmailQuery(calendar: Calendar = .current) -> String {
        var parts: [String] = []
        let typed = Self.trimmed(text)
        if !typed.isEmpty { parts.append(typed) }
        if let from = Self.value(from) { parts.append("from:" + Self.gmailValue(from)) }
        if let to = Self.value(to) { parts.append("to:" + Self.gmailValue(to)) }
        if let subject = Self.value(subject) { parts.append("subject:" + Self.gmailValue(subject)) }
        if hasAttachment { parts.append("has:attachment") }
        if let after { parts.append("after:" + Self.day(after, calendar, "/")) }
        if let before { parts.append("before:" + Self.day(before, calendar, "/")) }
        return parts.joined(separator: " ")
    }

    enum GraphRequest: Equatable {
        case search(String)
        case filter(String)
    }

    func graphRequest(calendar: Calendar = .current) -> GraphRequest {
        let typed = Typed(text)
        var terms = typed.named.map { "\($0.0.lowercased()):" + Self.kqlValue($0.1) } + typed.rest.map(Self.kqlValue)
        if let from = Self.value(from) { terms.append("from:" + Self.kqlValue(from)) }
        if let to = Self.value(to) { terms.append("to:" + Self.kqlValue(to)) }
        if let subject = Self.value(subject) { terms.append("subject:" + Self.kqlValue(subject)) }
        terms.removeAll(where: \.isEmpty)
        let wantsFiles = hasAttachment || typed.hasAttachment
        guard terms.isEmpty else {
            if wantsFiles { terms.append("hasAttachments:true") }
            if let after { terms.append("received>=" + Self.day(after, calendar, "-")) }
            if let before { terms.append("received<" + Self.day(before, calendar, "-")) }
            return .search("\"" + terms.joined(separator: " AND ") + "\"")
        }
        var filter = ["receivedDateTime ge " + (after.map(Self.instant) ?? "1900-01-01T00:00:00Z")]
        if let before { filter.append("receivedDateTime lt " + Self.instant(before)) }
        if wantsFiles { filter.append("hasAttachments eq true") }
        return .filter(filter.joined(separator: " and "))
    }

    func imapCriteria(calendar: Calendar = .current) -> String {
        let typed = Typed(text)
        var parts: [String] = []
        for (name, value) in typed.named { parts.append("\(name) \(IMAPClient.quoted(value))") }
        for word in typed.rest { parts.append("TEXT \(IMAPClient.quoted(word))") }
        if let from = Self.value(from) { parts.append("FROM \(IMAPClient.quoted(from))") }
        if let to = Self.value(to) { parts.append("TO \(IMAPClient.quoted(to))") }
        if let subject = Self.value(subject) { parts.append("SUBJECT \(IMAPClient.quoted(subject))") }
        if let after { parts.append("SINCE " + Self.imapDay(after, calendar)) }
        if let before { parts.append("BEFORE " + Self.imapDay(before, calendar)) }
        return parts.isEmpty ? "ALL" : parts.joined(separator: " ")
    }

    private func words(_ text: String) -> [Substring] {
        text.split(whereSeparator: \.isWhitespace)
    }

    struct Typed {
        var named: [(String, String)] = []
        var rest: [String] = []
        var hasAttachment = false

        init(_ text: String) {
            for token in Self.tokens(text) {
                let lower = token.lowercased()
                if lower == "has:attachment" || lower == "has:attachments" || lower == "hasattachments:true" {
                    hasAttachment = true
                } else if let colon = token.firstIndex(of: ":"),
                          let name = ["from": "FROM", "to": "TO", "cc": "CC", "subject": "SUBJECT"][token[..<colon].lowercased()],
                          !token[token.index(after: colon)...].isEmpty {
                    named.append((name, MailSearchQuery.trimmed(String(token[token.index(after: colon)...]))))
                } else {
                    rest.append(MailSearchQuery.trimmed(token))
                }
            }
            rest.removeAll(where: \.isEmpty)
        }

        static func tokens(_ text: String) -> [String] {
            var tokens: [String] = []
            var current = ""
            var quoted = false
            for character in text {
                if character == "\"" { quoted.toggle(); continue }
                if character.isWhitespace, !quoted {
                    if !current.isEmpty { tokens.append(current) }
                    current = ""
                } else {
                    current.append(character)
                }
            }
            if !current.isEmpty { tokens.append(current) }
            return tokens
        }
    }

    static func trimmed(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespaces)
    }

    private static func value(_ text: String?) -> String? {
        let value = trimmed(text ?? "").replacingOccurrences(of: "\"", with: "")
        return value.isEmpty ? nil : value
    }

    private static func matches(_ address: MailAddress, _ text: String) -> Bool {
        address.address.localizedCaseInsensitiveContains(text) || (address.name ?? "").localizedCaseInsensitiveContains(text)
    }

    private static func gmailValue(_ value: String) -> String {
        value.contains(where: { $0.isWhitespace || "(){}".contains($0) }) ? "\"\(value)\"" : value
    }

    private static func kqlValue(_ value: String) -> String {
        let plain = value.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "")
        return plain.contains(where: \.isWhitespace) ? "\\\"\(plain)\\\"" : plain
    }

    private static func day(_ date: Date, _ calendar: Calendar, _ separator: String) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%@%02d%@%02d", parts.year ?? 1970, separator, parts.month ?? 1, separator, parts.day ?? 1)
    }

    private static func imapDay(_ date: Date, _ calendar: Calendar) -> String {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.day ?? 1)-\(months[max(0, min(11, (parts.month ?? 1) - 1))])-\(parts.year ?? 1970)"
    }

    private static func instant(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
