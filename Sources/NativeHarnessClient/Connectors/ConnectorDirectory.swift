import Foundation
import YardletAgentTools

struct ConnectorPreset: Identifiable, Equatable, Sendable {
    enum SignIn: Equatable, Sendable {
        case oauth
        case registeredClient
        case token
        case none
        case googleAccount
        case microsoftAccount
        case appStoreConnectKey
        case macPermission
        case localApp
        case mailPassword
    }

    var id: String
    var name: String
    var serverURL: URL
    var signIn: SignIn
    var signInHosts: [String] = []
    var acceptsRegisteredClient = false
    var tokenQueryParameter: String?
    var scope: String?
    var authorizationParameters: [String: String] = [:]
    var symbol: String
    var setupURL: URL?
    var note: String?
    var claudeAINames: [String] = []
    var codexPlugins: [String] = []
    var packages: [String] = []

    var usesToken: Bool { signIn == .token }
    var needsRegisteredClient: Bool { signIn == .registeredClient }
    var isZoom: Bool { id.hasPrefix("zoom-") }

    static func preset(id: String) -> ConnectorPreset? { all.first { $0.id == id } }

    func vouchesForSignIn(on host: String, serverURL: URL) -> Bool {
        signInHosts.contains(host.lowercased())
            && MCPServerAddress.canonical(serverURL) == MCPServerAddress.canonical(self.serverURL)
    }

    static func preset(for url: URL) -> ConnectorPreset? {
        let canonical = MCPServerAddress.canonical(url)
        if let exact = all.first(where: { MCPServerAddress.canonical($0.serverURL) == canonical }) { return exact }
        let host = url.host()?.lowercased()
        return all.first { $0.serverURL.host()?.lowercased() == host && host != "127.0.0.1" }
    }

    private static let googleOffline = ["access_type": "offline", "prompt": "consent"]
    private static let googleSetup = URL(string: "https://console.cloud.google.com/auth/clients")!

    var localService: LocalConnectorService? {
        switch signIn {
        case .googleAccount, .microsoftAccount, .appStoreConnectKey, .macPermission, .localApp, .mailPassword:
            LocalConnectorService(presetID: id)
        case .oauth, .registeredClient, .token, .none: nil
        }
    }

    func isNamed(_ name: String) -> Bool {
        let wanted = name.lowercased().trimmingCharacters(in: .whitespaces)
        let prefix = ClaudeNativeMCPConfig.claudeAIPrefix.lowercased()
        return wanted == self.name.lowercased()
            || claudeAINames.contains { $0.lowercased() == wanted || $0.lowercased().replacingOccurrences(of: prefix, with: "") == wanted }
            || codexPlugins.contains(wanted)
    }

