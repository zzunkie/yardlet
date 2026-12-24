import Foundation

struct ConnectorSetupGuide: Equatable {
    struct Link: Equatable {
        let title: String
        let url: URL
    }

    let steps: [String]
    let links: [Link]

    static func guide(for preset: ConnectorPreset) -> ConnectorSetupGuide? {
        switch preset.id {
        case "slack":
            return ConnectorSetupGuide(steps: ConnectorSetupAssistant.slack(opened: [], clientEntered: false, connected: false)
                .steps.map(\.title), links: [
                    Link(title: L10n.string("Create in Slack"), url: SlackAppManifest.createURL),
                    Link(title: L10n.string("Slack's MCP guide"), url: URL(string: "https://docs.slack.dev/ai/mcp-server")!)
                ])
        case "gmail", "google-calendar", "google-drive":
            return ConnectorSetupGuide(steps: ConnectorSetupAssistant.google(opened: [], appSaved: false, connectedAccounts: 0)
                .steps.map(\.title), links: [
                    Link(title: L10n.string("Create a Personal Mode client"), url: GoogleOAuth.personalModeURL)
                ])
        case "google-analytics", "google-ads":
            return ConnectorSetupGuide(steps: [L10n.string("Enable APIs"), L10n.string("Create client"), L10n.string("Sign in with Google")], links: [
                    Link(title: L10n.string("Enable APIs"), url: ConnectorSetupAssistant.googleAPIs),
                    Link(title: L10n.string("Create client"), url: ConnectorSetupAssistant.googleClients)
                ])
        case "outlook-mail", "outlook-calendar", "onedrive", "microsoft-teams":
            return ConnectorSetupGuide(steps: ConnectorSetupAssistant.microsoft(opened: [], appSaved: false, connectedAccounts: 0)
                .steps.map(\.title), links: [
                    Link(title: L10n.string("App registrations"), url: ConnectorSetupAssistant.microsoftRegistrations)
                ])
        case let id where id.hasPrefix("zoom-"):
            return ConnectorSetupGuide(steps: ConnectorSetupAssistant.zoom(opened: [], products: [preset], clientEntered: false, connected: false)
                .steps.map(\.title), links: [
                    Link(title: L10n.string("Build an app on Zoom"), url: ConnectorSetupAssistant.zoomCreate)
                ])
        case "github":
            return ConnectorSetupGuide(steps: [], links: [
                Link(title: L10n.string("Create a token on GitHub"), url: preset.setupURL!)
            ])
        case "browserbase":
            return ConnectorSetupGuide(steps: [], links: [
                Link(title: L10n.string("Find your API key"), url: preset.setupURL!)
            ])
        case "app-store-connect":
            return ConnectorSetupGuide(steps: ConnectorSetupAssistant.appStoreConnect(opened: [], keyChosen: false)
                .steps.map(\.title), links: [
                    Link(title: L10n.string("Open App Store Connect"), url: ConnectorSetupAssistant.appStoreConnectKeys),
                    Link(title: L10n.string("Apple's guide to API keys"), url: ConnectorSetupAssistant.appStoreConnectKeyGuide)
                ])
        default:
            return nil
        }
    }

    enum Kind: CaseIterable {
        case oneClick
        case key
        case ownApp

        static func of(_ preset: ConnectorPreset, gitHubSignIn: Bool = false) -> Kind {
            if gitHubSignIn, preset.id == "github" { return .oneClick }
            return switch preset.signIn {
            case .oauth, .none, .macPermission, .localApp: .oneClick
            case .token, .appStoreConnectKey, .mailPassword: .key
            case .registeredClient, .googleAccount, .microsoftAccount: .ownApp
            }
        }

        var presets: [ConnectorPreset] { presets(gitHubSignIn: false) }

        func presets(gitHubSignIn: Bool) -> [ConnectorPreset] {
            ConnectorPreset.all.filter { Kind.of($0, gitHubSignIn: gitHubSignIn) == self }
        }
    }

    static func matches(_ preset: ConnectorPreset, query: String) -> Bool {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return true }
        return preset.name.localizedCaseInsensitiveContains(wanted) || preset.id.localizedCaseInsensitiveContains(wanted)
    }

    static func matchesGoogle(query: String) -> Bool {
        matches(["Google", "Gmail", "Google Calendar", "Google Drive", "Google Analytics", "Google Ads"], query: query)
    }

    static func matchesMicrosoft(query: String) -> Bool {
        matches(["Microsoft 365", "Outlook", "Outlook Calendar", "OneDrive", "Microsoft Teams", "Office"], query: query)
    }

    static func matchesZoom(query: String) -> Bool {
        matches(["Zoom", "Zoom Meetings", "Zoom Team Chat", "Zoom Docs"], query: query)
    }

    static func ownAppNames(microsoftBuiltIn: Bool) -> String {
        var names = [L10n.string("Google (Gmail, Calendar, Drive)")]
        if !microsoftBuiltIn { names.append("Microsoft 365") }
        names += ["Slack", "Zoom"]
        return names.joined(separator: ", ")
    }

    private static func matches(_ names: [String], query: String) -> Bool {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return true }
        return names.contains { $0.localizedCaseInsensitiveContains(wanted) }
    }

    static func summary(_ preset: ConnectorPreset, gitHubSignIn: Bool = false) -> String? {
        if gitHubSignIn, preset.id == "github" { return L10n.string("Sign in with GitHub") }
        switch preset.id {
        case "figma-desktop": return L10n.string("Needs the Figma desktop app")
        case "xcode": return L10n.string("Needs Xcode open with a project")
        case "apple-calendar", "apple-reminders", "apple-contacts": return L10n.string("On this Mac · macOS asks once")
        case "app-store-connect": return L10n.string("API key (.p8 file)")
        case "imap-mail": return L10n.string("App password · iCloud, Naver, Daum, Kakao and others")
        case "github": return L10n.string("Personal access token")
        case "browserbase": return L10n.string("API key")
        case "slack": return L10n.string("A Slack app made from Yardlet's manifest")
        case "mercury", "ramp", "brex", "apollo-io": return L10n.string("Read-only")
        case "twilio-docs": return L10n.string("Public API docs · no account data")
        case "gmail", "google-calendar", "google-drive", "google-analytics", "google-ads":
            return L10n.string("Your own Google OAuth app · personal and Workspace accounts")
        case "outlook-mail", "outlook-calendar", "onedrive", "microsoft-teams":
            return L10n.string("Your own Microsoft app · personal and work accounts")
        case let id where id.hasPrefix("zoom-"):
            return L10n.string("A Zoom app of your own · reads only")
        default: break
        }
        return preset.signIn == ConnectorPreset.SignIn.none ? L10n.string("No sign-in") : nil
    }
}
