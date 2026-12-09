import Foundation

extension AppModel {
    func startPersonalAgentWatch(defaults: UserDefaults = .yardlet) {
        guard personalAgentPreferenceObserver == nil else { return }
        let watch = personalAgentWatch
        watch.isActive = { [weak self] in self?.applicationAttention?.isActive ?? false }
        watch.announce = { [weak self] in await self?.postPersonalAgentNotification($0) }
        watch.agentsRead = { [weak self] agents in Task { await self?.refreshPersonalAgentCloudTasks(agents: agents) } }
        watch.withdraw = { [weak self] identity in
            self?.systemNotificationCenter.removeNotifications(identifiers: [false, true].map {
                PersonalAgentAnnouncement.identifier(room: identity, isRequest: $0)
            })
        }
        nonisolated(unsafe) let watched = defaults
        personalAgentPreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followPersonalAgents(defaults: watched) }
        }
        followPersonalAgents(defaults: defaults, force: true)
    }

    func notePersonalAgentsRead(accountChoiceID: String, hasAgents: Bool, defaults: UserDefaults = .yardlet) {
        guard PersonalAgentNotificationPreference.isOn(in: defaults) else { return }
        let key = PersonalAgentNotificationPreference.accountKey
        if hasAgents {
            if defaults.string(forKey: key) != accountChoiceID { defaults.set(accountChoiceID, forKey: key) }
        } else if defaults.string(forKey: key) == accountChoiceID {
            defaults.removeObject(forKey: key)
        }
        followPersonalAgents(defaults: defaults, force: true)
        if hasAgents { personalAgentWatch.restart() }
    }

    static let hermesOnlyPersonalAgents = "hermes"

    func followPersonalAgents(defaults: UserDefaults = .yardlet, force: Bool = false) {
        let isOn = PersonalAgentNotificationPreference.isOn(in: defaults)
        let accountKey = PersonalAgentNotificationPreference.accountKey
        let hermes = runtimeSelections.selectedURL(for: .hermes)
        let state = [isOn ? "on" : "off", defaults.string(forKey: accountKey), hermes?.path()]
        guard force || state != personalAgentPreferenceState else { return }
        personalAgentPreferenceState = state
        personalAgentWatch.preparing?.cancel()
        personalAgentWatch.preparing = nil
        personalAgentReadings.keepsFiles = isOn
        guard isOn else {
            personalAgentWatch.stop()
            if !personalAgentCloudTasks.isEmpty { personalAgentCloudTasks = [] }
            if defaults.object(forKey: accountKey) != nil { defaults.removeObject(forKey: accountKey) }
            return
        }
        let account = state[1].flatMap { id in connections.choices(for: [.codex]).first { $0.id == id } }
        let runtime = account == nil ? nil : runtimeSelections.selectedURL(for: .codex)
        guard !usesVisualFixture, let accountID = state[1],
              runtime != nil || (accountID == Self.hermesOnlyPersonalAgents && hermes != nil) else {
            personalAgentWatch.stop()
            if !personalAgentCloudTasks.isEmpty { personalAgentCloudTasks = [] }
            return
        }
        let home = runtime == nil ? "" : account?.connection?.homePath ?? codexEnvironmentManager?.paths.nativeHomeURL.path()
            ?? CodexEnvironmentPaths.live().nativeHomeURL.path()
        let connection = account?.connection
        personalAgentWatch.preparing = Task {
            let providers = await personalAgentProviders(runtime: runtime, connection: connection, hermes: hermes)
            guard !Task.isCancelled, personalAgentPreferenceState == state else { return }
            personalAgentWatch.preparing = nil
            guard !providers.isEmpty else { return personalAgentWatch.stop() }
            let key = [accountID, home, runtime?.path() ?? "", hermes?.path() ?? ""].joined(separator: "|")
                + "|" + providers.map(\.id.rawValue).joined(separator: ",")
            personalAgentWatch.follow(PersonalAgentWatch.Source(key: key, accountChoiceID: accountID),
                                      makeClient: { providers.makeRouter() })
        }
    }

    func personalAgentProviders(runtime: URL?, connection: ProviderConnection?) async -> [PersonalAgentProvider] {
        await personalAgentProviders(runtime: runtime, connection: connection,
                                     hermes: runtimeSelections.selectedURL(for: .hermes))
    }

    func personalAgentProviders(runtime: URL?, connection: ProviderConnection?, hermes: URL?) async -> [PersonalAgentProvider] {
        var providers: [PersonalAgentProvider] = runtime.map { [.dots(dotsReader(runtime: $0, connection: connection))] } ?? []
        if let hermes, await HermesGatewaySupport.shared.supportsAttach(hermes) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            providers.append(.hermes {
                HermesPersonalAgentService(attacher: HermesGatewayCLIAttach(executable: hermes), clientVersion: version)
            })
        }
        return providers
    }

    func dotsReader(runtime: URL, connection: ProviderConnection?) -> () -> any PersonalAgentClient {
        let manager = codexEnvironmentManager
        let store = connections
        let selections = runtimeSelections
        return {
            DotsService(executable: runtime, environmentManager: manager, connection: connection,
                mayReadLogin: { @MainActor refreshing in
                    guard let connection else { return true }
                    await store.inspectRegistrations(for: .codex, runtimeSelections: selections, useRecent: !refreshing)
                    return store.connections.contains { $0.id == connection.id && $0.homePath == connection.homePath }
                        && store.duplicateOwners[connection.id] == nil && !store.heldAccountReads.contains(connection.id)
                })
        }
    }

    func postPersonalAgentNotification(_ announcement: PersonalAgentAnnouncement) async {
        guard (await systemNotificationCenter.authorization()).isDeliverable else { return }
        let body: String
        if announcement.isRequest {
            body = announcement.preview.isEmpty ? L10n.string("Needs your input.")
                : L10n.format("Needs your input: %@", announcement.preview)
        } else {
            body = announcement.preview
        }
        await systemNotificationCenter.post(SystemNotification(
            title: announcement.agent.name, body: body, identifier: announcement.identifier,
            target: SystemNotificationTarget(personalAgent: PersonalAgentReveal(
                agent: announcement.agent.id, accountChoiceID: announcement.accountChoiceID))))
    }

    func revealPersonalAgent(_ reveal: PersonalAgentReveal) {
        applicationAttention?.bringForward()
        personalAgentReveal = reveal
    }
}
