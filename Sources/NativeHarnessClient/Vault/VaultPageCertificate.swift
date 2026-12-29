import Foundation
import YardletAgentTools

enum VaultPageCertificate: Equatable {
    case trusted
    case framesUntrusted
    case untrusted

    static let event = "Security.visibleSecurityStateChanged"

    static let unread = BrowserAgentToolError(
        "Yardlet could not check the page's certificate, so its password manager did nothing here. "
            + "Try again once the page has loaded.",
        AgentToolFailure(.refused, retry: .later))

    init?(_ params: JSONValue) {
        let state = params["visibleSecurityState"]
        guard let certificate = state?["certificateSecurityState"], certificate.objectValue != nil else { return nil }
        if certificate["certificateNetworkError"]?.stringValue?.isEmpty == false {
            self = .untrusted
        } else if state?["securityStateIssueIds"]?.arrayValue?.contains(.string("ran-content-with-cert-error")) == true {
            self = .framesUntrusted
        } else {
            self = .trusted
        }
    }

    func origin(ofPage origin: String) -> String { self == .untrusted ? VaultSite.untrusted(origin) : origin }

    func origin(ofFrame origin: String) -> String { self == .trusted ? origin : VaultSite.untrusted(origin) }

    @MainActor
    static func read(_ cdp: any BrowserAgentCDP, timeout: Duration) async -> VaultPageCertificate? {
        let mark = cdp.eventLogMark
        _ = try? await cdp.send("Security.disable", [:], timeout: timeout)
        _ = try? await cdp.send("Security.enable", [:], timeout: timeout)
        let deadline = ContinuousClock.now + min(timeout, .seconds(2))
        while true {
            if let told = cdp.events(since: mark).last(where: { $0.method == event }) { return VaultPageCertificate(told.params) }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