    static let all: [ConnectorPreset] = [
        ConnectorPreset(id: "linear", name: "Linear", serverURL: URL(string: "https://mcp.linear.app/mcp")!,
                        signIn: .oauth, symbol: "checklist",
                        claudeAINames: ["claude.ai Linear"], codexPlugins: ["linear"]),
        ConnectorPreset(id: "notion", name: "Notion", serverURL: URL(string: "https://mcp.notion.com/mcp")!,
                        signIn: .oauth, symbol: "doc.text",
                        claudeAINames: ["claude.ai Notion"], codexPlugins: ["notion"]),
        ConnectorPreset(id: "slack", name: "Slack", serverURL: URL(string: "https://mcp.slack.com/mcp")!,
                        signIn: .registeredClient, symbol: "number",
                        setupURL: URL(string: "https://api.slack.com/apps")!,
                        note: "Needs a Slack app of your own, made from Yardlet's manifest in a few clicks. Enter its client ID.",
                        claudeAINames: ["claude.ai Slack"], codexPlugins: ["slack"]),
        ConnectorPreset(id: "gmail", name: "Gmail", serverURL: GoogleWorkspaceEndpoint.gmail.url,
                        signIn: .googleAccount, scope: LocalConnectorService.gmail.scopes.joined(separator: " "),
                        authorizationParameters: googleOffline, symbol: "envelope", setupURL: GoogleOAuth.personalModeURL,
                        note: "Create a Personal Mode client for each Google account you use with agent tools.",
                        claudeAINames: ["claude.ai Gmail"], codexPlugins: ["gmail"]),
        ConnectorPreset(id: "google-calendar", name: "Google Calendar",
                        serverURL: GoogleWorkspaceEndpoint.calendar.url, signIn: .googleAccount,
                        scope: LocalConnectorService.googleCalendar.scopes.joined(separator: " "),
                        authorizationParameters: googleOffline, symbol: "calendar", setupURL: GoogleOAuth.personalModeURL,
                        note: "Create a Personal Mode client for each Google account you use with agent tools.",
                        claudeAINames: ["claude.ai Google Calendar"], codexPlugins: ["google-calendar", "google_calendar"]),
        ConnectorPreset(id: "google-drive", name: "Google Drive",
                        serverURL: GoogleWorkspaceEndpoint.drive.url, signIn: .googleAccount,
                        scope: LocalConnectorService.googleDrive.scopes.joined(separator: " "),
                        authorizationParameters: googleOffline, symbol: "externaldrive", setupURL: GoogleOAuth.personalModeURL,
                        note: "Create a Personal Mode client for each Google account you use with agent tools.",
                        claudeAINames: ["claude.ai Google Drive"], codexPlugins: ["google-drive", "google_drive"]),
        ConnectorPreset(id: "google-analytics", name: "Google Analytics",
                        serverURL: GoogleOAuth.Endpoints.live.analyticsAdminAPI, signIn: .googleAccount,
                        scope: GoogleAnalyticsToolCatalog.scopes.joined(separator: " "),
                        authorizationParameters: googleOffline, symbol: "chart.line.uptrend.xyaxis", setupURL: googleSetup,
                        note: "Yardlet's own Google Analytics 4 server, read only, with a Google OAuth app of your own."),
        ConnectorPreset(id: "google-ads", name: "Google Ads",
                        serverURL: GoogleOAuth.Endpoints.live.adsAPI, signIn: .googleAccount,
                        scope: GoogleAdsToolCatalog.scopes.joined(separator: " "),
                        authorizationParameters: googleOffline, symbol: "megaphone", setupURL: googleSetup,
                        note: "Yardlet's own Google Ads server, read only, with a Google OAuth app of your own."),
        ConnectorPreset(id: "outlook-mail", name: "Outlook Mail", serverURL: LocalConnectorService.outlookMail.address,
                        signIn: .microsoftAccount, symbol: "envelope.badge",
                        note: "Yardlet's own Outlook mail server on Microsoft Graph. Each Microsoft account signs in once."),
        ConnectorPreset(id: "outlook-calendar", name: "Outlook Calendar", serverURL: LocalConnectorService.outlookCalendar.address,
                        signIn: .microsoftAccount, symbol: "calendar.badge.clock",
                        note: "Yardlet's own Outlook calendar server, with the same Microsoft app as Outlook Mail."),
        ConnectorPreset(id: "onedrive", name: "OneDrive", serverURL: LocalConnectorService.oneDrive.address,
                        signIn: .microsoftAccount, symbol: "cloud",
                        note: "Yardlet's own OneDrive server, with the same Microsoft app as Outlook Mail."),
        ConnectorPreset(id: "microsoft-teams", name: "Microsoft Teams", serverURL: LocalConnectorService.teams.address,
                        signIn: .microsoftAccount, symbol: "person.3",
                        note: "Yardlet's own Teams server, for work or school accounts, with the same Microsoft app as Outlook Mail."),
        ConnectorPreset(id: "apple-calendar", name: "Apple Calendar", serverURL: LocalConnectorService.appleCalendar.address,
                        signIn: .macPermission, symbol: "calendar",
                        note: "The calendars on this Mac, iCloud's and the other accounts' in Calendar. macOS asks once."),
        ConnectorPreset(id: "apple-reminders", name: "Apple Reminders", serverURL: LocalConnectorService.appleReminders.address,
                        signIn: .macPermission, symbol: "checklist",
                        note: "The reminders on this Mac. macOS asks once."),
        ConnectorPreset(id: "apple-contacts", name: "Apple Contacts", serverURL: LocalConnectorService.appleContacts.address,
                        signIn: .macPermission, symbol: "person.crop.circle",
                        note: "The contacts on this Mac, read only. macOS asks once."),
        ConnectorPreset(id: "github", name: "GitHub", serverURL: URL(string: "https://api.githubcopilot.com/mcp/")!,
                        signIn: .token, signInHosts: ["github.com"], acceptsRegisteredClient: true,
                        symbol: "chevron.left.forwardslash.chevron.right",
                        setupURL: URL(string: "https://github.com/settings/personal-access-tokens/new")!,
                        note: "Paste a personal access token, or use an OAuth app of your own.",
                        claudeAINames: ["claude.ai GitHub"], codexPlugins: ["github"]),
        ConnectorPreset(id: "browserbase", name: "Browserbase", serverURL: URL(string: "https://mcp.browserbase.com/mcp")!,
                        signIn: .token, tokenQueryParameter: "browserbaseApiKey", symbol: "globe",
                        setupURL: URL(string: "https://www.browserbase.com/settings")!,
                        note: "Paste your Browserbase API key. Browserbase takes it in the server address; it stays in your keychain.",
                        packages: ["@browserbasehq/mcp", "@browserbasehq/mcp-server-browserbase", "@browserbasehq/mcp-browserbase"]),
        ConnectorPreset(id: "atlassian", name: "Atlassian", serverURL: URL(string: "https://mcp.atlassian.com/v1/mcp")!,
                        signIn: .oauth, symbol: "square.stack.3d.up",
                        claudeAINames: ["claude.ai Atlassian"], codexPlugins: ["atlassian"]),
        ConnectorPreset(id: "sentry", name: "Sentry", serverURL: URL(string: "https://mcp.sentry.dev/mcp")!,
                        signIn: .oauth, symbol: "ladybug",
                        claudeAINames: ["claude.ai Sentry"], codexPlugins: ["sentry"]),
        ConnectorPreset(id: "asana", name: "Asana", serverURL: URL(string: "https://mcp.asana.com/mcp")!,
                        signIn: .oauth, symbol: "checkmark.circle"),
        ConnectorPreset(id: "clickup", name: "ClickUp", serverURL: URL(string: "https://mcp.clickup.com/mcp")!,
                        signIn: .oauth, symbol: "checklist.checked"),
        ConnectorPreset(id: "monday", name: "monday.com", serverURL: URL(string: "https://mcp.monday.com/mcp")!,
                        signIn: .oauth, symbol: "calendar.day.timeline.left", claudeAINames: ["claude.ai monday.com", "claude.ai Monday"]),
        ConnectorPreset(id: "todoist", name: "Todoist", serverURL: URL(string: "https://ai.todoist.net/mcp")!,
                        signIn: .oauth, signInHosts: ["todoist.com"], symbol: "checkmark.square"),
        ConnectorPreset(id: "airtable", name: "Airtable", serverURL: URL(string: "https://mcp.airtable.com/mcp")!,
                        signIn: .oauth, symbol: "tablecells"),
        ConnectorPreset(id: "miro", name: "Miro", serverURL: URL(string: "https://mcp.miro.com/")!,
                        signIn: .oauth, symbol: "rectangle.on.rectangle.angled"),
        ConnectorPreset(id: "dropbox", name: "Dropbox", serverURL: URL(string: "https://mcp.dropbox.com/mcp")!,
                        signIn: .oauth, symbol: "shippingbox"),
        ConnectorPreset(id: "intercom", name: "Intercom", serverURL: URL(string: "https://mcp.intercom.com/mcp")!,
                        signIn: .oauth, symbol: "bubble.left.and.bubble.right"),
        ConnectorPreset(id: "zapier", name: "Zapier", serverURL: URL(string: "https://mcp.zapier.com/api/mcp/mcp")!,
                        signIn: .oauth, symbol: "bolt"),
        ConnectorPreset(id: "pipedream", name: "Pipedream", serverURL: URL(string: "https://mcp.pipedream.net/v2")!,
                        signIn: .oauth, signInHosts: ["mcp.pipedream.com"], symbol: "point.3.connected.trianglepath.dotted"),
        ConnectorPreset(id: "composio", name: "Composio", serverURL: URL(string: "https://connect.composio.dev/mcp")!,
                        signIn: .oauth, symbol: "square.grid.3x3"),
        ConnectorPreset(id: "make", name: "Make", serverURL: URL(string: "https://mcp.make.com/v2")!,
                        signIn: .oauth, symbol: "arrow.triangle.2.circlepath"),
        ConnectorPreset(id: "granola", name: "Granola", serverURL: URL(string: "https://mcp.granola.ai/mcp")!,
                        signIn: .oauth, symbol: "note.text"),
        ConnectorPreset(id: "fireflies", name: "Fireflies", serverURL: URL(string: "https://api.fireflies.ai/mcp")!,
                        signIn: .oauth, symbol: "mic"),
        ConnectorPreset(id: "gamma", name: "Gamma", serverURL: URL(string: "https://mcp.gamma.app/mcp")!,
                        signIn: .oauth, symbol: "rectangle.stack"),
        ConnectorPreset(id: "basecamp", name: "Basecamp", serverURL: URL(string: "https://mcp.basecamp.com/mcp")!,
                        signIn: .oauth, symbol: "mountain.2"),
        ConnectorPreset(id: "teamwork", name: "Teamwork", serverURL: URL(string: "https://mcp.ai.teamwork.com")!,
                        signIn: .oauth, symbol: "list.bullet.clipboard"),
        ConnectorPreset(id: "lucid", name: "Lucid", serverURL: URL(string: "https://mcp.lucid.app/mcp")!,
                        signIn: .oauth, symbol: "flowchart"),
        ConnectorPreset(id: "pandadoc", name: "PandaDoc", serverURL: URL(string: "https://mcp.pandadoc.com/v1/mcp")!,
                        signIn: .oauth, symbol: "signature"),
        ConnectorPreset(id: "fathom", name: "Fathom", serverURL: URL(string: "https://api.fathom.ai/mcp")!,
                        signIn: .oauth, signInHosts: ["fathom.video"], symbol: "waveform"),
        ConnectorPreset(id: "deepl", name: "DeepL", serverURL: URL(string: "https://mcp.deepl.com/v1/mcp")!,
                        signIn: .oauth, symbol: "translate"),
        ConnectorPreset(id: "mobbin", name: "Mobbin", serverURL: URL(string: "https://api.mobbin.com/mcp")!,
                        signIn: .oauth, signInHosts: ["ujasntkfphywizsdaapi.supabase.co"], symbol: "iphone"),
        ConnectorPreset(id: "zoom-meetings", name: "Zoom Meetings", serverURL: URL(string: "https://mcp.zoom.us/mcp/meeting/streamable")!,
                        signIn: .registeredClient,
                        scope: "meeting:read:search meeting:read:assets cloud_recording:read:list_user_recordings cloud_recording:read:content",
                        symbol: "video", setupURL: URL(string: "https://marketplace.zoom.us/develop/create")!,
                        note: "Needs a Zoom app of your own. Yardlet asks only to read meetings, their summaries, and recordings."),
        ConnectorPreset(id: "zoom-team-chat", name: "Zoom Team Chat", serverURL: URL(string: "https://mcp.zoom.us/mcp/chat/streamable")!,
                        signIn: .registeredClient,
                        scope: "team_chat:read:list_user_messages team_chat:read:list_user_sessions team_chat:read:channel "
                            + "team_chat:read:list_contacts team_chat:read:list_user_channels team_chat:read:list_members "
                            + "team_chat:read:list_user_files chat_channel:read",
                        symbol: "bubble.left.and.text.bubble.right", setupURL: URL(string: "https://marketplace.zoom.us/develop/create")!,
                        note: "Needs a Zoom app of your own. Yardlet asks only to read chats and channels."),
        ConnectorPreset(id: "zoom-docs", name: "Zoom Docs", serverURL: URL(string: "https://mcp.zoom.us/mcp/canvas/streamable")!,
                        signIn: .registeredClient,
                        scope: "docs:read:file docs:read:list_children docs:read:export docs:read:list_file_collaborators "
                            + "docs:read:general_access canvas:read:data_table canvas:read:comment canvas:write:file_search",
                        symbol: "doc.richtext", setupURL: URL(string: "https://marketplace.zoom.us/develop/create")!,
                        note: "Needs a Zoom app of your own. Yardlet asks only to read and search docs."),
        ConnectorPreset(id: "apollo-io", name: "Apollo.io", serverURL: URL(string: "https://mcp.apollo.io/mcp")!,
                        signIn: .oauth, scope: "read_user_profile app_scopes people_match organizations_enrich contacts_search",
                        symbol: "person.crop.rectangle.stack"),
        ConnectorPreset(id: "attio", name: "Attio", serverURL: URL(string: "https://mcp.attio.com/mcp")!,
                        signIn: .oauth, symbol: "person.2.crop.square.stack"),
        ConnectorPreset(id: "customer-io", name: "Customer.io", serverURL: URL(string: "https://mcp.customer.io/mcp")!,
                        signIn: .oauth, symbol: "envelope.open"),
        ConnectorPreset(id: "klaviyo", name: "Klaviyo", serverURL: URL(string: "https://mcp.klaviyo.com/mcp")!,
                        signIn: .oauth, symbol: "mail.stack"),
        ConnectorPreset(id: "mailerlite", name: "MailerLite", serverURL: URL(string: "https://mcp.mailerlite.com/mcp")!,
                        signIn: .oauth, symbol: "newspaper"),
        ConnectorPreset(id: "ahrefs", name: "Ahrefs", serverURL: URL(string: "https://api.ahrefs.com/mcp/mcp")!,
                        signIn: .oauth, symbol: "link"),
        ConnectorPreset(id: "semrush", name: "Semrush", serverURL: URL(string: "https://mcp.semrush.com/v2/mcp")!,
                        signIn: .oauth, symbol: "chart.bar.doc.horizontal"),
        ConnectorPreset(id: "similarweb", name: "Similarweb", serverURL: URL(string: "https://mcp.similarweb.com")!,
                        signIn: .oauth, symbol: "chart.xyaxis.line"),
        ConnectorPreset(id: "amplitude", name: "Amplitude", serverURL: URL(string: "https://mcp.amplitude.com/mcp")!,
                        signIn: .oauth, symbol: "waveform.path.ecg"),
        ConnectorPreset(id: "mixpanel", name: "Mixpanel", serverURL: URL(string: "https://mcp.mixpanel.com/mcp")!,
                        signIn: .oauth, symbol: "chart.pie"),
        ConnectorPreset(id: "xcode", name: "Xcode", serverURL: LocalConnectorService.xcode.address,
                        signIn: .localApp, symbol: "hammer",
                        note: "Xcode's own tools, while Xcode is open with a project and its Intelligence settings let other agents use them.",
                        packages: ["mcpbridge"]),
        ConnectorPreset(id: "app-store-connect", name: "App Store Connect", serverURL: AppStoreConnectAPI.liveBase,
                        signIn: .appStoreConnectKey, symbol: "app.badge",
                        setupURL: URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!,
                        note: "An App Store Connect API key: its .p8 file, key ID, and, for a team key, the issuer ID."),
        ConnectorPreset(id: "imap-mail", name: "Mail (IMAP)", serverURL: LocalConnectorService.imapMail.address,
                        signIn: .mailPassword, symbol: "envelope",
                        note: "iCloud, Naver, Daum, Kakao, NAVER WORKS, Yahoo, Zoho, Fastmail or another IMAP account, with an app password."),
        ConnectorPreset(id: "gitlab", name: "GitLab", serverURL: URL(string: "https://gitlab.com/api/v4/mcp")!,
                        signIn: .oauth, symbol: "arrow.triangle.branch"),
        ConnectorPreset(id: "supabase", name: "Supabase", serverURL: URL(string: "https://mcp.supabase.com/mcp")!,
                        signIn: .oauth, symbol: "server.rack"),
        ConnectorPreset(id: "neon", name: "Neon", serverURL: URL(string: "https://mcp.neon.tech/mcp")!,
                        signIn: .oauth, symbol: "cylinder.split.1x2"),
        ConnectorPreset(id: "prisma", name: "Prisma Postgres", serverURL: URL(string: "https://mcp.prisma.io/mcp")!,
                        signIn: .oauth, symbol: "cylinder", claudeAINames: ["claude.ai Prisma"]),
        ConnectorPreset(id: "netlify", name: "Netlify", serverURL: URL(string: "https://netlify-mcp.netlify.app/mcp")!,
                        signIn: .oauth, symbol: "globe.americas"),
        ConnectorPreset(id: "cloudflare", name: "Cloudflare", serverURL: URL(string: "https://bindings.mcp.cloudflare.com/mcp")!,
                        signIn: .oauth, symbol: "cloud", claudeAINames: ["claude.ai Cloudflare Developer Platform"]),
        ConnectorPreset(id: "posthog", name: "PostHog", serverURL: URL(string: "https://mcp.posthog.com/mcp")!,
                        signIn: .oauth, symbol: "chart.bar.xaxis"),
        ConnectorPreset(id: "semgrep", name: "Semgrep", serverURL: URL(string: "https://mcp.semgrep.ai/mcp")!,
                        signIn: .oauth, signInHosts: ["login.semgrep.dev"], symbol: "lock.shield"),
        ConnectorPreset(id: "postman", name: "Postman", serverURL: URL(string: "https://mcp.postman.com/mcp")!,
                        signIn: .oauth, symbol: "paperplane"),
        ConnectorPreset(id: "jam", name: "Jam", serverURL: URL(string: "https://mcp.jam.dev/mcp")!,
                        signIn: .oauth, symbol: "record.circle"),
        ConnectorPreset(id: "circleci", name: "CircleCI", serverURL: URL(string: "https://mcp.circleci.com/v1/mcp")!,
                        signIn: .oauth, symbol: "circle.circle"),
        ConnectorPreset(id: "browserstack", name: "BrowserStack", serverURL: URL(string: "https://mcp.browserstack.com/mcp")!,
                        signIn: .oauth, symbol: "macbook.and.iphone"),
        ConnectorPreset(id: "bugsnag", name: "BugSnag", serverURL: URL(string: "https://bugsnag.mcp.smartbear.com/mcp")!,
                        signIn: .oauth, signInHosts: ["oauth.bugsnag.com"], symbol: "exclamationmark.triangle"),
        ConnectorPreset(id: "swagger", name: "Swagger", serverURL: URL(string: "https://swagger.mcp.smartbear.com/mcp")!,
                        signIn: .oauth, signInHosts: ["auth.swaggerhub.com"], symbol: "curlybraces"),
        ConnectorPreset(id: "zephyr", name: "Zephyr", serverURL: URL(string: "https://zephyr.mcp.smartbear.com/mcp")!,
                        signIn: .oauth, symbol: "checkmark.seal"),
        ConnectorPreset(id: "grafana", name: "Grafana", serverURL: URL(string: "https://mcp.grafana.com/mcp")!,
                        signIn: .oauth, symbol: "gauge.medium"),
        ConnectorPreset(id: "honeycomb", name: "Honeycomb", serverURL: URL(string: "https://mcp.honeycomb.io/mcp")!,
                        signIn: .oauth, symbol: "hexagon"),
        ConnectorPreset(id: "axiom", name: "Axiom", serverURL: URL(string: "https://mcp.axiom.co/mcp")!,
                        signIn: .oauth, symbol: "list.bullet.rectangle"),
        ConnectorPreset(id: "statsig", name: "Statsig", serverURL: URL(string: "https://api.statsig.com/v1/mcp")!,
                        signIn: .oauth, symbol: "flag"),
        ConnectorPreset(id: "port", name: "Port", serverURL: URL(string: "https://mcp.port.io/v1")!,
                        signIn: .oauth, symbol: "square.stack.3d.down.right"),
        ConnectorPreset(id: "aiven", name: "Aiven", serverURL: URL(string: "https://mcp.aiven.live/mcp")!,
                        signIn: .oauth, signInHosts: ["console.aiven.io"], symbol: "cylinder.fill"),
        ConnectorPreset(id: "upstash", name: "Upstash", serverURL: URL(string: "https://mcp.upstash.com/mcp")!,
                        signIn: .oauth, symbol: "bolt.horizontal"),
        ConnectorPreset(id: "algolia", name: "Algolia", serverURL: URL(string: "https://mcp.algolia.com/mcp")!,
                        signIn: .oauth, symbol: "text.magnifyingglass"),
        ConnectorPreset(id: "contentful", name: "Contentful", serverURL: URL(string: "https://mcp.contentful.com/mcp")!,
                        signIn: .oauth, symbol: "square.text.square"),
        ConnectorPreset(id: "sanity", name: "Sanity", serverURL: URL(string: "https://mcp.sanity.io")!,
                        signIn: .oauth, symbol: "doc.plaintext"),
        ConnectorPreset(id: "workos", name: "WorkOS", serverURL: URL(string: "https://mcp.workos.com/mcp")!,
                        signIn: .oauth, symbol: "person.badge.key"),
        ConnectorPreset(id: "apify", name: "Apify", serverURL: URL(string: "https://mcp.apify.com/")!,
                        signIn: .oauth, symbol: "ant"),
        ConnectorPreset(id: "mapbox", name: "Mapbox", serverURL: URL(string: "https://mcp.mapbox.com/mcp")!,
                        signIn: .oauth, symbol: "map"),
        ConnectorPreset(id: "stripe", name: "Stripe", serverURL: URL(string: "https://mcp.stripe.com")!,
                        signIn: .oauth, symbol: "dollarsign.circle"),
        ConnectorPreset(id: "paypal", name: "PayPal", serverURL: URL(string: "https://mcp.paypal.com/mcp")!,
                        signIn: .oauth, symbol: "creditcard"),
        ConnectorPreset(id: "square", name: "Square", serverURL: URL(string: "https://mcp.squareup.com/mcp")!,
                        signIn: .oauth, symbol: "square.grid.2x2"),
        ConnectorPreset(id: "mercury", name: "Mercury", serverURL: URL(string: "https://mcp.mercury.com/mcp")!,
                        signIn: .oauth, scope: "read offline_access", symbol: "building.columns",
                        claudeAINames: ["claude.ai Mercury"]),
        ConnectorPreset(id: "webflow", name: "Webflow", serverURL: URL(string: "https://mcp.webflow.com/mcp")!,
                        signIn: .oauth, symbol: "macwindow"),
        ConnectorPreset(id: "wix", name: "Wix", serverURL: URL(string: "https://mcp.wix.com/mcp")!,
                        signIn: .oauth, symbol: "safari"),
        ConnectorPreset(id: "ramp", name: "Ramp", serverURL: URL(string: "https://mcp.ramp.com/mcp")!,
                        signIn: .oauth, scope: "transactions:read business:read cards:read", symbol: "dollarsign.square"),
        ConnectorPreset(id: "brex", name: "Brex", serverURL: URL(string: "https://api.brex.com/mcp")!,
                        signIn: .oauth,
                        scope: "openid offline_access users.readonly expenses.card.readonly accounts.cash.readonly",
                        symbol: "creditcard.fill"),
        ConnectorPreset(id: "paddle", name: "Paddle", serverURL: URL(string: "https://mcp.paddle.com/mcp")!,
                        signIn: .oauth, symbol: "cart"),
        ConnectorPreset(id: "beancount-io", name: "Beancount.io", serverURL: URL(string: "https://beancount.io/api-gateway/mcp")!,
                        signIn: .oauth, symbol: "book.closed"),
        ConnectorPreset(id: "hostinger", name: "Hostinger", serverURL: URL(string: "https://mcp.hostinger.com")!,
                        signIn: .oauth, symbol: "network"),
        ConnectorPreset(id: "figma-desktop", name: "Figma", serverURL: URL(string: "http://127.0.0.1:3845/mcp")!,
                        signIn: .none, symbol: "paintpalette",
                        note: "The Figma desktop app's server (turn it on in Dev Mode). Figma's remote server admits only apps Figma approved.",
                        claudeAINames: ["claude.ai Figma"], codexPlugins: ["figma"]),
        ConnectorPreset(id: "tavily", name: "Tavily", serverURL: URL(string: "https://mcp.tavily.com/mcp/")!,
                        signIn: .oauth, symbol: "magnifyingglass"),
        ConnectorPreset(id: "perplexity-computer", name: "Perplexity Computer",
                        serverURL: URL(string: "https://www.perplexity.ai/rest/computer/mcp")!,
                        signIn: .oauth, symbol: "sparkle.magnifyingglass"),
        ConnectorPreset(id: "exa", name: "Exa", serverURL: URL(string: "https://mcp.exa.ai/mcp")!,
                        signIn: .none, symbol: "magnifyingglass.circle"),
        ConnectorPreset(id: "huggingface", name: "Hugging Face", serverURL: URL(string: "https://huggingface.co/mcp")!,
                        signIn: .none, symbol: "face.smiling"),
        ConnectorPreset(id: "context7", name: "Context7", serverURL: URL(string: "https://mcp.context7.com/mcp")!,
                        signIn: .none, symbol: "books.vertical"),
        ConnectorPreset(id: "deepwiki", name: "DeepWiki", serverURL: URL(string: "https://mcp.deepwiki.com/mcp")!,
                        signIn: .none, symbol: "book.pages"),
        ConnectorPreset(id: "openai-docs", name: "OpenAI Docs", serverURL: URL(string: "https://developers.openai.com/mcp")!,
                        signIn: .none, symbol: "book"),
        ConnectorPreset(id: "microsoft-learn", name: "Microsoft Learn", serverURL: URL(string: "https://learn.microsoft.com/api/mcp")!,
                        signIn: .none, symbol: "graduationcap"),
        ConnectorPreset(id: "aws-knowledge", name: "AWS Knowledge", serverURL: URL(string: "https://knowledge-mcp.global.api.aws")!,
                        signIn: .none, symbol: "cloud.fill"),
        ConnectorPreset(id: "cloudflare-docs", name: "Cloudflare Docs", serverURL: URL(string: "https://docs.mcp.cloudflare.com/mcp")!,
                        signIn: .none, symbol: "doc.text.magnifyingglass"),
        ConnectorPreset(id: "twilio-docs", name: "Twilio Docs", serverURL: URL(string: "https://mcp.twilio.com/docs")!,
                        signIn: .none, symbol: "phone.bubble")
    ]
}

