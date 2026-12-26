import Foundation
import YardletAgentTools

struct ConnectorRecord: Codable, Equatable, Identifiable, Sendable {
    enum Authorization: String, Codable, Sendable {
        case unknown
        case oauth
        case token
        case none
    }

    enum Status: String, Codable, Sendable {
        case notConnected
        case connected
        case signInRequired
    }

    var id: UUID
    var name: String
    var slug: String
    var serverURL: URL
    var authorization: Authorization
    var status: Status
    var tools: [ToolJSON]
    var workspaceToolEndpoints: [String: GoogleWorkspaceEndpoint]?
    var toolsUpdatedAt: Date?
    var presetID: String?
    var oauthClientID: String?
    var scope: String?
    var authorizationParameters: [String: String]?
    var tokenQueryParameter: String?
    var localService: LocalConnectorService?
    var account: String?
    var accountSignInID: UUID?
    var googleOAuthClientID: String? = nil
    var googleUISignIn: Bool?
    var googleMailboxSignIn: Bool?
    var hasGoogleUISignIn: Bool {
        get { googleUISignIn == true }
        set {
            googleUISignIn = newValue
            if newValue { googleUISignInEnded = nil }
        }
    }
    var googleUISignInEnded: Bool?
    var googleMailboxSignInEnded: Bool?
    var googleAgentDisabled: Bool?
    var serverIcons: [MCPServerIcon]?
    var tokenHeader: String?
    var tokenPrefix: String?
    var program: ConnectorProgram?
    var mailServer: MailServerSettings?
    var approvedSignIn: ApprovedSignIn?

    struct ApprovedSignIn: Codable, Equatable, Sendable {
        var server: String
        var signInHost: String
    }

    init(
        id: UUID = UUID(),
        name: String,
        slug: String,
        serverURL: URL,
        authorization: Authorization = .unknown,
        status: Status = .notConnected,
        tools: [ToolJSON] = [],
        toolsUpdatedAt: Date? = nil,
        presetID: String? = nil,
        oauthClientID: String? = nil,
        scope: String? = nil,
        authorizationParameters: [String: String]? = nil,
        tokenQueryParameter: String? = nil,
        localService: LocalConnectorService? = nil,
        account: String? = nil,
        accountSignInID: UUID? = nil,
        serverIcons: [MCPServerIcon]? = nil,
        tokenHeader: String? = nil,
        program: ConnectorProgram? = nil,
        mailServer: MailServerSettings? = nil
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.serverURL = serverURL
        self.authorization = authorization
        self.status = status
        self.tools = tools
        self.toolsUpdatedAt = toolsUpdatedAt
        self.presetID = presetID
        self.oauthClientID = oauthClientID
        self.scope = scope
        self.authorizationParameters = authorizationParameters
        self.tokenQueryParameter = tokenQueryParameter
        self.localService = localService
        self.account = account
        self.accountSignInID = accountSignInID
        self.serverIcons = serverIcons
        self.tokenHeader = tokenHeader
        self.program = program
        self.mailServer = mailServer
    }

    enum CodingKeys: String, CodingKey {
        case id, name, slug, serverURL, authorization, status, tools, toolsUpdatedAt, presetID, oauthClientID, scope
        case authorizationParameters, tokenQueryParameter, localService, account, serverIcons, tokenHeader, tokenPrefix, program, mailServer
        case googleOAuthClientID, googleAgentDisabled, googleMailboxSignIn, googleUISignInEnded, googleMailboxSignInEnded
        case googleUISignIn = "hasGoogleUISignIn"
        case workspaceToolEndpoints
        case approvedSignIn
        case accountSignInID = "googleAccountID"
    }

    var credentialID: UUID { accountSignInID ?? id }

    var credentialDestination: String {
        if let program { return "program:" + program.program }
        if let provider = localService?.accountProvider { return provider.credentialDestination }
        if localService == .imapMail, let mailServer { return mailServer.credentialDestination }
        return MCPServerAddress.canonical(serverURL)
    }

    var preset: ConnectorPreset? {
        guard let preset = presetID.flatMap(ConnectorPreset.preset(id:)) else { return nil }
        return (preset.localService != nil) == (localService != nil) ? preset : nil
    }

    var isGoogle: Bool { localService?.isGoogle == true }

    var signsInPerAccount: Bool { localService?.accountProvider != nil }

    var needsItsSignInAgain: Bool { status == .signInRequired && toolsUpdatedAt != nil }

