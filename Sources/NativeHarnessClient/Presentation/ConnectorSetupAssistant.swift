import Foundation

struct ConnectorSetupAssistant: Equatable {
    enum Service: String, Equatable, Sendable {
        case google
        case microsoft
        case slack
        case zoom
        case appStoreConnect
        case mail
    }

    enum StepID: String, CaseIterable, Sendable {
        case project, apis, consent, publish, scopes, client, googleSignIn
        case msRegister, msRedirect, msPermissions, msClient, msSignIn
        case slackCreate, slackCredentials, slackSignIn
        case zoomCreate, zoomScopes, zoomCredentials, zoomSignIn
        case ascCreateKey, ascKeyFile, ascConnect
        case mailService1, mailService2, mailService3, mailAccount, mailConnect
    }

    struct Link: Equatable {
        let title: String
        let url: URL
    }

    struct Copy: Equatable {
        let label: String
        let value: String
    }

    struct Step: Equatable, Identifiable {
        let id: StepID
        let title: String
        let detail: String?
        var link: Link?
        var copies: [Copy] = []
        var isDone: Bool
    }

    let service: Service
    let steps: [Step]

    var current: StepID? { steps.first { !$0.isDone }?.id }
    var doneCount: Int { steps.filter(\.isDone).count }
    var isComplete: Bool { current == nil }

    static var googleAPIs: URL {
        let editors = ["docs.googleapis.com", "sheets.googleapis.com", "slides.googleapis.com"]
        let mcp = ["gmail", "calendar", "drive", "docs", "sheets", "slides"].map { "\($0)mcp.googleapis.com" }
        let ids = LocalConnectorService.google.flatMap(\.apiIDs) + editors + mcp
        return URL(string: "https://console.cloud.google.com/flows/enableapi?apiid=" + ids.joined(separator: ","))!
    }
    static let googleClients = URL(string: "https://console.cloud.google.com/auth/clients")!
    static let appName = "Yardlet"

    static func google(opened: Set<StepID>, appSaved: Bool, connectedAccounts: Int) -> ConnectorSetupAssistant {
        ConnectorSetupAssistant(service: .google, steps: [
            Step(id: .project, title: L10n.string("Create a Personal Mode client"),
                 detail: nil, link: Link(title: L10n.string("Create a Personal Mode client"), url: GoogleOAuth.personalModeURL),
                 isDone: appSaved || opened.contains(.project)),
            Step(id: .client, title: L10n.string("Enter the client ID and secret"), detail: nil, isDone: appSaved),
            Step(id: .googleSignIn, title: L10n.string("Sign in with Google"), detail: nil, isDone: connectedAccounts > 0)
        ])
    }

    static let microsoftRegistrations = URL(string: "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade")!

    static var microsoftManifestEntry: String {
        #"{ "url": "\#(ConnectorOAuth.registeredClientRedirectURI.absoluteString)", "type": "InstalledClient" }"#
    }

    static var microsoftPermissionList: String {
        (MicrosoftOAuth.baseScopes + LocalConnectorService.microsoft.flatMap(\.scopes)).joined(separator: "\n")
    }

    static func microsoft(opened: Set<StepID>, appSaved: Bool, connectedAccounts: Int,
                          builtIn: Bool = false) -> ConnectorSetupAssistant {
        func done(_ id: StepID) -> Bool { appSaved || opened.contains(id) }
        let signIn = Step(id: .msSignIn, title: L10n.string("Sign in with each Microsoft account"),
                          detail: L10n.string("Pick the services for the account, then sign in once. Teams needs a work or school account."),
                          isDone: connectedAccounts > 0)
        if builtIn { return ConnectorSetupAssistant(service: .microsoft, steps: [signIn]) }
        return ConnectorSetupAssistant(service: .microsoft, steps: [
            Step(id: .msRegister, title: L10n.string("Register an app in Microsoft Entra"),
                 detail: L10n.string("App registrations → New registration, name Yardlet. Supported accounts: any organization and personal accounts, or only your organization's. Leave the redirect empty, then Register."),
                 link: Link(title: L10n.string("App registrations"), url: microsoftRegistrations),
                 copies: [Copy(label: L10n.string("App name"), value: appName)], isDone: done(.msRegister)),
            Step(id: .msRedirect, title: L10n.string("Add Yardlet's redirect in the manifest"),
                 detail: L10n.string("In the app, Manifest: add the redirect URL below to publicClient → redirectUris, or in the older AAD Graph manifest the entry below to replyUrlsWithType, then Save."),
                 copies: [Copy(label: L10n.string("Manifest entry"), value: microsoftManifestEntry),
                          Copy(label: L10n.string("Redirect URL"), value: ConnectorOAuth.registeredClientRedirectURI.absoluteString)],
                 isDone: done(.msRedirect)),
            Step(id: .msPermissions, title: L10n.string("Add the Microsoft Graph permissions"),
                 detail: L10n.string("API permissions → Add a permission → Microsoft Graph → Delegated permissions: add the ones below. An administrator can then grant consent for the whole organization."),
                 copies: [Copy(label: L10n.string("Permissions"), value: microsoftPermissionList)], isDone: done(.msPermissions)),
            Step(id: .msClient, title: L10n.string("Paste the application ID here"),
                 detail: L10n.string("Overview → Application (client) ID. For an app only your organization's accounts use, also its Directory (tenant) ID."),
                 isDone: appSaved),
            signIn
        ])
    }

