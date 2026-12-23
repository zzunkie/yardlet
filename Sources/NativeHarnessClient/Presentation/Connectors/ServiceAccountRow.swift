import Foundation

extension ConnectorAccountProvider {
    var accountWord: String {
        switch self {
        case .google: L10n.string("Google account")
        case .microsoft: L10n.string("Microsoft account")
        }
    }

    var removalWord: String {
        switch self {
        case .google: L10n.string("Remove this Google account…")
        case .microsoft: L10n.string("Remove this Microsoft account…")
        }
    }
}

struct ServiceAccountRow: Identifiable, Equatable {
    struct Chip: Identifiable, Equatable {
        let service: LocalConnectorService
        let isOn: Bool
        let state: ConnectorSettingsState?
        let isAvailable: Bool

        var id: LocalConnectorService { service }
        var canPress: Bool { isOn || isAvailable }
        var note: String { isOn ? state?.chipWord ?? "" : "" }
        var value: String { isOn ? state?.word ?? L10n.string("On") : L10n.string("Off") }

        var help: String {
            if isOn { return L10n.format("Turn %@ off for this account", service.name) }
            return isAvailable ? L10n.format("Turn %@ on for this account", service.name)
                : L10n.string("Connects only with a Google OAuth app of your own")
        }
    }

    enum Action: Equatable {
        case connect
        case reconnect

        var title: String {
            switch self {
            case .connect: L10n.string("Connect")
            case .reconnect: L10n.string("Reconnect")
            }
        }
    }

    let account: ConnectorCenter.ServiceAccount
    let enabled: [ConnectorRecord]
    let chips: [Chip]
    let busyWord: String?
    let action: Action?
    let reasons: [String]
    let notes: [String]
    let hasClient: Bool
    let canSignIn: Bool

    var id: UUID { account.id }
    var title: String { account.address ?? L10n.string("Not signed in yet") }
    var name: String { account.address ?? account.provider.accountWord }
    var needsClient: Bool { account.provider == .google && !hasClient }
    var canReconnect: Bool { !enabled.isEmpty && !needsClient }

    @MainActor
    init(_ account: ConnectorCenter.ServiceAccount, in center: ConnectorCenter) {
        let provider = account.provider
        let enabled = account.services.filter { $0.localService.map(account.enabled.contains) == true }
        let states = enabled.map { ConnectorSettingsState.make($0, in: center) }
        let reasons = Set(states.compactMap { state -> String? in
            if case let .error(reason) = state { return reason }
            return nil
        })
        let hasClient = center.googleAppClientID != nil || account.services.contains { $0.googleOAuthClientID != nil }
        let canSignIn = center.canSignIn(with: provider)
        let offered = center.signInServices(provider)
        self.account = account
        self.enabled = enabled
        self.hasClient = hasClient
        self.canSignIn = canSignIn
        self.reasons = reasons.sorted()
        notes = Set(account.services.compactMap { ConnectorSettingsState.note($0, in: center) }).sorted()
        if states.contains(.waitingForBrowser) {
            busyWord = L10n.string("Sign in in your browser")
        } else {
            busyWord = states.contains(.connecting) ? L10n.string("Connecting…") : nil
        }
        if account.address == nil {
            action = .connect
        } else {
            action = !reasons.isEmpty || enabled.contains { $0.status == .signInRequired } ? .reconnect : nil
        }
        chips = provider.services.map { service in
            Chip(service: service, isOn: account.enabled.contains(service),
                 state: account.record(service).map { ConnectorSettingsState.make($0, in: center) },
                 isAvailable: provider == .google ? hasClient : canSignIn && offered.contains(service))
        }
    }
}