    var needsWorkspaceToolDiscovery: Bool {
        localService?.usesWorkspaceMCP == true && workspaceToolEndpoints?.isEmpty != false
    }

    var offeredTools: [ToolJSON] { localService?.tools ?? tools }

    var displayName: String {
        guard let account, account.caseInsensitiveCompare(name) != .orderedSame else { return name }
        return "\(name) · \(account)"
    }

    var usesRegisteredClient: Bool { oauthClientID?.isEmpty == false }

    var needsSetupBeforeConnecting: Bool {
        guard let preset, !usesRegisteredClient, authorization != .token else { return false }
        return preset.needsRegisteredClient || preset.usesToken
    }
}

enum ConnectorAccountProvider: String, Sendable, CaseIterable {
    case google
    case microsoft

    var name: String {
        switch self {
        case .google: "Google"
        case .microsoft: "Microsoft"
        }
    }

    var credentialDestination: String { "account:" + rawValue }

    var services: [LocalConnectorService] {
        switch self {
        case .google: LocalConnectorService.google
        case .microsoft: LocalConnectorService.microsoft
        }
    }
}

enum LocalConnectorService: String, Codable, Sendable, CaseIterable, Identifiable {
    case gmail
    case googleCalendar = "google-calendar"
    case googleDrive = "google-drive"
    case googleAnalytics = "google-analytics"
    case googleAds = "google-ads"
    case outlookMail = "outlook-mail"
    case outlookCalendar = "outlook-calendar"
    case oneDrive = "onedrive"
    case teams = "microsoft-teams"
    case appStoreConnect = "app-store-connect"
    case appleCalendar = "apple-calendar"
    case appleReminders = "apple-reminders"
    case appleContacts = "apple-contacts"
    case xcode
    case imapMail = "imap-mail"

    static let google: [LocalConnectorService] = [.gmail, .googleCalendar, .googleDrive, .googleAnalytics, .googleAds]
    static let googleDefaults: [LocalConnectorService] = [.gmail, .googleCalendar, .googleDrive]
    static let microsoft: [LocalConnectorService] = [.outlookMail, .outlookCalendar, .oneDrive, .teams]
    static let mac: [LocalConnectorService] = [.appleCalendar, .appleReminders, .appleContacts]

    var isGoogle: Bool { Self.google.contains(self) }
    var isMicrosoft: Bool { Self.microsoft.contains(self) }

    var sharesToolsAcrossAccounts: Bool { accountProvider != nil || self == .imapMail }

    var accountProvider: ConnectorAccountProvider? {
        if isGoogle { return .google }
        if isMicrosoft { return .microsoft }
        return nil
    }
    var isMac: Bool { Self.mac.contains(self) }

    var id: String { rawValue }

    var presetID: String { rawValue }

    var name: String {
        switch self {
        case .gmail: "Gmail"
        case .googleCalendar: "Google Calendar"
        case .googleDrive: "Google Drive"
        case .googleAnalytics: "Google Analytics"
        case .googleAds: "Google Ads"
        case .outlookMail: "Outlook Mail"
        case .outlookCalendar: "Outlook Calendar"
        case .oneDrive: "OneDrive"
        case .teams: "Microsoft Teams"
        case .appStoreConnect: "App Store Connect"
        case .appleCalendar: "Apple Calendar"
        case .appleReminders: "Apple Reminders"
        case .appleContacts: "Apple Contacts"
        case .xcode: "Xcode"
        case .imapMail: "Mail (IMAP)"
        }
    }

    var slugBase: String {
        switch self {
        case .gmail: "gmail"
        case .googleCalendar: "calendar"
        case .googleDrive: "drive"
        case .googleAnalytics: "analytics"
        case .googleAds: "google_ads"
        case .outlookMail: "outlook"
        case .outlookCalendar: "outlook_calendar"
        case .oneDrive: "onedrive"
        case .teams: "teams"
        case .appStoreConnect: "app_store_connect"
        case .appleCalendar: "apple_calendar"
        case .appleReminders: "apple_reminders"
        case .appleContacts: "apple_contacts"
        case .xcode: "xcode"
        case .imapMail: "mail"
        }
    }

