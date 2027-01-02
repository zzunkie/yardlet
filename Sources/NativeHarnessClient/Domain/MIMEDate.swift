import Foundation

enum MIMEDate {
    static func parse(_ header: String) -> Date? {
        var text = header.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        if let comma = text.firstIndex(of: ",") { text = String(text[text.index(after: comma)...]) }
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (4...5).contains(words.count) else { return nil }
        if words.count == 4 { words.append("+0000") }
        words[4] = zones[words[4].uppercased()] ?? words[4]
        if words[3].filter({ $0 == ":" }).count == 1 { words[3] += ":00" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = words[2].count == 2 ? "d MMM yy HH:mm:ss Z" : "d MMM yyyy HH:mm:ss Z"
        return formatter.date(from: words.joined(separator: " "))
    }

    private static let zones = ["GMT": "+0000", "UT": "+0000", "UTC": "+0000", "Z": "+0000", "EST": "-0500", "EDT": "-0400",
                                "CST": "-0600", "CDT": "-0500", "MST": "-0700", "MDT": "-0600", "PST": "-0800", "PDT": "-0700"]
}