    static func slack(opened: Set<StepID>, clientEntered: Bool, connected: Bool) -> ConnectorSetupAssistant {
        ConnectorSetupAssistant(service: .slack, steps: [
            Step(id: .slackCreate, title: L10n.string("Create the Yardlet app in Slack"),
                 detail: L10n.string("Opens Slack with Yardlet's manifest filled in: pick your workspace, press Next, then Create. It has the redirect URL, the 30 user scopes Slack's MCP server uses, MCP on, and PKCE."),
                 link: Link(title: L10n.string("Create in Slack"), url: SlackAppManifest.createURL),
                 copies: [Copy(label: L10n.string("Manifest"), value: SlackAppManifest.prettyJSON),
                          Copy(label: L10n.string("Redirect URL"), value: SlackAppManifest.redirectURL)],
                 isDone: opened.contains(.slackCreate) || clientEntered || connected),
            Step(id: .slackCredentials, title: L10n.string("Paste the client ID"),
                 detail: L10n.string("In the new app, Basic Information → App Credentials → Client ID. A PKCE app needs no secret."),
                 link: Link(title: L10n.string("Your Slack apps"), url: SlackAppManifest.appsURL),
                 isDone: clientEntered || connected),
            Step(id: .slackSignIn, title: L10n.string("Sign in to Slack"),
                 detail: L10n.string("Slack asks to allow Yardlet in your workspace. If your workspace needs an admin's approval, ask for it there."),
                 isDone: connected)
        ])
    }

    static let zoomCreate = URL(string: "https://marketplace.zoom.us/develop/create")!

    static var zoomPresets: [ConnectorPreset] { ConnectorPreset.all.filter(\.isZoom) }

    private static var zoomCredentialsDetail: String {
#if os(Windows)
        return L10n.string("App Credentials → Client ID and Client Secret. The secret stays on this computer, sealed for your Windows account.")
#else
        return L10n.string("App Credentials → Client ID and Client Secret. Your keychain keeps the secret.")
#endif
    }

    static func zoomScopeList(_ products: [ConnectorPreset]) -> String {
        products.flatMap { ($0.scope ?? "").split(separator: " ").map(String.init) }.joined(separator: "\n")
    }

    static func zoom(opened: Set<StepID>, products: [ConnectorPreset], clientEntered: Bool, connected: Bool) -> ConnectorSetupAssistant {
        ConnectorSetupAssistant(service: .zoom, steps: [
            Step(id: .zoomCreate, title: L10n.string("Create a Zoom app"),
                 detail: L10n.string("Zoom App Marketplace → Develop → Build App → General App, user-managed. Under OAuth, add the redirect URL below to the redirect URL and the allow list."),
                 link: Link(title: L10n.string("Build an app on Zoom"), url: zoomCreate),
                 copies: [Copy(label: L10n.string("App name"), value: appName),
                          Copy(label: L10n.string("Redirect URL"), value: ConnectorOAuth.registeredClientRedirectURI.absoluteString)],
                 isDone: opened.contains(.zoomCreate) || clientEntered || connected),
            Step(id: .zoomScopes, title: L10n.string("Add the scopes"),
                 detail: L10n.string("Scopes → Add Scopes: the ones below for the products you connect. Yardlet asks Zoom only to read."),
                 copies: [Copy(label: L10n.string("Scopes"), value: zoomScopeList(products))],
                 isDone: opened.contains(.zoomScopes) || clientEntered || connected),
            Step(id: .zoomCredentials, title: L10n.string("Paste the client ID and secret"),
                 detail: zoomCredentialsDetail,
                 isDone: clientEntered || connected),
            Step(id: .zoomSignIn, title: L10n.string("Sign in to Zoom"),
                 detail: L10n.string("Each product signs in once in your browser."), isDone: connected)
        ])
    }

    static let appStoreConnectKeys = URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!
    static let appStoreConnectKeyGuide =
        URL(string: "https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api")!

