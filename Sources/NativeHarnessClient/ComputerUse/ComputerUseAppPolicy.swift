import Foundation
import YardletAgentTools

enum ComputerUseAppTier: Equatable, Sendable {
    case blocked(String)
    case viewOnly(String)
    case full

    var ceiling: ComputerUseGrant? {
        switch self {
        case .blocked: nil
        case .viewOnly: .viewOnly
        case .full: .control
        }
    }
}

enum ComputerUseAppPolicy {
    static let financeCategory = "public.app-category.finance"

    static let viewOnly: [String: String] = [
        "com.apple.safari": "a web browser",
        "com.apple.safaritechnologypreview": "a web browser",
        "company.thebrowser.browser": "a web browser",
        "company.thebrowser.dia": "a web browser",
        "com.vivaldi.vivaldi": "a web browser",
        "app.zen-browser.zen": "a web browser",
        "com.kagi.kagimacos": "a web browser",
        "org.chromium.chromium": "a web browser",
        "com.openai.atlas": "a web browser"
    ]

    static let viewOnlyPrefixes: [(prefix: String, reason: String)] = [
        ("com.google.chrome", "a web browser"),
        ("org.mozilla.", "a web browser"),
        ("com.microsoft.edgemac", "a web browser"),
        ("com.brave.browser", "a web browser"),
        ("com.operasoftware.opera", "a web browser")
    ]

    static func tier(of app: ComputerUseApp, ownIdentifier: String?) -> ComputerUseAppTier {
        guard let bundleID = app.bundleID, !bundleID.isEmpty else { return .viewOnly("an app without a bundle id") }
        if let reason = ComputerUseBlockedApps.reason(for: bundleID, yardlet: ownIdentifier) { return .blocked(reason) }
        let id = bundleID.lowercased()
        if let reason = viewOnly[id] ?? viewOnlyPrefixes.first(where: { id.hasPrefix($0.prefix) })?.reason {
            return .viewOnly(reason)
        }
        if app.opensWebLinks { return .viewOnly("a web browser") }
        if app.category == financeCategory { return .viewOnly("a finance app") }
        return .full
    }
}