struct ConnectorImportSuggestion: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case preset(ConnectorPreset)
        case custom(name: String, url: URL)
        case program(name: String, server: NativeMCPServer, home: NativeMCPHome)
    }

    var target: Target
    var foundIn: [String]

    var id: String {
        switch target {
        case .preset(let preset): "preset|\(preset.id)"
        case .custom(_, let url): "custom|\(MCPServerAddress.canonical(url))"
        case .program(let name, let server, _): Self.programID(server.programKey, command: server.command ?? "", name: name)
        }
    }

    var name: String {
        switch target {
        case .preset(let preset): preset.name
        case .custom(let name, _): name
        case .program(let name, _, _): name
        }
    }

    var serverURL: URL? {
        switch target {
        case .preset(let preset): preset.serverURL
        case .custom(_, let url): url
        case .program: nil
        }
    }

    var connectsInOneClick: Bool {
        switch target {
        case .preset(let preset): [.oauth, .none, .macPermission, .localApp].contains(preset.signIn)
        case .custom: true
        case .program: false
        }
    }

    private static func programID(_ key: String?, command: String, name: String) -> String {
        "program|" + (key ?? "\(ExecutableLookup.current.programName(of: command))|\(name)")
    }

    static func suggestions(from inventory: [NativeMCPInventoryEntry], connected: [ConnectorRecord]) -> [ConnectorImportSuggestion] {
        let added = Set(connected.map { MCPServerAddress.canonical($0.serverURL) })
        let addedServices = Set(connected.compactMap(\.localService))
        let addedPrograms = Set(connected.compactMap { record in
            record.program.map { programID($0.key, command: $0.program, name: record.name) }
        })
        var order: [String] = []
        var byID: [String: ConnectorImportSuggestion] = [:]
        func found(_ target: Target, _ place: String) {
            let suggestion = ConnectorImportSuggestion(target: target, foundIn: [place])
            if case .preset(let preset) = target, let service = preset.localService, addedServices.contains(service) { return }
            if let url = suggestion.serverURL, added.contains(MCPServerAddress.canonical(url)) { return }
            if addedPrograms.contains(suggestion.id) { return }
            if var existing = byID[suggestion.id] {
                if !existing.foundIn.contains(place) { existing.foundIn.append(place) }
                byID[suggestion.id] = existing
            } else {
                order.append(suggestion.id)
                byID[suggestion.id] = suggestion
            }
        }
        for entry in inventory {
            let place = Self.place(entry.home)
            for server in entry.servers where server.name != AgentToolEnvironment.serverName {
                if let url = server.url {
                    if let preset = ConnectorPreset.preset(for: url) {
                        found(.preset(preset), place)
                    } else if url.scheme == "https" {
                        found(.custom(name: server.name, url: url), place)
                    }
                } else if let package = server.package,
                          let preset = ConnectorPreset.all.first(where: { $0.packages.contains { package.hasPrefix($0) } }) {
                    found(.preset(preset), place)
                } else if server.command != nil, server.isEnabled, !server.isAppHelper {
                    found(.program(name: server.name, server: server, home: entry.home), place)
                }
            }
            for name in entry.accountConnectors {
                switch entry.home.kind {
                case .claude:
                    if let preset = ConnectorPreset.all.first(where: { $0.claudeAINames.contains(name) }) {
                        found(.preset(preset), L10n.format("claude.ai · %@", Self.account(entry.home)))
                    }
                case .codex:
                    let base = String(name.split(separator: "@").first ?? "")
                    if let preset = ConnectorPreset.all.first(where: { $0.codexPlugins.contains(base) }) {
                        found(.preset(preset), L10n.string("Codex plugin"))
                    }
                case .antigravity, .app:
                    break
                }
            }
            for name in entry.apps {
                if let preset = ConnectorPreset.all.first(where: { $0.isNamed(name) }) {
                    found(.preset(preset), entry.home.account.map { L10n.format("Codex app · %@", $0) } ?? L10n.string("Codex app"))
                }
            }
        }
        let presetOrder = ConnectorPreset.all.map { "preset|\($0.id)" }
        return order.enumerated().compactMap { index, id in byID[id].map { (index, $0) } }
            .sorted { lhs, rhs in
                let left = presetOrder.firstIndex(of: lhs.1.id) ?? presetOrder.count
                let right = presetOrder.firstIndex(of: rhs.1.id) ?? presetOrder.count
                return left != right ? left < right : lhs.0 < rhs.0
            }
            .map(\.1)
    }

    static func account(_ home: NativeMCPHome) -> String {
        home.account ?? L10n.string("Default login")
    }

    static func place(_ home: NativeMCPHome) -> String {
        switch home.kind {
        case .claude: "Claude Code · " + account(home)
        case .codex: home.account.map { "Codex · \($0)" } ?? "Codex"
        case .antigravity: "Antigravity"
        case .app(let app, _): app.name
        }
    }
}

