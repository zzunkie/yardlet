import Foundation
import YardletRemote

@MainActor
enum ConnectorSettingsProjection {
    enum Entry: Equatable {
        case token
        case client
    }

    enum SignIn: Equatable {
        case setUp
        case enter(Entry)
        case reconnect
        case connect
    }

    enum MenuItem: Equatable {
        case reloadTools
        case reconnect
        case disconnect
        case accounts(String)
        case mailSignature(accountID: UUID, address: String)
        case privacySettings(MacDataKind)
        case useToken
        case useClient
        case addMicrosoftAccount(enabled: Bool)
        case setupPage(URL)
        case remove

        var title: String {
            switch self {
            case .reloadTools: L10n.string("Reload tools")
            case .reconnect: L10n.string("Reconnect")
            case .disconnect: L10n.string("Disconnect")
            case let .accounts(title): title
            case .mailSignature: L10n.string("Mail signature…")
            case .privacySettings: L10n.string("Open Privacy & Security…")
            case .useToken: L10n.string("Connect with an access token…")
            case .useClient: L10n.string("Use an OAuth client of your own…")
            case .addMicrosoftAccount: L10n.string("Add another Microsoft account")
            case .setupPage: L10n.string("Open the service's setup page")
            case .remove: L10n.string("Remove…")
            }
        }
    }

