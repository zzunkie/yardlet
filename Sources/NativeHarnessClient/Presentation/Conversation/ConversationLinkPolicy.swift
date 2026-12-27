import Foundation

enum ConversationLinkPolicy {
    static func externalURL(_ url: URL) -> URL? {
        let address = url.absoluteString
        guard !address.unicodeScalars.contains(where: unsafe) else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            return url.host?.isEmpty == false ? url : nil
        case "mailto":
            return isPlainMail(address.dropFirst("mailto:".count)) ? url : nil
        default:
            return nil
        }
    }

    private static func isPlainMail(_ link: Substring) -> Bool {
        let parts = link.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard link.contains(where: { $0 != "?" }), isStrict(parts[0]) else { return false }
        return parts.dropFirst().allSatisfy { query in
            query.split(separator: "&").allSatisfy { field in
                let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard isStrict(pair[0]), let name = pair[0].removingPercentEncoding?.lowercased() else { return false }
                guard pair.count > 1 else { return true }
                switch name {
                case "body": return allows(pair[1]) { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }
                case "subject": return allows(pair[1]) { $0 == " " }
                default: return isStrict(pair[1])
                }
            }
        }
    }

    private static func isStrict(_ text: Substring) -> Bool { allows(text) { _ in false } }

    private static func allows(_ text: Substring, _ isFine: (Unicode.Scalar) -> Bool) -> Bool {
        guard let plain = text.removingPercentEncoding else { return false }
        return !plain.unicodeScalars.contains { !isFine($0) && unsafe($0) }
    }

    private static func unsafe(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
            || scalar == "\"" || scalar == "'" || scalar == "`"
    }
}