    var address: URL {
        switch self {
        case .gmail: GoogleWorkspaceEndpoint.gmail.url
        case .googleCalendar: GoogleWorkspaceEndpoint.calendar.url
        case .googleDrive: GoogleWorkspaceEndpoint.drive.url
        case .googleAnalytics: GoogleOAuth.Endpoints.live.analyticsAdminAPI
        case .googleAds: GoogleOAuth.Endpoints.live.adsAPI
        case .outlookMail, .outlookCalendar, .oneDrive, .teams: MicrosoftOAuth.Endpoints.live.address(for: self)
        case .appStoreConnect: AppStoreConnectAPI.liveBase
        case .appleCalendar: URL(filePath: "/System/Applications/Calendar.app", directoryHint: .isDirectory)
        case .appleReminders: URL(filePath: "/System/Applications/Reminders.app", directoryHint: .isDirectory)
        case .appleContacts: URL(filePath: "/System/Applications/Contacts.app", directoryHint: .isDirectory)
        case .xcode: XcodeBridge.defaultExecutable
        case .imapMail: URL(string: "imaps://localhost")!
        }
    }

    var scopes: [String] {
        switch self {
        case .gmail, .googleCalendar, .googleDrive: GoogleOAuth.workspaceScopes(for: self)
        case .googleAnalytics: GoogleAnalyticsToolCatalog.scopes
        case .googleAds: GoogleAdsToolCatalog.scopes
        case .outlookMail: OutlookMailToolCatalog.scopes
        case .outlookCalendar: OutlookCalendarToolCatalog.scopes
        case .oneDrive: OneDriveToolCatalog.scopes
        case .teams: TeamsToolCatalog.scopes
        default: []
        }
    }

    var tools: [ToolJSON]? {
        switch self {
        case .gmail, .googleCalendar, .googleDrive: nil
        case .googleAnalytics: GoogleAnalyticsToolCatalog.tools
        case .googleAds: GoogleAdsToolCatalog.tools
        case .outlookMail: OutlookMailToolCatalog.tools
        case .outlookCalendar: OutlookCalendarToolCatalog.tools
        case .oneDrive: OneDriveToolCatalog.tools
        case .teams: TeamsToolCatalog.tools
        case .appStoreConnect: AppStoreConnectToolCatalog.tools
        case .appleCalendar: MacCalendarToolCatalog.tools
        case .appleReminders: MacRemindersToolCatalog.tools
        case .appleContacts: MacContactsToolCatalog.tools
        case .xcode: nil
        case .imapMail: MailAccountToolCatalog.tools
        }
    }

    var approvalRequiredTools: Set<String> {
        switch self {
        case .gmail, .googleCalendar, .googleDrive: []
        case .outlookMail: OutlookMailToolCatalog.approvalRequired
        case .outlookCalendar: OutlookCalendarToolCatalog.approvalRequired
        case .oneDrive: OneDriveToolCatalog.approvalRequired
        case .teams: TeamsToolCatalog.approvalRequired
        case .appStoreConnect: AppStoreConnectToolCatalog.approvalRequired
        case .imapMail: MailAccountToolCatalog.approvalRequired
        case .appleCalendar: MacCalendarToolCatalog.approvalRequired
        case .appleReminders: MacRemindersToolCatalog.approvalRequired
        case .googleAnalytics, .googleAds, .appleContacts, .xcode: []
        }
    }

    var apiIDs: [String] {
        switch self {
        case .gmail: ["gmail.googleapis.com"]
        case .googleCalendar: ["calendar-json.googleapis.com"]
        case .googleDrive: ["drive.googleapis.com"]
        case .googleAnalytics: ["analyticsadmin.googleapis.com", "analyticsdata.googleapis.com"]
        case .googleAds: ["googleads.googleapis.com"]
        default: []
        }
    }

    init?(presetID: String) {
        self.init(rawValue: presetID)
    }
}

