import Foundation

struct BrowserSite: Hashable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ address: String) {
        guard let colon = address.firstIndex(of: ":"), address[colon...].hasPrefix("://"),
              !address.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let authority = address[address.index(colon, offsetBy: 3)...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, authority.unicodeScalars.allSatisfy({ $0.isASCII && !"\\@%".unicodeScalars.contains($0) })
        else { return nil }
        guard let components = URLComponents(string: address),
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        self.scheme = scheme
        self.host = host
        port = components.port ?? Self.defaultPort(scheme)
    }

    var text: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(name)" + (port == Self.defaultPort(scheme) ? "" : ":\(port)")
    }

    var namesThisMac: Bool { ["localhost", "127.0.0.1", "::1", "0.0.0.0", "::"].contains(host) }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }
}

enum BrowserNavigationTarget: Hashable, Sendable {
    case blank
    case file
    case site(BrowserSite)
    case other(String)

    init(_ address: String) {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        switch BrowserURLPolicy.scheme(of: value) {
        case "about" where value.lowercased() == "about:blank": self = .blank
        case "file": self = .file
        case "http", "https": self = BrowserSite(value).map(Self.site) ?? .other(value)
        default: self = .other(value)
        }
    }

    var passKey: String {
        switch self {
        case .blank: "about:blank"
        case .file: "file:"
        case let .site(site): site.text
        case let .other(address): address
        }
    }

    var cardText: String {
        switch self {
        case let .site(site): site.text
        case let .other(address): address.count > 120 ? String(address.prefix(120)) + "…" : address
        case .blank, .file: passKey
        }
    }
}

enum BrowserNavigationPass {
    @TaskLocal static var allowed: Set<String> = []
}

enum BrowserNavigationAnswer: Equatable, Sendable {
    case denied
    case once
    case site
    case task

    static let denyID = "deny"
    static let onceID = "allow-once"
    static let siteID = "allow-site-in-task"
    static let taskID = "allow-in-task"

    static func actions(site: String?, acts: Bool = false) -> [PermissionRequestAction] {
        var actions = [
            PermissionRequestAction(id: denyID, text: LocalizedText("Deny"), decision: .deny, kind: "reject_once"),
            PermissionRequestAction(id: onceID, text: LocalizedText("Allow once"), decision: .allow, kind: "allow_once")
        ]
        if acts {
            actions.append(PermissionRequestAction(id: taskID, text: LocalizedText("Allow for this task"),
                                                   decision: .allow, kind: "allow_session"))
        } else if let site {
            actions.append(PermissionRequestAction(id: siteID, text: LocalizedText("Allow %@ in this task", .verbatim(site)),
                                                   decision: .allow, kind: "allow_session"))
        }
        return actions
    }

    init(actionID: String?) {
        switch actionID {
        case Self.taskID?: self = .task
        case Self.siteID?: self = .site
        case Self.onceID?: self = .once
        default: self = .denied
        }
    }
}