enum ConnectorTaskState: Equatable, Sendable {
    case on
    case off
    case harnessHasIt
}

struct ConnectorTaskScope: Equatable, Sendable {
    var harness: HarnessKind
    var nativeServerURLs: Set<String> = []
    var nativeServers: [HarnessRemoteServer] = []
    var yardletServedURLs: Set<String> = []
    var nativePrograms: Set<String> = []
    var bot: BotConnectorAccess?

    var leftOutNativeServers: [HarnessRemoteServer] {
        nativeServers.filter { yardletServedURLs.contains($0.address) }
    }

    static func canLeaveOutNativeServers(_ harness: HarnessKind) -> Bool { harness == .claudeCode }
}

final class ConnectorToolLabels: @unchecked Sendable {
    struct Label: Equatable, Sendable {
        var connector: String
        var presetID: String?
        var tool: String
        var account: String? = nil
        var localService: LocalConnectorService? = nil
        var icons: ConnectorIconSources = .none
        var takesAccount = false
        var view: String? = nil
        var readOnly = false
        var inputs: Set<String> = []

        func account(named argument: String?) -> String? {
            guard takesAccount else { return account }
            let named = argument?.trimmingCharacters(in: .whitespacesAndNewlines)
            return named?.isEmpty == false ? named : account
        }