struct ConnectorCredential: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case oauth
        case token
        case client
        case signingKey
        case program
        case password
    }

    var kind: Kind
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var scope: String?
    var clientID: String?
    var clientSecret: String?
    var tokenEndpoint: URL?
    var tokenEndpointAuthMethod: String?
    var resource: String?
    var refreshScope: String?
    var uiAccessToken: String?
    var uiRefreshToken: String?
    var uiExpiresAt: Date?
    var uiClientID: String?
    var uiClientSecret: String?
    var uiGrantedScopes: String?
    var uiMailboxGrant: GoogleMailboxGrant?
    var keyID: String?
    var issuerID: String?
    var privateKey: String?
    var program: ConnectorProgramSpec?
    var destination: String?

    static func password(_ value: String) -> ConnectorCredential {
        ConnectorCredential(kind: .password, accessToken: value)
    }

    static func token(_ value: String) -> ConnectorCredential {
        ConnectorCredential(kind: .token, accessToken: value)
    }

    static func client(id: String, secret: String?) -> ConnectorCredential {
        ConnectorCredential(kind: .client, accessToken: "", clientID: id, clientSecret: secret)
    }

    static func signingKey(id: String, issuer: String?, privateKey: String) -> ConnectorCredential {
        ConnectorCredential(kind: .signingKey, accessToken: "", keyID: id, issuerID: issuer, privateKey: privateKey)
    }

    static func program(_ spec: ConnectorProgramSpec) -> ConnectorCredential {
        ConnectorCredential(kind: .program, accessToken: "", program: spec)
    }

    var presentedToken: String? {
        kind == .client || kind == .signingKey || kind == .program || accessToken.isEmpty ? nil : accessToken
    }

    var clientOnly: ConnectorCredential? {
        guard let clientID, !clientID.isEmpty else { return nil }
        let client = ConnectorCredential.client(id: clientID, secret: clientSecret)
        return destination.map(client.bound(to:)) ?? client
    }

    func bound(to destination: String) -> ConnectorCredential {
        var bound = self
        bound.destination = destination
        return bound
    }

    var keptAfterDisconnect: ConnectorCredential? {
        kind == .program ? self : clientOnly
    }

    func needsRefresh(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 60
    }
}

protocol ConnectorCredentialStoring: Sendable {
    func load(_ id: UUID) throws -> ConnectorCredential?
    func save(_ credential: ConnectorCredential, for id: UUID) throws
    func delete(_ id: UUID) throws
}

extension ConnectorCredentialStoring {
    func bound(to destination: String) -> ConnectorCredentialDestinationStore {
        ConnectorCredentialDestinationStore(base: self, destination: destination)
    }
}

struct ConnectorCredentialDestinationStore: ConnectorCredentialStoring {
    let base: any ConnectorCredentialStoring
    let destination: String

    func load(_ id: UUID) throws -> ConnectorCredential? {
        guard let credential = try base.load(id) else { return nil }
        guard let bound = credential.destination else {
            let bound = credential.bound(to: destination)
            try? base.save(bound, for: id)
            return bound
        }
        return bound == destination ? credential : nil
    }

    func save(_ credential: ConnectorCredential, for id: UUID) throws {
        try base.save(credential.bound(to: destination), for: id)
    }

    func delete(_ id: UUID) throws {
        try base.delete(id)
    }
}

final class InMemoryConnectorCredentialStore: ConnectorCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: [UUID: ConnectorCredential] = [:]

    init(_ credentials: [UUID: ConnectorCredential] = [:]) {
        self.credentials = credentials
    }

    func load(_ id: UUID) throws -> ConnectorCredential? {
        lock.withLock { credentials[id] }
    }

    func save(_ credential: ConnectorCredential, for id: UUID) throws {
        lock.withLock { credentials[id] = credential }
    }

    func delete(_ id: UUID) throws {
        _ = lock.withLock { credentials.removeValue(forKey: id) }
    }
}

enum ConnectorToolNaming {
    static let maximumLength = 43
    static let maximumSlugLength = 20
    static let accountArgument = "account"

    static func accountToolPrefix(for service: LocalConnectorService, among records: [ConnectorRecord]) -> String {
        slug(for: service.slugBase, taken: Set(records.filter { $0.localService != service }.map(\.slug)))
    }

    static func slug(for name: String, taken: Set<String>) -> String {
        var base = String(name.lowercased().unicodeScalars.map { scalar -> Character in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : "_"
        })
        base = base.split(separator: "_").joined(separator: "_")
        if base.count > maximumSlugLength { base = String(base.prefix(maximumSlugLength)) }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if base.isEmpty { base = "connector" }
        let reserved = String(AgentToolCatalog.browserToolPrefix.dropLast())
        var candidate = base
        var suffix = 2
        while candidate == reserved || taken.contains(candidate) {
            candidate = "\(base)\(suffix)"
            suffix += 1
        }
        return candidate
    }

    static func name(slug: String, tool: String) -> String {
        let cleaned = String(tool.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
                ? Character(scalar) : "_"
        })
        let full = "\(slug)_\(cleaned)"
        guard full.count > maximumLength else { return full }
        let hash = String(format: "%08x", fnv1a(tool))
        return "\(full.prefix(maximumLength - hash.count - 1))_\(hash)"
    }

    private static func fnv1a(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
