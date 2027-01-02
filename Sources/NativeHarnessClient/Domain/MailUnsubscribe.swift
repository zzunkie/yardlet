import Foundation

struct MailUnsubscribe: Codable, Hashable, Sendable {
    struct Letter: Hashable, Sendable {
        let to: String
        let subject: String
        let body: String
    }

    enum Way: Hashable, Sendable {
        case oneClick(URL)
        case mail(Letter)
        case page(URL)
    }

    static let longest = 8_192
    static let longestSubject = 998
    static let oneClickValue = "List-Unsubscribe=One-Click"

    let list: String
    let post: String?

    init?(list: String?, post: String?) {
        guard let list else { return nil }
        self.list = list
        self.post = post
        guard way != nil else { return nil }
    }

    init?(header: (String) -> String?) {
        self.init(list: header("List-Unsubscribe"), post: header("List-Unsubscribe-Post"))
    }

    var way: Way? {
        guard list.utf8.count <= Self.longest else { return nil }
        let entries = Self.entries(list)
        let pages = entries.compactMap(Self.page)
        if isOneClick, let secure = pages.first(where: { $0.scheme?.lowercased() == "https" }) { return .oneClick(secure) }
        if let letter = entries.lazy.compactMap(Self.letter).first { return .mail(letter) }
        return pages.first.map(Way.page)
    }

    private var isOneClick: Bool {
        post?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(Self.oneClickValue) == .orderedSame
    }

    static func entries(_ header: String) -> [String] {
        let unfolded = header.replacingOccurrences(of: "\r?\n[ \t]+", with: " ", options: .regularExpression)
        var found: [String] = []
        var rest = unfolded[...]
        while let open = rest.firstIndex(of: "<") {
            let start = rest.index(after: open)
            guard let close = rest[start...].firstIndex(of: ">") else { break }
            let entry = rest[start..<close].filter { $0 != " " && $0 != "\t" }
            if !entry.isEmpty, !hasControl(entry) { found.append(entry) }
            rest = rest[rest.index(after: close)...]
        }
        return found
    }

    static func page(_ entry: String) -> URL? {
        WebPageEventSource.publicAddress(entry)
    }

    static func letter(_ entry: String) -> Letter? {
        guard entry.lowercased().hasPrefix("mailto:") else { return nil }
        let halves = entry.dropFirst("mailto:".count).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let written = halves[0].removingPercentEncoding else { return nil }
        var fields: [String: String] = [:]
        if halves.count == 2 {
            for pair in halves[1].split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = parts[0].lowercased()
                guard parts.count == 2, ["to", "subject", "body"].contains(name), fields[name] == nil,
                      let value = parts[1].removingPercentEncoding else { return nil }
                fields[name] = value
            }
        }
        let recipients = [written, fields["to"] ?? ""].filter { !$0.isEmpty }
        let subject = fields["subject"] ?? ""
        let body = (fields["body"] ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        guard recipients.count == 1, !hasControl(recipients[0]), let to = MailFavorite.address(recipients[0]),
              !hasControl(subject), subject.utf8.count <= longestSubject,
              !hasControl(body.filter { $0 != "\n" && $0 != "\t" }) else { return nil }
        return Letter(to: to, subject: subject.isEmpty ? "unsubscribe" : subject, body: body)
    }

    private static func hasControl(_ text: String) -> Bool {
        let refused = CharacterSet.controlCharacters.union(.newlines)
        return text.unicodeScalars.contains(where: refused.contains)
    }
}
