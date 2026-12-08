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

    func followPersonalAgents(defaults: UserDefaults = .yardlet, force: Bool = false) {
        let isOn = PersonalAgentNotificationPreference.isOn(in: defaults)
        let accountKey = PersonalAgentNotificationPreference.accountKey
        let state = [isOn ? "on" : "off", defaults.string(forKey: accountKey)]
        guard force || state != personalAgentPreferenceState else { return }
        personalAgentPreferenceState = state
        personalAgentReadings.keepsFiles = isOn
        guard isOn else {
            personalAgentWatch.stop()
            if !personalAgentCloudTasks.isEmpty { personalAgentCloudTasks = [] }
            if defaults.object(forKey: accountKey) != nil { defaults.removeObject(forKey: accountKey) }
            return
        }
        guard !usesVisualFixture, let accountID = state[1],
              let account = connections.choices(for: [.codex]).first(where: { $0.id == accountID }),
              let runtime = runtimeSelections.selectedURL(for: .codex) else {
            personalAgentWatch.stop()
            if !personalAgentCloudTasks.isEmpty { personalAgentCloudTasks = [] }
            return
        }
        let home = account.connection?.homePath ?? codexEnvironmentManager?.paths.nativeHomeURL.path()
            ?? CodexEnvironmentPaths.live().nativeHomeURL.path()
        let source = PersonalAgentWatch.Source(key: accountID + "|" + home + "|" + runtime.path(), accountChoiceID: accountID)
        let providers = personalAgentProviders(runtime: runtime, connection: account.connection)
        personalAgentWatch.follow(source, makeClient: { providers.makeRouter() })
    }

    func personalAgentProviders(runtime: URL, connection: ProviderConnection?) -> [PersonalAgentProvider] {
        [.dots(dotsReader(runtime: runtime, connection: connection))]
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