        func connectorName(account argument: String?) -> String {
            account(named: argument).map { "\(connector) · \($0)" } ?? connector
        }
    }

    static let shared = ConnectorToolLabels()

    private let lock = NSLock()
    private var labels: [String: Label] = [:]
    private var changes = 0

    var generation: Int { lock.withLock { changes } }

    func update(_ records: [ConnectorRecord]) {
        var next: [String: Label] = [:]
        var sharedBy: [LocalConnectorService: ConnectorRecord] = [:]
        for record in records {
            for tool in record.offeredTools {
                guard let original = tool["name"]?.stringValue else { continue }
                next[ConnectorToolNaming.name(slug: record.slug, tool: original)] =
                    Label(connector: record.name, presetID: record.presetID, tool: original, account: record.account,
                          localService: record.localService, icons: record.iconSources,
                          view: MCPAppTool.viewURI(of: tool),
                          readOnly: tool["annotations"]?["readOnlyHint"] == .bool(true), inputs: Self.inputs(of: tool))
            }
            if let service = record.localService, service.sharesToolsAcrossAccounts, sharedBy[service] == nil {
                sharedBy[service] = record
            }
        }
        for (service, first) in sharedBy {
            let prefix = ConnectorToolNaming.accountToolPrefix(for: service, among: records)
            for tool in service.tools ?? records.filter({ $0.localService == service }).flatMap(\.offeredTools) {
                guard let original = tool["name"]?.stringValue else { continue }
                next[ConnectorToolNaming.name(slug: prefix, tool: original)] =
                    Label(connector: service.name, presetID: first.presetID, tool: original, localService: service,
                          icons: first.iconSources, takesAccount: true,
                          readOnly: tool["annotations"]?["readOnlyHint"] == .bool(true),
                          inputs: Self.inputs(of: tool).union([ConnectorToolNaming.accountArgument]))
            }
        }
        lock.withLock {
            guard labels != next else { return }
            labels = next
            changes += 1
        }
    }

