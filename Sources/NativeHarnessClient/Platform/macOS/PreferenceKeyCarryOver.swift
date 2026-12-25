import Foundation

@MainActor
enum PreferenceKeyCarryOver {
    static let earlierKeys: KeyValuePairs<String, String> = [
        "Yardlet.appearance": YardletPreferenceKeys.appearance,
        "Yardlet.interfaceSize": YardletPreferenceKeys.interfaceSize,
        "Yardlet.sidebar.grouping": SidebarGrouping.defaultsKey,
        "Yardlet.terminalLocation": TerminalLocation.key,
        "Yardlet.codexFollowUpMode": FollowUpMode.preferenceKey,
        "Yardlet.nextMessageSuggestions": NextMessageSuggestionPreference.key,
        "Yardlet.showsTaskServers": TaskServersPreference.key,
        "Yardlet.pullRequestAutoFix.prompt": PullRequestAutoFixPrompt.preferenceKey,
        "Yardlet.terminalSharing": TerminalSharingPreference.key,
        "Yardlet.browser.pageSuggestions": BrowserPageSuggestionPreference.key,
        "Yardlet.browser.searchSuggestions": SearchSuggestionPreference.key,
        "Yardlet.agentBrowserTools": AgentToolPreference.browserToolsKey,
        "Yardlet.memorySaver": MemorySaverPreference.key,
        "Yardlet.memorySaverLevel": MemorySaverPreference.levelKey,
        "Yardlet.personalAgentNotifications": PersonalAgentNotificationPreference.key,
        "Yardlet.mailbox": MailboxPreference.key,
        "Yardlet.mailNotifications": MailboxPreference.notificationsKey,
        "Yardlet.showInMenuBar": MenuBarPreference.key,
        "Yardlet.continueWorkAfterRestart": RestartResumePreference.key,
        "Yardlet.keepScreenAwakeWhileWorking": KeepScreenAwakePreference.key,
        "Yardlet.keepWorkingWithLidClosed": LidClosedWorkPreference.key,
        "Yardlet.continueAtUsageLimit": UsageLimitAutoContinuePreference.key,
        "Yardlet.movesTasksToAccountsWithRoom": AccountMovePreference.key,
        "Yardlet.tokenUsage": TokenUsagePreference.key,
        "Yardlet.claudeAIConnectors": ClaudeAIConnectorPreference.key,
        "Yardlet.connectorImportDismissed": ConnectorSettingsView.importDismissedKey,
        "Yardlet.connectorSetup.opened": ConnectorSetupProgress.key,
    ]

    static let retiredKeys = [
        "YardletDeskPreview", SimulatorApprovals.retiredKey,
        "Yardlet.browser.cookieStorage", "YardletBrowserCookieStorage",
        "YardletConversationRowList", "Yardlet.debug.blankViewportLog",
    ]

    static func run(in defaults: UserDefaults = .yardlet) {
        for (earlier, key) in earlierKeys {
            guard let value = defaults.object(forKey: earlier) else { continue }
            if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            defaults.removeObject(forKey: earlier)
        }
        for key in retiredKeys { defaults.removeObject(forKey: key) }
    }
}
