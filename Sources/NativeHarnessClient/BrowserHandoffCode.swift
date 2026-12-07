import Foundation
import YardletRemote

struct BrowserHandoffCode: Equatable, Sendable {
    static let lifetime: Duration = .seconds(600)
    static let enteredNote = "The person typed it on their phone and Yardlet put it in the page's code field; the value is "
        + "not shown to you. Submit the form if the page did not go on by itself; if the page says the code is wrong, hand "
        + "the tab over again."

    let origin: String
    let field: Bool
    let startedAt: ContinuousClock.Instant
    var claimed = false

    init?(origin: String, field: Bool, startedAt: ContinuousClock.Instant = .now) {
        guard let origin = Self.boundOrigin(origin) else { return nil }
        self.origin = origin
        self.field = field
        self.startedAt = startedAt
    }

    var site: String { VaultSite.host(of: origin) }

    static func boundOrigin(_ address: String) -> String? {
        guard let origin = VaultSite.origin(of: address), let url = URL(string: origin),
              let host = url.host(percentEncoded: false) else { return nil }
        switch url.scheme {
        case "https": return origin
        case "http": return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) ? origin : nil
        default: return nil
        }
    }

    func isLive(at now: ContinuousClock.Instant = .now) -> Bool {
        now - startedAt < Self.lifetime
    }

    var remoteField: RemoteHandoffCodeField? {
        field && !claimed && isLive() ? RemoteHandoffCodeField(site: site) : nil
    }

    static func enteredLine(_ site: String) -> String {
        "Entered verification code from phone (\(site))."
    }

    @MainActor
    static func probe(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(2)) async -> BrowserHandoffCode? {
        guard let frame = try? await VaultPageScripts.mainFrame(cdp, timeout: timeout) else { return nil }
        return BrowserHandoffCode(origin: frame.origin, field: await VaultPageScripts.hasCodeField(cdp, timeout: timeout))
    }
}

enum BrowserHandoffCodeRefusal: Error, Equatable {
    case ended
    case used
    case siteChanged
    case noCodeField
    case notFilled

    var remote: RemoteError {
        switch self {
        case .ended: RemoteError(.requestNotFound, "The handoff is no longer waiting for a code")
        case .used: RemoteError(.notAllowed, "This handoff already took a code")
        case .siteChanged: RemoteError(.notAllowed, "The tab's page is no longer on the site it was handed over on")
        case .noCodeField: RemoteError(.notAllowed, "The page shows no code field")
        case .notFilled: RemoteError(.notAllowed, "The page took no code")
        }
    }
}