    static func appStoreConnect(opened: Set<StepID>, keyChosen: Bool) -> ConnectorSetupAssistant {
        ConnectorSetupAssistant(service: .appStoreConnect, steps: [
            Step(id: .ascCreateKey, title: L10n.string("Create an API key in App Store Connect"),
                 detail: L10n.string("Users and Access → Integrations → App Store Connect API. An Account Holder or Admin makes a team key and picks its role: Admin covers every tool here, App Manager all but answering reviews. An individual key, made in your profile, has your own access."),
                 link: Link(title: L10n.string("Open App Store Connect"), url: appStoreConnectKeys),
                 isDone: opened.contains(.ascCreateKey) || keyChosen),
            Step(id: .ascKeyFile, title: L10n.string("Choose the key file and enter its IDs"),
                 detail: L10n.string("App Store Connect lets you download the .p8 file once. Yardlet reads the key ID from the file's name; a team key also needs the issuer ID shown above the keys."),
                 isDone: keyChosen),
            Step(id: .ascConnect, title: L10n.string("Connect"),
                 detail: AppStoreConnectWords.connecting,
                 isDone: false)
        ])
    }

    static let mailServiceSteps: [StepID] = [.mailService1, .mailService2, .mailService3]

    static func mail(_ preset: MailServerPreset?, address: String? = nil, opened: Set<StepID>, accountEntered: Bool) -> ConnectorSetupAssistant {
        let serviceSteps = (preset?.steps ?? []).prefix(mailServiceSteps.count).enumerated().map { index, step in
            let id = mailServiceSteps[index]
            let url = step.createsAppPassword ? preset?.appPasswordURL(for: address) : step.link
            return Step(id: id, title: L10n.string(step.text), detail: nil,
                        link: url.map { Link(title: L10n.string("Open"), url: $0) },
                        isDone: opened.contains(id) || accountEntered)
        }
        return ConnectorSetupAssistant(service: .mail, steps: serviceSteps + [
            Step(id: .mailAccount, title: L10n.string("Enter the address and the app password"),
                 detail: L10n.string("The app password the service made, not the password you sign in to its website with."),
                 isDone: accountEntered),
            Step(id: .mailConnect, title: L10n.string("Connect"),
                 detail: L10n.string("Yardlet signs in to the mail server once to check it, and keeps the password in your keychain."),
                 isDone: false)
        ])
    }

    enum Validation: Equatable {
        case empty
        case valid
        case invalid(String)

        var isValid: Bool { self == .valid }
        var message: String? {
            if case .invalid(let message) = self { return message }
            return nil
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validateGoogleClientID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        if value.hasPrefix("GOCSPX-") { return .invalid(L10n.string("That is the client secret; the client ID ends with .apps.googleusercontent.com.")) }
        let suffix = ".apps.googleusercontent.com"
        guard value.hasSuffix(suffix), value.count > suffix.count,
              value.dropLast(suffix.count).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return .invalid(L10n.string("A Google client ID ends with .apps.googleusercontent.com."))
        }
        return .valid
    }

    static func validateGoogleSecret(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        if value.hasSuffix(".apps.googleusercontent.com") {
            return .invalid(L10n.string("That is the client ID; the secret is the other value, often starting with GOCSPX-."))
        }
        guard !value.contains(where: \.isWhitespace), value.count >= 16 else {
            return .invalid(L10n.string("The client secret looks cut off."))
        }
        return .valid
    }

    static func validateSlackClientID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else {
            return .invalid(L10n.string("A Slack client ID is two numbers with a dot between, like 123.456."))
        }
        return .valid
    }

    static func validateAppStoreKeyID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        return AppStoreConnectKey.isKeyID(value.uppercased()) ? .valid
            : .invalid(L10n.string("A key ID is 10 letters and digits, such as 2X9R4HXF34."))
    }

    static func validateIssuerID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        return UUID(uuidString: value) != nil ? .valid
            : .invalid(L10n.string("An issuer ID looks like 57246542-96fe-1a63-e053-0824d011072a."))
    }

    static func validateMicrosoftClientID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        return UUID(uuidString: value) != nil ? .valid
            : .invalid(L10n.string("An application ID looks like 11111111-2222-3333-4444-555555555555."))
    }

    static func validateMicrosoftTenant(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        let domain = value.contains(".") && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        return UUID(uuidString: value) != nil || domain || ["common", "organizations", "consumers"].contains(value.lowercased())
            ? .valid : .invalid(L10n.string("A directory ID is a GUID or a domain such as contoso.onmicrosoft.com."))
    }

    static func validateZoomClientID(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        return value.count >= 10 && value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
            ? .valid : .invalid(L10n.string("A Zoom client ID is letters and digits, such as aBcD1234EfGh5678."))
    }

    static func validateZoomSecret(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        return value.count >= 16 && !value.contains(where: \.isWhitespace) ? .valid
            : .invalid(L10n.string("The client secret looks cut off."))
    }

    static func validateSlackSecret(_ text: String) -> Validation {
        let value = trimmed(text)
        guard !value.isEmpty else { return .empty }
        guard value.count == 32, value.allSatisfy(\.isHexDigit) else {
            return .invalid(L10n.string("A Slack client secret is 32 letters and digits (0–9, a–f)."))
        }
        return .valid
    }
}