    private static func inputs(of tool: ToolJSON) -> Set<String> {
        Set(tool["inputSchema"]?["properties"]?.objectValue.map { Array($0.keys) } ?? [])
    }

    func label(forTool name: String) -> Label? {
        lock.withLock { labels[name] }
    }

    func label(forClaudeTool name: String) -> Label? {
        let prefix = "mcp__\(AgentToolEnvironment.serverName)__"
        guard name.hasPrefix(prefix) else { return nil }
        return label(forTool: String(name.dropFirst(prefix.count)))
    }

    static func yardletToolName(fromHarnessTool title: String, allowsBareServerPrefix: Bool = false) -> String? {
        let name = harnessToolName(title)
        let server = AgentToolEnvironment.serverName
        let rest: String
        let allowsHashSuffix: Bool
        if name.hasPrefix("mcp__\(server)__") {
            rest = String(name.dropFirst("mcp__\(server)__".count))
            allowsHashSuffix = false
        } else if name.hasPrefix("mcp_\(server)_") {
            rest = String(name.dropFirst("mcp_\(server)_".count))
            allowsHashSuffix = true
        } else if allowsBareServerPrefix, name.hasPrefix("\(server)_") {
            rest = String(name.dropFirst("\(server)_".count))
            allowsHashSuffix = true
        } else {
            return nil
        }
        var candidate = rest
        if allowsHashSuffix, let underscore = rest.firstIndex(of: "_") {
            let prefix = rest[..<underscore]
            let tail = rest[rest.index(after: underscore)...]
            if [8, 16, 64].contains(prefix.count),
               prefix.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
               !tail.isEmpty {
                candidate = String(tail)
            }
        }
        while candidate.hasSuffix("_") { candidate.removeLast() }
        guard !candidate.isEmpty,
              candidate.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
              }) else { return nil }
        return candidate
    }

    static func harnessToolName(_ title: String) -> String {
        let run = "Run "
        guard title.hasPrefix(run) else { return title }
        let rest = title.dropFirst(run.count)
        guard rest.hasPrefix("mcp_"), !rest.contains(where: \.isWhitespace) else { return title }
        return String(rest)
    }

    func label(forHarnessTool name: String, allowsBareServerPrefix: Bool = false) -> (name: String, label: Label)? {
        guard let candidate = Self.yardletToolName(fromHarnessTool: name,
                                                   allowsBareServerPrefix: allowsBareServerPrefix),
              let label = label(forTool: candidate) else { return nil }
        return (candidate, label)
    }

    static func spaced(_ tool: String) -> String {
        tool.replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
    }
}
