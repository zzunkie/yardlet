import Foundation
import YardletAgentTools

enum SlackAppManifest {
    static let appName = "Yardlet"

    static let userScopes = [
        "canvases:read", "canvases:write",
        "channels:history", "channels:read", "channels:write",
        "chat:write",
        "emoji:read",
        "files:read", "files:write",
        "groups:history", "groups:read", "groups:write",
        "im:history", "im:read", "im:write",
        "lists:read", "lists:write",
        "mpim:history", "mpim:read", "mpim:write",
        "reactions:read", "reactions:write",
        "search:read.files", "search:read.im", "search:read.mpim", "search:read.private", "search:read.public",
        "search:read.users",
        "users:read", "users:read.email"
    ]

    static var redirectURL: String { ConnectorOAuth.registeredClientRedirectURI.absoluteString }

    static var manifest: ToolJSON {
        .object([
            "display_information": .object([
                "name": .string(appName),
                "description": .string("Slack for the coding agents Yardlet runs, through Slack's MCP server."),
                "background_color": .string("#1f2933")
            ]),
            "oauth_config": .object([
                "redirect_urls": .array([.string(redirectURL)]),
                "scopes": .object(["user": .array(userScopes.map(ToolJSON.string))]),
                "pkce_enabled": .bool(true)
            ]),
            "settings": .object([
                "is_mcp_enabled": .bool(true),
                "org_deploy_enabled": .bool(false),
                "socket_mode_enabled": .bool(false)
            ])
        ])
    }

    static var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(manifest)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static var prettyJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return (try? encoder.encode(manifest)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static var createURL: URL {
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let encoded = json.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return URL(string: "https://api.slack.com/apps?new_app=1&manifest_json=\(encoded)")!
    }

    static let appsURL = URL(string: "https://api.slack.com/apps")!
}
