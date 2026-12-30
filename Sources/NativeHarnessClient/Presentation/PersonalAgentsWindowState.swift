import Foundation
import Observation

@MainActor @Observable
final class PersonalAgentsWindowState {
    static let shownKey = "Yardlet.sidebar.personalAgentsShown"

    let center: PersonalAgentCenter
    var accountID = AccountChoice.nativeID(for: .codex)
    var isExpanded: Bool {
        didSet { if isExpanded != oldValue { defaults.set(isExpanded, forKey: Self.shownKey) } }
    }
    var showsDetails = false
    var joinsBots = false
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let ownSplits: SplitStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let providers: [PersonalAgentProvider]?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectID: UUID?

    init(model: AppModel, center: PersonalAgentCenter, providers: [PersonalAgentProvider]? = nil,
         splits: SplitStore? = nil, defaults: UserDefaults = .yardlet) {
        self.model = model
        ownSplits = splits
        self.center = center
        self.providers = providers
        self.defaults = defaults
        isExpanded = Self.isInitiallyExpanded(defaults: defaults)
        center.onReconnect = { [weak self] in self?.reconnect() }
    }

    static func isInitiallyExpanded(defaults: UserDefaults = .yardlet) -> Bool {
        if let shown = defaults.object(forKey: shownKey) as? Bool { return shown }
        return defaults.string(forKey: PersonalAgentNotificationPreference.accountKey) != nil
    }

    private var splits: SplitStore { ownSplits ?? model.splits }
    var accounts: [AccountChoice] { model.connections.choices(for: [.codex]) }
    var accountTitle: String? { accounts.first { $0.id == accountID }?.title }

    var isWanted: Bool {
        isExpanded || (joinsBots && hasUsedAgents) || splits.tabs.contains { $0.personalAgent != nil }
            || splits.splits.contains { $0.agent != nil }
    }

    private var hasUsedAgents: Bool {
        providers != nil || defaults.object(forKey: Self.shownKey) != nil
            || defaults.string(forKey: PersonalAgentNotificationPreference.accountKey) != nil
            || model.runtimeSelections.knownURL(for: .hermes) != nil
    }

    var loadKey: String {
        guard isWanted else { return "tasks" }
        return draftKey + "|" + (model.runtimeSelections.knownURL(for: .codex)?.path() ?? "")
            + "|" + (model.runtimeSelections.knownURL(for: .hermes)?.path() ?? "")
    }

    private var draftKey: String {
        let home = accounts.first { $0.id == accountID }?.connection?.homePath
            ?? model.codexEnvironmentManager?.paths.nativeHomeURL.path()
            ?? CodexEnvironmentPaths.live().nativeHomeURL.path()
        return accountID + "|" + home
    }

    var names: [PersonalAgentIdentity: String] {
        Dictionary(center.agents.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    func name(of identity: PersonalAgentIdentity) -> String {
        center.agents.first { $0.id == identity }?.name ?? L10n.string("Personal agent")
    }

    func follow(_ watch: PersonalAgentWatch) {
        center.watch = watch
        if let followed = watch.source?.accountChoiceID { choose(account: followed) }
    }

    func choose(account id: String) {
        if accounts.contains(where: { $0.id == id }) { accountID = id }
    }

    func show(_ identity: PersonalAgentIdentity) async {
        if center.selectedID == identity {
            center.refreshOnReveal()
            return
        }
        await center.reveal(identity)
    }

    func load() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectID = nil
        if isWanted { await connect() } else { await center.disconnect() }
    }

    func connect() async {
        guard isWanted, !Task.isCancelled else { return }
        if let providers {
            await center.connect(sourceKey: loadKey, providers: providers)
            if let shown = splits.shownPersonalAgent, !Task.isCancelled, center.selectedID != shown {
                await center.reveal(shown)
            }
            return
        }
        let codex = model.runtimeSelections.selectedURL(for: .codex)
        let account = codex == nil ? nil : accounts.first { $0.id == accountID }
        if codex != nil, account == nil, let first = accounts.first {
            accountID = first.id
            return
        }
        let key = loadKey, draftKey = draftKey
        let providers = await model.personalAgentProviders(runtime: account == nil ? nil : codex,
                                                           connection: account?.connection)
        guard !Task.isCancelled, key == loadKey else { return }
        guard !providers.isEmpty else {
            await center.disconnect()
            guard !Task.isCancelled else { return }
            center.showUnavailable(.runtimeUnavailable)
            return
        }
        await center.connect(sourceKey: key, draftSourceKey: draftKey, providers: providers)
        guard !Task.isCancelled, center.sourceKey == key, center.hasLoaded, center.failure == nil else { return }
        model.notePersonalAgentsRead(accountChoiceID: account?.id ?? AppModel.hermesOnlyPersonalAgents,
                                     hasAgents: !center.agents.isEmpty)
        if let shown = splits.shownPersonalAgent, center.selectedID != shown {
            await center.reveal(shown)
        }
    }

    func reconnect() {
        guard reconnectTask == nil else { return }
        if center.failure == .accountChanged { center.forgetReadings() }
        let id = UUID()
        reconnectID = id
        reconnectTask = Task { [weak self] in
            await self?.connect()
            guard let self, self.reconnectID == id else { return }
            self.reconnectTask = nil
            self.reconnectID = nil
        }
    }
}
