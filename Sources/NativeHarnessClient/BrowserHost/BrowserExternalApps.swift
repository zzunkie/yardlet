import Foundation

@MainActor
protocol BrowserExternalApps: AnyObject {
    func appName(for url: URL) -> String?
    func open(_ url: URL)
}

@MainActor
final class NoExternalApps: BrowserExternalApps {
    func appName(for url: URL) -> String? { nil }
    func open(_ url: URL) {}
}

struct BrowserExternalAppQuestion: Equatable, Sendable {
    var url: String
    var origin: String
    var app: String
    var offersAlwaysAllow: Bool
    var byAgent: Bool
}

enum BrowserExternalAppPolicy {
    static func opensWithoutAsking(scheme: String, remembered: Bool, byAgent: Bool) -> Bool {
        !byAgent && (scheme == "mailto" || remembered)
    }

    static func mayRemember(origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased()
        else { return false }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "[::1]"
            || host.split(separator: ".").first == "127"
    }
}
