import Foundation

extension AppModel {
    func menuBarMenu(now: Date = Date()) -> MenuBarMenu {
        var menu = MenuBarMenuProjection.menu(
            sessions: sidebarSessions,
            pinnedIDs: pinnedSidebarSessionIDs,
            details: taskAttentionDetails,
            shellBusy: shellBusySessionIDs,
            place: taskPlaceNames(),
            remoteHosts: remoteMenuBarHostTasks(),
            usage: connections.usageLines(now: now)
        )
        menu.usageToday = tokenUsage.todayLine
        menu.keepsScreenAwake = keepsScreenAwake
        menu.screenAwakePausedForBattery = screenAwakePausedForBattery
        menu.keepsAwakeWithLidClosed = keepsAwakeWithLidClosed
        menu.lidAwakePause = lidAwakePause
        return menu
    }

    func openTaskFromMenuBar(_ sessionID: UUID) async {
        await handleNotificationResponse(SystemNotificationResponse(
            target: SystemNotificationTarget(sessionID: sessionID), action: .open))
    }

    func openRemoteTaskFromMenuBar(_ remote: RemoteTaskReveal) async {
        await handleNotificationResponse(SystemNotificationResponse(
            target: SystemNotificationTarget(remoteTask: remote), action: .open))
    }

    func checkUsageAccounts(policy: AccountCheckPolicy = .ifStale) async {
        await connections.checkUsageAccounts(runtimeSelections: runtimeSelections, policy: policy)
    }

    func showNewTaskFromMenuBar() {
        applicationAttention?.bringForward()
        revealNewTask()
    }

    func bringForwardFromMenuBar() {
        applicationAttention?.bringForward()
    }

    var pinnedSidebarSessionIDs: Set<UUID> {
        sidebarLists.pinnedSessionIDs
    }

    var sidebarLists: SidebarProjection.Layout {
        let groups = projects.visibleGroups(sessions: store.listedSessions)
        return SidebarProjection.layout(
            visibleGroups: groups, allGroups: groups, chats: projects.chats(sessions: store.listedSessions),
            splits: splits.splits, isFiltering: false, archivedParents: store.archivedParentIDs)
    }

    func taskPlaceNames() -> (SessionRecord) -> String {
        let groups = projects.visibleGroups(sessions: store.sessions)
        let chatIDs = Set(projects.chats(sessions: store.sessions).map(\.id))
        let names = Dictionary(
            groups.flatMap { group in group.sessions.map { ($0.id, group.displayName) } },
            uniquingKeysWith: { first, _ in first })
        return { session in
            chatIDs.contains(session.id)
                ? L10n.string("Chats")
                : names[session.id] ?? session.workspaceURL.lastPathComponent
        }
    }
}

extension ProviderConnectionStore {
    func menuBarUsageChoices(for harnesses: [HarnessKind]) -> [AccountChoice] {
        choices(for: harnesses)
    }

    func usageLines(now: Date = Date()) -> [MenuBarMenu.UsageAccount] {
        MenuBarMenuProjection.usage(choices: menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)),
            status: readingStatus(for:), isChecking: isChecking(_:), now: now)
    }

    func checkUsageAccounts(runtimeSelections: RuntimeSelectionStore, policy: AccountCheckPolicy = .ifStale) async {
        let shown = menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)).filter { !$0.quotas.isEmpty }
        let saved = shown.compactMap(\.connection)
        guard !shown.isEmpty else { return }
        await check(defaultsOf: shown.filter { $0.connection == nil }.map(\.harness),
            savedOf: Array(Set(saved.map(\.harness))), connectionIDs: Set(saved.map(\.id)), policy: policy,
            runtimeSelections: runtimeSelections)
    }
}