    static func detail(_ record: ConnectorRecord, in center: ConnectorCenter) -> String? {
        var parts: [String] = []
        switch record.localService {
        case let service? where service.accountProvider != nil:
            parts.append(record.account ?? L10n.string("Not signed in yet"))
        case .appStoreConnect?:
            parts.append(L10n.format("Key %@", record.account ?? ""))
        case .imapMail?:
            parts.append([record.account, record.mailServer?.imapHost].compactMap { $0 }.joined(separator: " · "))
        case .xcode?:
            parts.append(L10n.format("%@ · while it's open with a project", center.xcodeDescription ?? "Xcode"))
        case .some:
            parts.append(L10n.string("On this Mac"))
        case nil:
            if let program = record.program {
                parts.append(HostWords.runsProgram(program.summary))
            } else if record.preset == nil {
                parts.append(record.serverURL.host() ?? record.serverURL.absoluteString)
            }
        }
        if case let .connected(tools) = ConnectorSettingsState.make(record, in: center) {
            parts.append(L10n.counted(tools, "%lld tool", "%lld tools"))
        }
        if record.usesRegisteredClient { parts.append(L10n.string("Your OAuth client")) }
        switch needsEntryFirst(record, in: center) {
        case .client?: parts.append(L10n.string("Needs an OAuth app of your own"))
        case .token?: parts.append(record.preset?.tokenQueryParameter == nil ? L10n.string("Personal access token")
                                   : L10n.string("API key"))
        case nil: break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func needsEntryFirst(_ record: ConnectorRecord, in center: ConnectorCenter) -> Entry? {
        guard record.status != .connected, record.needsSetupBeforeConnecting, !center.signsInOnGitHub(record) else { return nil }
        return record.preset?.needsRegisteredClient == true ? .client : .token
    }

    static func actionTitle(_ record: ConnectorRecord, in center: ConnectorCenter) -> String {
        if needsEntryFirst(record, in: center) != nil || needsSetUp(record, in: center) { return L10n.string("Set up…") }
        if case .error = ConnectorSettingsState.make(record, in: center) { return L10n.string("Try again") }
        return record.status == .signInRequired ? L10n.string("Reconnect") : L10n.string("Connect")
    }

    static func signIn(_ record: ConnectorRecord, in center: ConnectorCenter) -> SignIn {
        if needsSetUp(record, in: center), record.preset != nil { return .setUp }
        if let first = needsEntryFirst(record, in: center) { return .enter(first) }
        if record.status == .signInRequired { return record.authorization == .token ? .enter(.token) : .reconnect }
        return .connect
    }

    static func menu(_ record: ConnectorRecord, in center: ConnectorCenter) -> [MenuItem] {
        var items: [MenuItem] = []
        if record.status == .connected {
            if record.localService == nil || record.localService == .xcode { items.append(.reloadTools) }
            if record.authorization == .oauth {
                items.append(.reconnect)
                if record.localService == nil { items.append(.disconnect) }
            }
            if record.program != nil { items.append(.disconnect) }
        }
        if record.isGoogle, record.preset != nil { items.append(.accounts(L10n.string("Google accounts and services…"))) }
        if record.localService?.isMicrosoft == true, record.preset != nil {
            items.append(.accounts(L10n.string("Microsoft accounts and services…")))
        }
        if record.localService == .appStoreConnect, record.preset != nil {
            items.append(.accounts(L10n.string("App Store Connect keys…")))
        }
        if record.localService == .imapMail, record.preset != nil { items.append(.accounts(L10n.string("Mail accounts…"))) }
        if NewDesign.isOn, let signatureTarget = mailSignatureAccount(for: record) {
            items.append(.mailSignature(accountID: signatureTarget.id, address: signatureTarget.address))
        }
        if let kind = record.localService.flatMap(MacDataToolRunner.kind(of:)) {
            items.append(.privacySettings(kind))
        }
        if acceptsToken(record) { items.append(.useToken) }
        if acceptsClient(record) { items.append(.useClient) }
        if record.localService?.isMicrosoft == true { items.append(.addMicrosoftAccount(enabled: center.canSignInWithMicrosoft)) }
        if let setup = record.preset?.setupURL { items.append(.setupPage(setup)) }
        items.append(.remove)
        return items
    }

    static func remoteActions(_ record: ConnectorRecord, in center: ConnectorCenter) -> [RemoteConnectorAction] {
        menu(record, in: center).compactMap { item in
            switch item {
            case .disconnect: .disconnect
            case .remove: .remove
            default: nil
            }
        }
    }

    static func remoteMenu(_ record: ConnectorRecord, in center: ConnectorCenter, canReconnect: Bool) -> [MenuItem] {
        let offered = center.remoteConnectorActions[record.id] ?? []
        return menu(record, in: center).filter { item in
            switch item {
            case .reconnect: canReconnect && signsInRemotely(record)
            case .disconnect: offered.contains(.disconnect)
            case .remove: offered.contains(.remove)
            default: false
            }
        }
    }

    static func mailSignatureAccount(for record: ConnectorRecord) -> (id: UUID, address: String)? {
        guard let address = record.account, let service = record.localService else { return nil }
        switch service {
        case .gmail where record.googleMailboxSignIn == true:
            return (record.credentialID, address)
        case .outlookMail where record.status == .connected:
            return (record.credentialID, address)
        case .imapMail where record.status == .connected:
            return (record.id, address)
        default:
            return nil
        }
    }

    static func signsInRemotely(_ record: ConnectorRecord) -> Bool {
        record.program == nil && (record.localService == nil || record.localService?.accountProvider != nil)
    }

    static func removalMessage(_ record: ConnectorRecord, in center: ConnectorCenter) -> String {
        center.removalKeepsSignIn(record.id)
            ? L10n.string("Tasks stop using it. The account stays signed in for its other services.")
            : L10n.string("Tasks stop using it, and the sign-in and settings Yardlet saved for it are deleted.")
    }

    static func showsSwitch(_ record: ConnectorRecord, in center: ConnectorCenter) -> Bool {
        record.status == .connected || !center.isOn(record.id)
    }

    private static func needsSetUp(_ record: ConnectorRecord, in center: ConnectorCenter) -> Bool {
        center.needsAccountApp(for: record)
            || record.localService.map { [.appStoreConnect, .imapMail].contains($0) } == true && record.status == .signInRequired
    }

    private static func acceptsToken(_ record: ConnectorRecord) -> Bool {
        guard let preset = record.preset else { return record.authorization != .none }
        return preset.usesToken
    }

    private static func acceptsClient(_ record: ConnectorRecord) -> Bool {
        guard let preset = record.preset else { return record.authorization != .none && record.authorization != .token }
        return preset.needsRegisteredClient || preset.acceptsRegisteredClient
    }

    static func isAdded(_ preset: ConnectorPreset, in center: ConnectorCenter) -> Bool {
        guard ![.googleAccount, .microsoftAccount, .appStoreConnectKey, .mailPassword].contains(preset.signIn) else { return false }
        if let service = preset.localService { return center.connectors.contains { $0.localService == service } }
        let address = MCPServerAddress.canonical(preset.serverURL)
        return center.connectors.contains { MCPServerAddress.canonical($0.serverURL) == address }
    }

    static func addSummary(_ preset: ConnectorPreset, in center: ConnectorCenter) -> String? {
        if preset.signIn == .googleAccount, !center.googleAccounts.isEmpty {
            return L10n.counted(center.googleAccounts.count, "%lld Google account", "%lld Google accounts")
        }
        if preset.signIn == .microsoftAccount, !center.microsoftAccounts.isEmpty {
            return L10n.counted(center.microsoftAccounts.count, "%lld Microsoft account", "%lld Microsoft accounts")
        }
        let keys = center.connectors.filter { $0.localService == .appStoreConnect }.count
        if preset.signIn == .appStoreConnectKey, keys > 0 { return L10n.counted(keys, "%lld key", "%lld keys") }
        let mail = center.connectors.filter { $0.localService == .imapMail }.count
        if preset.signIn == .mailPassword, mail > 0 { return L10n.counted(mail, "%lld mail account", "%lld mail accounts") }
        return ConnectorSetupGuide.summary(preset, gitHubSignIn: center.canSignInToGitHub)
    }

    nonisolated static func serverURL(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host() ?? "")),
              url.host() != nil
        else { return nil }
        return url
    }
}
