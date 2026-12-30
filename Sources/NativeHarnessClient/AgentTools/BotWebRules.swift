import Foundation
import YardletRemote

enum BotWebRules {
    private static let localSuffixes = [".localhost", ".local", ".localdomain", ".internal", ".lan", ".home",
                                        ".home.arpa", ".intranet", ".corp", ".private", ".ts.net"]

    static func mayOpen(_ target: BrowserNavigationTarget) -> Bool {
        switch target {
        case .blank: true
        case let .site(site): !isLocal(site.host) && !site.namesThisMac
        case .file, .other: false
        }
    }

    static func mayOpen(_ address: String) -> Bool {
        mayOpen(BrowserNavigationTarget(address))
    }

    static func mayShowInFrame(_ address: String) -> Bool {
        let scheme = BrowserURLPolicy.scheme(of: address)
        switch scheme {
        case "about", "data", "chrome-error": return true
        case "blob": return mayOpen(String(address.dropFirst(5)))
        default: return mayOpen(address)
        }
    }

    static func isLocal(_ host: String) -> Bool {
        var host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") { return !TranscriptWebImageLoader.isPublic(address: host) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, !labels.contains(where: \.isEmpty) else { return true }
        if localSuffixes.contains(where: { ("." + host).hasSuffix($0) }) { return true }
        guard let last = labels.last, looksNumeric(last) else { return false }
        let canonical = labels.count == 4 && labels.allSatisfy {
            $0.allSatisfy(\.isASCIIDigit) && $0.count <= 3 && ($0 == "0" || !$0.hasPrefix("0")) && Int($0)! <= 255
        }
        return !canonical || !TranscriptWebImageLoader.isPublic(address: host)
    }

    private static func looksNumeric(_ label: Substring) -> Bool {
        if label.allSatisfy(\.isASCIIDigit) { return true }
        return label.hasPrefix("0x") && label.dropFirst(2).allSatisfy(\.isHexDigit)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
