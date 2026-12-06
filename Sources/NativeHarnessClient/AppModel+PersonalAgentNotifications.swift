import Foundation

/// Notifications for the dots the person last opened in Personal agents, while the setting is on
/// (`PersonalAgentNotificationPreference`). The app keeps one watch (`PersonalAgentWatch`) on that
/// account's dots; a window's own conversation keeps its own connection. A click shows the dot in
/// Personal agents (`personalAgentReveal`); nothing in the background switches a window's section.
extension AppModel {
    /// Follows the setting and the account it names from now on.
    func startPersonalAgentWatch(defaults: UserDefaults = .yardlet) {
        guard personalAgentPreferenceObserver == nil else { return }
        let watch = personalAgentWatch
        watch.isActive = { [weak self] in self?.applicationAttention?.isActive ?? false }
        watch.announce = { [weak self] in await self?.postPersonalAgentNotification($0) }
        // The dots' Codex tasks are listed in the sidebar once the watch has the dots.
        watch.agentsRead = { [weak self] agents in Task { await self?.refreshPersonalAgentCloudTasks(agents: agents) } }
        watch.withdraw = { [weak self] identity in
            self?.systemNotificationCenter.removeNotifications(identifiers: [false, true].map {
                PersonalAgentAnnouncement.identifier(roomID: identity.roomID, isRequest: $0)
            })
        }
        // Delivered on the writing thread and passed on without waiting, as the menu bar item's is.
        // `UserDefaults` is safe to use from any thread.
        nonisolated(unsafe) let watched = defaults
        personalAgentPreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followPersonalAgents(defaults: watched) }
        }
        followPersonalAgents(defaults: defaults, force: true)
    }

    /// A window read the dots of `accountChoiceID`: the watch follows that account while the setting
    /// is on, and none when the account has no dots. A watch whose login had ended starts again.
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

    /// Starts, moves or ends the watch as the setting, the account, its home and the runtime say. Only
    /// a change of the setting or the account is looked at further unless `force`.
    func followPersonalAgents(defaults: UserDefaults = .yardlet, force: Bool = false) {
        let isOn = PersonalAgentNotificationPreference.isOn(in: defaults)
        let accountKey = PersonalAgentNotificationPreference.accountKey
        let state = [isOn ? "on" : "off", defaults.string(forKey: accountKey)]
        guard force || state != personalAgentPreferenceState else { return }
        personalAgentPreferenceState = state
        // The dots are kept in the user's Caches for the next launch only while the setting is on.
        personalAgentReadings.keepsFiles = isOn
        guard isOn else {
            // Turned off, nothing of it stays: the connection, the unread marks, the account it followed
            // and what was kept of the dots.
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
        personalAgentWatch.follow(source, makeClient: dotsReader(runtime: runtime, connection: account.connection))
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

    /// Posts a dot's message: its name, and its words on one line, or what its request asks.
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

    /// A dot's notification was clicked: Yardlet comes forward and a window shows that dot.
    func revealPersonalAgent(_ reveal: PersonalAgentReveal) {
        applicationAttention?.bringForward()
        personalAgentReveal = reveal
    }
}
