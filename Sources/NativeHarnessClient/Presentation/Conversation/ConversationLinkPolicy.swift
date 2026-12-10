import Foundation

enum ConversationLinkPolicy {
    static func externalURL(_ url: URL) -> URL? {
        let address = url.absoluteString
        guard !address.unicodeScalars.contains(where: unsafe) else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            return url.host?.isEmpty == false ? url : nil
        case "mailto":
            let recipient = address.dropFirst("mailto:".count).removingPercentEncoding ?? ""
            return recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || recipient.unicodeScalars.contains(where: unsafe) ? nil : url
        default:
            return nil
        }
    }

    private static func unsafe(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
            || scalar == "\"" || scalar == "'" || scalar == "`"
    }
}
