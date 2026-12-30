import Foundation

enum ProviderSignIn {
    private static let cliWords = [
        "Please run /login", "Run /login", "Failed to authenticate", "Sign in again to continue",
        "Please log out and sign in again", "Please sign in again", "Missing bearer or basic authentication",
        "run `kiro-cli login` first", "Sign in to Kiro to send a prompt",
        "Your access token could not be refreshed", "cached Login token is expired",
    ]
    private static let acpAuthRequired = "Authentication required"

    static func readingDecidesTurns(_ harness: HarnessKind) -> Bool {
        harness == .claudeCode || harness == .codex || harness == .antigravityCLI
    }

    static var prompt: String { L10n.string("Not signed in. Sign in, then send your message again.") }
    static var nextStep: String { L10n.string("Sign in, then send your message again.") }

    static func offline(_ harness: HarnessKind) -> String {
        L10n.format("%@ could not check its sign-in because the computer is not connected to the internet. Send your message again once it is.",
                    harness.displayName)
    }

    static func asksToSignIn(_ message: String) -> Bool {
        guard !ProxySignIn.isWanted(message) else { return false }
        return cliWords.contains { message.contains($0) } || message == acpAuthRequired || message == prompt
    }

    static func needsSubscriptionPayment(_ message: String, harness: HarnessKind) -> Bool {
        guard harness == .claudeCode else { return false }
        let text = message.lowercased().replacingOccurrences(of: "’", with: "'")
        return text.contains("can't use your claude subscription")
            || text.contains("payment is past due")
            || text.contains("claude code isn't included in your plan")
            || (text.contains("subscription") && text.contains("claude.ai/settings/billing")
                && ["pay or renew", "renew your subscription", "subscription is inactive",
                    "subscription has expired"].contains(where: text.contains))
    }

    static func billingPage(in message: String, harness: HarnessKind) -> URL? {
        guard needsSubscriptionPayment(message, harness: harness) else { return nil }
        return ["https://claude.ai/settings/billing", "https://claude.ai/upgrade"]
            .first(where: message.contains).flatMap(URL.init(string:))
    }

    static func shownAddress(of page: URL) -> String {
        (page.host() ?? "") + page.path()
    }

    static func neededHere(_ harness: HarnessKind) -> String {
        switch harness {
        case .claudeCode: L10n.string("Claude Code needs a one-time sign-in here. The Claude app keeps its own sign-in.")
        case .openCode, .pi, .hermes: L10n.string("Provider not connected")
        default: L10n.format("Sign in to %@ to start a task here.", harness.displayName)
        }
    }

    static func signedInDetail(_ harness: HarnessKind) -> String {
        AccountConnectionPresentation.usesProviderLanguage(harness)
            ? L10n.string("Provider connected")
            : L10n.format("Signed in to %@.", harness.displayName)
    }

    static func claudeSignedOutDetail(shellVariables: [String]) -> String {
        if shellVariables.contains("CLAUDE_CONFIG_DIR") {
            return L10n.string("Your shell sets CLAUDE_CONFIG_DIR, so Claude Code in Terminal uses another folder. Add that folder in Accounts, or sign in here.")
        }
        if let variable = shellVariables.first {
            return L10n.format("Claude Code in Terminal signs in with %@ from your shell setup, which apps don't get. Sign in here once to use it in Yardlet.", variable)
        }
        return neededHere(.claudeCode)
    }
}

struct HarnessSignInRequired: LocalizedError, Equatable {
    var errorDescription: String? { ProviderSignIn.prompt }
}
