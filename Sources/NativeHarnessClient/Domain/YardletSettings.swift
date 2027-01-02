import Foundation

enum SettingsSection: String, CaseIterable, Identifiable {
    case yardletAccount
    case general
    case appearance
    case keyboardShortcuts
    case notifications
    case instructions
    case connectors
    case browser
    case vault
    case remote
    case accounts
    case usage
    case harnesses
    case cliUpdates

    enum Group: CaseIterable {
        case personal
        case integrations
        case harnesses

        var title: String {
            switch self {
            case .personal: L10n.string("Personal")
            case .integrations: L10n.string("Integrations")
            case .harnesses: L10n.string("Harnesses")
            }
        }
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .yardletAccount: L10n.string("Yardlet Account")
        case .general: L10n.string("General")
        case .appearance: L10n.string("Appearance")
        case .keyboardShortcuts: L10n.string("Keyboard shortcuts")
        case .notifications: L10n.string("Notifications")
        case .instructions: L10n.string("Yardlet Instructions")
        case .accounts: L10n.string("Harness Accounts")
        case .usage: L10n.string("Usage")
        case .harnesses: L10n.string("Harnesses")
        case .connectors: L10n.string("Connectors")
        case .browser: L10n.string("Browser")
        case .vault: L10n.string("Passwords")
        case .remote: L10n.string("Remote")
        case .cliUpdates: L10n.string("CLI Updates")
        }
    }

    var systemName: String {
        switch self {
        case .yardletAccount: "person.crop.circle"
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .keyboardShortcuts: "keyboard"
        case .notifications: "bell"
        case .instructions: "text.quote"
        case .accounts: "person.2"
        case .usage: "chart.bar.xaxis"
        case .harnesses: "square.stack.3d.up"
        case .connectors: "powerplug"
        case .browser: "globe"
        case .vault: "key"
        case .remote: "iphone.radiowaves.left.and.right"
        case .cliUpdates: "arrow.triangle.2.circlepath"
        }
    }

    var group: Group? {
        switch self {
        case .yardletAccount: nil
        case .general, .appearance, .keyboardShortcuts, .notifications, .instructions: .personal
        case .connectors, .browser, .vault, .remote: .integrations
        case .harnesses, .accounts, .usage, .cliUpdates: .harnesses
        }
    }

    var keywords: String? {
        switch self {
        case .yardletAccount: "sign in, log in, sign out, Yardlet server, find this Mac"
        case .general: nil
        case .appearance: "theme, dark mode, light mode, color, font, text size, zoom"
        case .keyboardShortcuts: "shortcut, hotkey, keybinding, key"
        case .notifications: "alert, banner, sound, notify"
        case .instructions: "custom instructions, AGENTS.md, CLAUDE.md, rules, prompt"
        case .connectors: "MCP, integration, app, service, Gmail, Google, Slack, Notion, Linear, GitHub"
        case .browser: "web, cookies, site, tab, Chrome"
        case .vault: "password manager, sign-in, login, credential, passkey, two-factor, 2FA, OTP, autofill"
        case .remote: "phone, mobile, iPhone, Android, pair, QR code, another computer, remote control"
        case .accounts: "Claude account, ChatGPT account, sign in, log in, add account, switch account, limit, plan"
        case .usage: "token, cost, limit, spending, quota, statistics"
        case .harnesses: "Claude Code, Codex, Antigravity, OpenCode, CLI, runtime, install, agent"
        case .cliUpdates: "update, upgrade, version"
        }
    }

    var isConnectionSection: Bool { self == .accounts || self == .harnesses }

    static func available(hasAccounts: Bool, hasConnectors: Bool, hasVault: Bool = false, hasRemote: Bool = false,
                          hasYardletAccount: Bool = false, hasCLIUpdates: Bool = false, hasInstructions: Bool = false,
                          hasUsage: Bool = false) -> [SettingsSection] {
        allCases.filter { section in
            switch section {
#if !os(macOS)
            case .keyboardShortcuts: false
#endif
            case .yardletAccount: hasYardletAccount
            case .accounts, .harnesses: hasAccounts
            case .usage: hasUsage
            case .connectors: hasConnectors
            case .vault: hasVault
            case .remote: hasRemote
            case .cliUpdates: hasCLIUpdates
            case .instructions: hasInstructions
            default: true
            }
        }
    }

    static func initial(_ rawValue: String?, available: [SettingsSection]) -> SettingsSection {
        guard let rawValue, let section = SettingsSection(rawValue: rawValue), available.contains(section) else {
            return .general
        }
        return section
    }
}

enum GeneralSettingsGroup: CaseIterable {
    case app
    case tasks
    case terminal

    var title: String {
        switch self {
        case .app: L10n.string("App")
        case .tasks: L10n.string("Tasks")
        case .terminal: L10n.string("Terminal")
        }
    }
}

struct YardletSettingSwitch {
    var get: @MainActor () -> Bool
    var set: @MainActor (Bool) -> Void
}

@MainActor
struct YardletSettingsContext {
    var defaults: UserDefaults = .yardlet
    var vault: VaultCenter?
    var remote: RemoteControlService?
    var cliUpdates: CLIUpdateCenter?
    var instructions: YardletInstructionsStore?
    var evaluation: RoutingEvaluationStore?
    var connections: ProviderConnectionStore?
    var hasConnectors = false
    var mailAccountIDs: [UUID] = []
    var hasUsage = false
    var lidHelper: LidSleepHelper?
    var updateChecks: YardletSettingSwitch?
    var launchAtLogin: LaunchAtLogin?
}

@MainActor
struct YardletSetting: Identifiable {
    static let on = "on"
    static let off = "off"

    struct Choice: Equatable {
        let value: String
        let title: String
        var detail: String?
    }

    enum Values {
        case onOff
        case choices([Choice])
        case color
    }

    enum Storage {
        case flag(key: String, defaultValue: Bool)
        case choice(key: String, defaultValue: String)
        case app(read: @MainActor (YardletSettingsContext) -> String?,
                 write: @MainActor (YardletSettingsContext, String) async -> String?)
    }

    let id: String
    let section: SettingsSection
    var generalGroup: GeneralSettingsGroup?
    var symbol = ""
    let title: String
    var detail: String?
    var note: String?
    var hint: String?
    var keysHint: (@Sendable (SendShortcut) -> String)?
    var controlLabel: String?
    let values: Values
    let storage: Storage
    var asksEveryTime = false
    var shownWhileOn: String?
    var offered: (@MainActor (YardletSettingsContext) -> Bool)?
    var keywords: String?

    var isSwitch: Bool {
        if case .onOff = values { true } else { false }
    }

    var help: String {
        [detail, note, hint(keys: .current())].compactMap(\.self).joined(separator: " ")
    }

    func hint(keys: SendShortcut) -> String? {
        keysHint?(keys) ?? hint
    }

    var choices: [Choice] {
        switch values {
        case .onOff: [Choice(value: Self.on, title: L10n.string("On")), Choice(value: Self.off, title: L10n.string("Off"))]
        case let .choices(choices): choices
        case .color: []
        }
    }

    func title(of value: String) -> String {
        choices.first { $0.value == value }?.title ?? value
    }

    func isShown(in context: YardletSettingsContext) -> Bool {
        guard !YardletSettingCatalog.withoutEffectHere.contains(id), offered?(context) ?? true else { return false }
        if case let .app(read, _) = storage, read(context) == nil { return false }
        guard let parent = shownWhileOn.flatMap(YardletSettingCatalog.setting), parent.offered?(context) ?? true else { return true }
        return parent.value(in: context) == Self.on
    }

    func value(in context: YardletSettingsContext) -> String? {
        guard isShown(in: context) else { return nil }
        switch storage {
        case let .flag(key, _) where SidebarTabSettings.tab(storedAt: key) != nil:
            return SidebarTabSettings.tab(storedAt: key).map {
                Self.onOff(SidebarTabVisibility.isShown($0, in: context.defaults))
            }
        case let .flag(key, defaultValue):
            return Self.onOff(context.defaults.object(forKey: key) as? Bool ?? defaultValue)
        case let .choice(key, _) where key == CodeModePreference.key:
            return CodeModePreference.mode(in: context.defaults).rawValue
        case let .choice(key, defaultValue):
            let stored = context.defaults.string(forKey: key)
            return stored.flatMap { value in choices.contains { $0.value == value } ? value : nil } ?? defaultValue
        case let .app(read, _):
            return read(context)
        }
    }

    func set(_ value: String, in context: YardletSettingsContext) async -> String? {
        switch storage {
        case let .flag(key, _):
            if let tab = SidebarTabSettings.tab(storedAt: key) {
                SidebarTabVisibility.set(tab, isShown: value == Self.on, in: context.defaults)
                return nil
            }
            context.defaults.set(value == Self.on, forKey: key)
            return nil
        case let .choice(key, _):
            context.defaults.set(value, forKey: key)
            return nil
        case let .app(_, write):
            return await write(context, value)
        }
    }

    private static func onOff(_ isOn: Bool) -> String { isOn ? on : off }

    private static func appSwitch(_ read: @escaping @MainActor (YardletSettingsContext) -> Bool?,
                                  _ write: @escaping @MainActor (YardletSettingsContext, Bool) async -> String?) -> Storage {
        .app(read: { read($0).map(onOff) }, write: { context, value in await write(context, value == on) })
    }

    private static func choices<Option: CaseIterable & RawRepresentable>(
        _ type: Option.Type, title: (Option) -> String, detail: (Option) -> String? = { _ in nil }
    ) -> Values where Option.RawValue == String {
        .choices(type.allCases.map { Choice(value: $0.rawValue, title: title($0), detail: detail($0)) })
    }
}

extension YardletSetting {
    static let language = YardletSetting(
        id: "language", section: .general, generalGroup: .app, symbol: "character.bubble", title: L10n.string("Language"),
        detail: L10n.string("Applies the next time you open Yardlet"),
        values: .choices(AppLanguagePreference.availableCases.map { Choice(value: $0.rawValue, title: $0.title) }),
        storage: .app(read: { AppLanguagePreference.stored(in: $0.defaults).rawValue },
                      write: { context, value in
                          if let language = AppLanguagePreference(rawValue: value),
                             AppLanguagePreference.availableCases.contains(language) {
                              AppLanguagePreference.store(language, in: context.defaults)
                          }
                          return nil
                      }),
        keywords: "locale, Korean, English")

#if os(Windows)
    private static let showInMenuBarWords = (
        title: "Show in notification area",
        detail: "Lists running, unread and recent tasks and your usage. Closing the window keeps Yardlet and its tasks running there.",
        control: "Show in notification area")
#else
    private static let showInMenuBarWords = (
        title: "Show in menu bar", detail: "Lists running, unread and recent tasks and your usage from the menu bar.",
        control: "Show Yardlet in the menu bar")
#endif

    static let showInMenuBar = YardletSetting(
        id: "show_in_menu_bar", section: .general, generalGroup: .app, symbol: "menubar.rectangle", title: L10n.string(showInMenuBarWords.title),
        detail: L10n.string(showInMenuBarWords.detail), controlLabel: L10n.string(showInMenuBarWords.control),
        values: .onOff, storage: .flag(key: MenuBarPreference.key, defaultValue: true),
        keywords: "status bar, menu bar icon, tray")

    static let launchAtLogin = YardletSetting(
        id: "launch_at_login", section: .general, generalGroup: .app, symbol: "power", title: L10n.string("Launch at login"),
        values: .onOff,
        storage: appSwitch({ $0.launchAtLogin?.isOn }, { context, isOn in context.launchAtLogin?.set(isOn) ?? nil }),
        keywords: "startup, open at login, start automatically")

    static let mailbox = YardletSetting(
        id: "mailbox", section: .general, generalGroup: .app, symbol: "envelope", title: L10n.string("Mailbox"),
        detail: L10n.string("Shows the inboxes of mail accounts connected in Connectors beside your tasks."),
        values: .onOff, storage: .flag(key: MailboxPreference.key, defaultValue: false),
        offered: { _ in SidebarTabSettings.isOffered },
        keywords: "email, mail, inbox, Gmail, Outlook")

    static let calendar = YardletSetting(
        id: "calendar", section: .general, generalGroup: .app, symbol: "calendar", title: L10n.string("Calendar"),
        detail: L10n.string("Shows the calendars of accounts connected in Connectors beside your tasks."),
        values: .onOff, storage: .flag(key: CalendarPreference.key, defaultValue: false),
        offered: { _ in SidebarTabSettings.isOffered },
        keywords: "events, schedule, meetings")

    static let simulator = YardletSetting(
        id: "simulator", section: .general, generalGroup: .app, symbol: "iphone", title: L10n.string("Simulator"),
        detail: L10n.string("Shows iOS simulators, Android emulators and Android devices in the side panel, where you can watch and use them."),
        values: .onOff, storage: .flag(key: SimulatorPreference.key, defaultValue: true), asksEveryTime: true,
        offered: { _ in SimulatorPreference.isOffered },
        keywords: "iOS, Android, emulator, iPhone, device")

    static let computerUse = YardletSetting(
        id: "computer_use", section: .general, generalGroup: .app, symbol: "macwindow",
        title: L10n.string("Computer Use"),
        detail: L10n.string("Lets agents see the windows of apps on this Mac that you allow in each task, through the separate Yardlet Computer Use helper. Tasks follow a change from their next start or resume."),
        values: .onOff, storage: .flag(key: ComputerUsePreference.key, defaultValue: false), asksEveryTime: true,
        offered: { _ in ComputerUsePreference.isOffered },
        keywords: "computer use, screen, accessibility, screenshot, apps, desktop")

    static let agentBrowserTools = YardletSetting(
        id: "agent_browser_tools", section: .browser, symbol: "globe", title: L10n.string("Agent browser tools"),
        detail: L10n.string("Lets agents open and use pages in the task's browser panel. Tasks follow a change from their next start or resume."),
        values: .onOff, storage: .flag(key: AgentToolPreference.browserToolsKey, defaultValue: true),
        asksEveryTime: true,
        keywords: "browser control, web, browser tools")

#if os(Windows)
    private static let shareTerminalDetail = "Agents can read a task's terminal tabs but can't type in them."
#else
    private static let shareTerminalDetail = "Agents can read a task's terminal tabs but can't type in them. ⌘⇧L attaches a terminal selection to your message."
#endif

    static let shareTerminal = YardletSetting(
        id: "share_terminal", section: .general, generalGroup: .terminal, symbol: "terminal", title: L10n.string("Share the terminal with agents"),
        detail: L10n.string(shareTerminalDetail),
        values: .onOff, storage: .flag(key: TerminalSharingPreference.key, defaultValue: true), asksEveryTime: true,
        keywords: "terminal, shell, agents read the terminal")

    static let terminalLocation = YardletSetting(
        id: "terminal_location", section: .general, generalGroup: .terminal, symbol: "rectangle.split.2x1", title: L10n.string("Terminal location"),
        values: .choices([Choice(value: TerminalLocation.bottom.rawValue, title: L10n.string("Bottom")),
                          Choice(value: TerminalLocation.right.rawValue, title: L10n.string("Right"))]),
        storage: .choice(key: TerminalLocation.key, defaultValue: TerminalLocation.bottom.rawValue),
        keywords: "terminal position, panel, bottom, right")

    static let hideKeysAndTokens = YardletSetting(
        id: "hide_keys_and_tokens", section: .browser, symbol: "eye.slash", title: L10n.string("Hide keys and tokens"),
        detail: L10n.string("Hides values that look like API keys, tokens or private keys in what agents read. Turned off, they also stay in the task's history."),
        values: .onOff,
        storage: appSwitch({ $0.vault?.hidesCredentials }, { context, hides in
            guard let vault = context.vault, vault.isAllowedBuild else {
                return HostWords.keyHidingFixed
            }
            return await vault.setHidesCredentials(hides)
        }),
        asksEveryTime: true,
        keywords: "secrets, API key, token, privacy, redact, mask")

    static let showTaskServers = YardletSetting(
        id: "show_task_servers", section: .general, generalGroup: .tasks, symbol: "server.rack", title: L10n.string("Show servers that tasks start"),
        detail: L10n.string("Shows the server's localhost address beside the task's title."),
        values: .onOff, storage: .flag(key: TaskServersPreference.key, defaultValue: true),
        keywords: "localhost, port, dev server")

    static let searchSuggestions = YardletSetting(
        id: "search_suggestions", section: .browser, symbol: "magnifyingglass",
        title: L10n.string("Autocomplete searches and URLs"),
        detail: L10n.string("Sends what you type in the address field to Google."),
        values: .onOff, storage: .flag(key: SearchSuggestionPreference.key, defaultValue: true),
        keywords: "address bar, Google, URL suggestions")

    static let pageSuggestions = YardletSetting(
        id: "page_suggestions", section: .browser, symbol: "clock.arrow.circlepath",
        title: L10n.string("Suggest pages on new tabs"),
        detail: L10n.string("Shows the pages this task opened and the sites you visit most. Turned off, tasks keep no list of the pages they opened."),
        values: .onOff, storage: .flag(key: BrowserPageSuggestionPreference.key, defaultValue: true), asksEveryTime: true,
        keywords: "new tab, history, frequently visited")

    static let muteAgentTabs = YardletSetting(
        id: "mute_agent_tabs", section: .browser, symbol: "speaker.slash",
        title: L10n.string("Mute tabs the agent uses"),
        detail: L10n.string("Pages the agent opens or uses stay silent until you unmute their tab."),
        values: .onOff, storage: .flag(key: BrowserAgentMutePreference.key, defaultValue: true), asksEveryTime: true,
        keywords: "sound, audio, mute, autoplay, speaker")

    static let continueAfterRestart = YardletSetting(
        id: "continue_after_restart", section: .general, generalGroup: .tasks, symbol: "arrow.clockwise",
        title: L10n.string("Continue running work after a restart"),
        detail: L10n.string("Claude Code, Codex, Antigravity, OpenCode, Kimi Code, Grok Build, Hermes and Kiro CLI tasks continue where they left off after Yardlet quits or updates"),
        values: .onOff, storage: .flag(key: RestartResumePreference.key, defaultValue: true),
        keywords: "resume, restart, quit, update")

#if os(Windows)
    private static let keepScreenUnlockedDetail = "Yardlet already keeps this computer from sleeping while a task works. Turn this on to keep the display on and unlocked too."
#else
    private static let keepScreenUnlockedDetail = "Yardlet already keeps your Mac from sleeping while a task works. Turn this on to keep the display awake and unlocked too, so computer use keeps working."
#endif

    static let keepScreenUnlocked = YardletSetting(
        id: "keep_screen_unlocked", section: .general, generalGroup: .tasks, symbol: "lock.open.display",
        title: L10n.string("Keep the screen unlocked while tasks work"),
        detail: L10n.string(keepScreenUnlockedDetail),
        values: .onOff, storage: .flag(key: KeepScreenAwakePreference.key, defaultValue: false), asksEveryTime: true,
        keywords: "lock screen, sleep, display, awake")

    static let keepWorkingWithLidClosed = YardletSetting(
        id: "keep_working_with_lid_closed", section: .general, generalGroup: .tasks, symbol: "laptopcomputer",
        title: L10n.string("Keep tasks working with the lid closed"),
        values: .onOff, storage: .flag(key: LidClosedWorkPreference.key, defaultValue: false), asksEveryTime: true,
        offered: { $0.lidHelper != nil },
        keywords: "lid, clamshell, sleep, laptop, awake")

    static let memorySaver = YardletSetting(
        id: "memory_saver", section: .browser, symbol: "memorychip", title: L10n.string("Memory saver"),
        detail: L10n.string("Frees memory from tasks you haven't used in a while and brings them back when you return."),
        values: .onOff, storage: .flag(key: MemorySaverPreference.key, defaultValue: true),
        keywords: "memory, RAM, tabs, performance")

    static let memorySaverLevel = YardletSetting(
        id: "memory_saver_level", section: .browser, title: L10n.string("Memory saver level"),
        values: choices(BrowserMemorySaver.Level.self, title: \.title, detail: { $0.detail }),
        storage: .choice(key: MemorySaverPreference.levelKey, defaultValue: BrowserMemorySaver.Level.balanced.rawValue),
        shownWhileOn: memorySaver.id,
        keywords: "memory, RAM, tabs")

    static let sendShortcut = YardletSetting(
        id: "send_shortcut", section: .general, generalGroup: .tasks, symbol: "return", title: L10n.string("Send shortcut"),
        values: choices(SendShortcut.self, title: \.title),
        storage: .choice(key: SendShortcut.preferenceKey, defaultValue: SendShortcut.return.rawValue),
        keywords: "enter, return, send message, newline, multiline")

    static let followUpBehavior = YardletSetting(
        id: "follow_up_behavior", section: .general, generalGroup: .tasks, symbol: "text.append", title: L10n.string("Messages sent while a task works"),
        detail: L10n.string("Send now reaches the running turn without stopping it. After the turn waits until it ends."),
        keysHint: { keys in
            guard !keys.sendKeyName.isEmpty, !keys.alternateKeyName.isEmpty else { return "" }
            return L10n.format("While a turn runs, %@ sends this way and %@ the other way", keys.sendKeyName, keys.alternateKeyName)
        },
        values: choices(FollowUpMode.self, title: \.title),
        storage: .choice(key: FollowUpMode.preferenceKey, defaultValue: FollowUpMode.steer.rawValue),
        keywords: "queue, steer, interrupt, message while running")

    static let nextMessageSuggestions = YardletSetting(
        id: "next_message_suggestions", section: .general, generalGroup: .tasks, symbol: "text.bubble",
        title: L10n.string("Next message suggestions"),
        detail: L10n.string("Shows a suggested next message in the empty message box after a reply. Each one takes one more model request."),
        hint: L10n.string("Codex tasks follow it from their next reply, Claude Code tasks from their next start or resume"),
        values: .onOff, storage: .flag(key: NextMessageSuggestionPreference.key, defaultValue: true),
        keywords: "suggested reply, prompt suggestions")

    static let claudeContextLimit = YardletSetting(
        id: "claude_code_context_limit", section: .general, generalGroup: .tasks, symbol: "arrow.down.right.and.arrow.up.left",
        title: L10n.string("Context limit for Claude Code tasks"),
        detail: L10n.string("Claude Code compacts a task before its context reaches this size. A limit chosen in the task comes first, and a change applies from the task's next start."),
        values: .choices([Choice(value: ClaudeLaunchOption.defaultContextLimit, title: L10n.string("Claude Code default"))]
            + ClaudeLaunchOption.contextLimits.map { Choice(value: String($0), title: ComposerContextSummary.tokenText($0)) }),
        storage: .choice(key: ClaudeContextLimitPreference.key, defaultValue: ClaudeLaunchOption.defaultContextLimit),
        keywords: "context window, compact, compaction, tokens")

    static let idleCompaction = YardletSetting(
        id: "idle_compaction", section: .general, generalGroup: .tasks, symbol: "rectangle.compress.vertical",
        title: L10n.string("Idle compaction"),
        detail: L10n.string("Compacts a long Claude Code conversation left idle, just before its prompt cache expires, so your next message costs less. Stays off where Claude Code's own settings turn it off."),
        hint: L10n.string("Claude Code tasks follow it from their next reply"),
        values: .onOff, storage: .flag(key: IdleCompactionPreference.key, defaultValue: true),
        keywords: "compact, prompt cache, cost")

    static let agentCodeMode = YardletSetting(
        id: "agent_code_mode", section: .general, generalGroup: .tasks, symbol: "chevron.left.forwardslash.chevron.right",
        title: L10n.string("MCP Code Mode"),
        detail: L10n.string("Agents discover and call tools through gates, keeping upfront schemas small."),
        hint: L10n.string("Auto uses it in every harness except Codex, which has its own"),
        values: choices(CodeModePreference.Mode.self, title: \.title),
        storage: .choice(key: CodeModePreference.key, defaultValue: CodeModePreference.Mode.auto.rawValue), asksEveryTime: true,
        keywords: "MCP, code mode, JavaScript, tokens, context, connectors, tools, script")

    static let antigravityLiveSteer = YardletSetting(
        id: "antigravity_live_steer", section: .general, generalGroup: .tasks, symbol: "arrow.turn.down.right",
        title: L10n.string("Send now in Antigravity tasks (experimental)"),
        detail: L10n.string("Antigravity reads a message sent while it works at its next step, as Claude Code does, rather than after the turn. Adds a small plugin to ~/.gemini/config/plugins that does nothing outside Yardlet; turning this off removes it."),
        values: .onOff,
        storage: appSwitch({ AntigravityLiveSteer.isEnabled(in: $0.defaults) },
                           { context, isOn in AntigravityLiveSteer.setEnabled(isOn, in: context.defaults) }),
        asksEveryTime: true,
        offered: { _ in AntigravityLiveSteer.isSupported },
        keywords: "Antigravity, agy, steer, hook, plugin, message while running")

    static let autoFixFailingCI = YardletSetting(
        id: "auto_fix_failing_ci", section: .general, generalGroup: .tasks, symbol: "wrench.and.screwdriver",
        title: L10n.string("Auto-fix failing CI"),
        detail: L10n.string("When a task first has a pull request, asks whether to send it failing checks to fix."),
        values: choices(PullRequestAutoFixPrompt.self, title: \.title),
        storage: .choice(key: PullRequestAutoFixPrompt.preferenceKey, defaultValue: PullRequestAutoFixPrompt.ask.rawValue),
        keywords: "pull request, PR, checks, GitHub Actions, CI")

    static let checkForUpdates = YardletSetting(
        id: "check_for_updates", section: .general, generalGroup: .app, symbol: "arrow.down.circle",
        title: L10n.string("Automatically check for updates"),
        values: .onOff,
        storage: appSwitch({ $0.updateChecks?.get() }, { context, checks in
            context.updateChecks?.set(checks)
            return nil
        }),
        keywords: "update Yardlet, new version")

    static let anonymousActiveCounts = YardletSetting(
        id: "anonymous_active_counts", section: .general, generalGroup: .app, symbol: "chart.bar",
        title: L10n.string("Send anonymous usage counts"),
        detail: L10n.string("At most once a day, sends the platform, architecture and Yardlet version, and whether this is the first use of the day, week or month. No device ID, IP address, account or conversation is recorded."),
        values: .onOff,
        storage: appSwitch({ ActiveCountPreference.isOn(in: $0.defaults) }, { context, isOn in
            ActiveCountPreference.setOn(isOn, in: context.defaults)
            return nil
        }),
        keywords: "analytics, telemetry, statistics, privacy, DAU")
}

extension YardletSetting {
    static let theme = YardletSetting(
        id: "theme", section: .appearance, symbol: "circle.lefthalf.filled", title: L10n.string("Theme"),
        values: choices(YardletAppearancePreference.self, title: \.title),
        storage: .choice(key: YardletPreferenceKeys.appearance, defaultValue: YardletAppearancePreference.system.rawValue),
        keywords: "dark mode, light mode, appearance")

    static let accent = YardletSetting(
        id: "accent", section: .appearance, title: L10n.string("Color preset"),
        values: choices(YardletAccentPreference.self, title: \.title),
        storage: .choice(key: YardletPreferenceKeys.accent, defaultValue: YardletAccentPreference.system.rawValue),
        keywords: "color theme, palette, highlight color, tint")

    static let interfaceSize = YardletSetting(
        id: "interface_size", section: .appearance, symbol: "textformat.size", title: L10n.string("Interface size"),
        values: choices(YardletInterfaceSizePreference.self, title: \.title),
        storage: .choice(key: YardletPreferenceKeys.interfaceSize,
                         defaultValue: YardletInterfaceSizePreference.standard.rawValue),
        keywords: "text size, font size, zoom, bigger, smaller")

    static let codeFontSize = YardletSetting(
        id: "code_font_size", section: .appearance, symbol: "chevron.left.forwardslash.chevron.right",
        title: L10n.string("Code font size"),
        detail: L10n.string("Applies to code blocks, diffs, command output, open files and the terminal."),
        values: .choices(CodeFontPreference.sizes.map { size in
            Choice(value: String(size), title: size == CodeFontPreference.standardSize
                ? L10n.format("Default · %d pt", size) : L10n.format("%d pt", size))
        }),
        storage: .choice(key: CodeFontPreference.sizeKey, defaultValue: String(CodeFontPreference.standardSize)),
        keywords: "monospace, code, terminal font")

    static let personalAgentMessages = YardletSetting(
        id: "personal_agent_messages", section: .notifications, symbol: "circle.dotted",
        title: L10n.string("Personal agent messages"),
        detail: L10n.string("Notify when a dot replies or asks for input while you are elsewhere"),
        values: .onOff, storage: .flag(key: PersonalAgentNotificationPreference.key, defaultValue: true),
        keywords: "dot, personal agent")

    static let newMail = YardletSetting(
        id: "new_mail", section: .notifications, symbol: "envelope.badge", title: L10n.string("New mail"),
        detail: L10n.string("The Mail tab shows a dot even when this is off."),
        note: L10n.string("Only Gmail's Primary tab and Outlook's Focused inbox notify."),
        values: .choices(MailNotificationMode.allCases.map { Choice(value: $0.rawValue, title: $0.title) }),
        storage: .app(read: {
            MailNotificationModes(defaults: $0.defaults).sharedMode(for: $0.mailAccountIDs)?.rawValue
                ?? MailNotificationModes.perAccount
        }, write: { context, value in
            if let mode = MailNotificationMode(rawValue: value) {
                MailNotificationModes(defaults: context.defaults).setAll(mode, for: context.mailAccountIDs)
            }
            return nil
        }),
        shownWhileOn: mailbox.id,
        offered: { !NewDesign.shows(.sidebarTabs) || MailboxPreference.isOn(in: $0.defaults) },
        keywords: "email notification, inbox")

    static let turnCompletionNotifications = YardletSetting(
        id: "turn_completion_notifications", section: .notifications, symbol: "checkmark.circle",
        title: L10n.string("Turn completion notifications"),
        detail: L10n.string("Notifies when a task finishes or fails."),
        values: choices(TurnCompletionNotifications.self, title: \.title),
        storage: .choice(key: TaskNotificationKind.turnEndedKey, defaultValue: TurnCompletionNotifications.whenNotShown.rawValue),
        keywords: "task done, finished, completed, failed")

    static let approvalNotifications = YardletSetting(
        id: "approval_notifications", section: .notifications, symbol: "hand.raised",
        title: L10n.string("Permission requests"),
        detail: L10n.string("Notifies when a task needs your approval."),
        values: .onOff, storage: .flag(key: TaskNotificationKind.approvalsKey, defaultValue: true),
        keywords: "approval, permission, allow")

    static let questionNotifications = YardletSetting(
        id: "question_notifications", section: .notifications, symbol: "questionmark.bubble",
        title: L10n.string("Questions"),
        detail: L10n.string("Notifies when a task asks you a question."),
        values: .onOff, storage: .flag(key: TaskNotificationKind.questionsKey, defaultValue: true),
        keywords: "question, ask, input")

    static let notificationSound = YardletSetting(
        id: "notification_sound", section: .notifications, symbol: "speaker.wave.2",
        title: L10n.string("Notification sound"),
        detail: L10n.string("Plays with Yardlet's notifications."),
        values: .choices([Choice(value: NotificationSound.standard, title: L10n.string("Default")),
                          Choice(value: NotificationSound.none, title: L10n.string("None"))]
            + NotificationSound.systemSounds.map { Choice(value: $0, title: NotificationSound.title(of: $0)) }),
        storage: .choice(key: NotificationSound.key, defaultValue: NotificationSound.standard),
        keywords: "sound, chime, alert sound, mute, silent")
}

extension YardletSetting {
    static let yardletInstructions = YardletSetting(
        id: "yardlet_instructions", section: .instructions, symbol: "text.quote",
        title: L10n.string("Use Yardlet instructions"),
        detail: L10n.string("Added to tasks Yardlet starts or resumes. A running task gets changes when it next resumes."),
        values: .onOff,
        storage: appSwitch({ $0.instructions?.isEnabled }, { context, isOn in
            context.instructions?.isEnabled = isOn
            return nil
        }),
        asksEveryTime: true,
        keywords: "custom instructions, AGENTS.md, CLAUDE.md, rules")

    static let dailyEvaluation = YardletSetting(
        id: "daily_evaluation", section: .instructions, symbol: "arrow.triangle.branch",
        title: L10n.string("Choose harnesses and models by daily evaluation"),
        detail: L10n.string("Once a day, the models you use review the day's tasks and add which harness and model suits which work to these instructions."),
        note: L10n.string("It uses your plans, and excerpts of your tasks are shown to the other harnesses' models. Turning it off removes its records."),
        values: .onOff,
        storage: appSwitch({ $0.evaluation?.isEnabled }, { context, isOn in
            context.evaluation?.isEnabled = isOn
            return nil
        }),
        asksEveryTime: true,
        keywords: "routing, model choice, evaluation")

    static let newTaskAccountAutomatically = YardletSetting(
        id: "new_task_account_automatically", section: .accounts,
        title: L10n.string("Choose the account for new tasks automatically"),
        detail: L10n.string("A new task starts on the account with the most room left in its limits unless you choose one."),
        values: .onOff,
        storage: appSwitch({ $0.connections?.picksNewTaskAccount }, { context, picks in
            context.connections?.setPicksNewTaskAccount(picks)
            return nil
        }),
        keywords: "account selection, default account, automatic account")

    static let continueAtUsageLimit = YardletSetting(
        id: "continue_at_usage_limit", section: .accounts, title: L10n.string("Continue automatically at usage limit"),
        detail: L10n.string("A Claude Code task a usage limit stopped continues once the limit resets, if that is within a day."),
        values: .onOff, storage: .flag(key: UsageLimitAutoContinuePreference.key, defaultValue: true),
        keywords: "rate limit, usage limit, resume")

    static let moveTasksToAccountsWithRoom = YardletSetting(
        id: "move_tasks_to_accounts_with_room", section: .accounts,
        title: L10n.string("Move tasks to an account with room"),
        detail: L10n.string("Moves Claude Code tasks from an account that is nearly out of its limit to one with room."),
        values: .onOff, storage: .flag(key: AccountMovePreference.key, defaultValue: true),
        offered: { $0.connections?.connections(for: .claudeCode).isEmpty == false },
        keywords: "switch account, limit, rate limit")

    static let claudeAIConnectors = YardletSetting(
        id: "claude_ai_connectors", section: .connectors, symbol: "person.crop.circle",
        title: L10n.string("Use claude.ai account connectors"),
        detail: L10n.string("Claude tasks also load the connectors each Claude account has on claude.ai. A service also connected here appears twice."),
        values: .onOff, storage: .flag(key: ClaudeAIConnectorPreference.key, defaultValue: false), asksEveryTime: true,
        offered: { $0.hasConnectors },
        keywords: "claude.ai, MCP, Claude connectors")
}

extension YardletSetting {
#if os(Windows)
    private static let tokenUsageDetail = "Counts tokens from the records Claude Code, Codex, Antigravity CLI, OpenCode and Grok Build keep on this computer. Turning it off deletes the counts."
#else
    private static let tokenUsageDetail = "Counts tokens from the records Claude Code, Codex, Antigravity CLI, OpenCode and Grok Build keep on this Mac. Turning it off deletes the counts."
#endif

    static let tokenUsage = YardletSetting(
        id: "token_usage", section: .usage, symbol: "chart.bar.xaxis", title: L10n.string("Count token usage"),
        detail: L10n.string(tokenUsageDetail),
        values: .onOff, storage: .flag(key: TokenUsagePreference.key, defaultValue: true),
        offered: { $0.hasUsage },
        keywords: "tokens, cost, statistics")
}

extension YardletSetting {
    static let passwordManager = YardletSetting(
        id: "password_manager", section: .vault, symbol: "lock.shield", title: L10n.string("Password manager for agents"),
        detail: L10n.string("Agents sign in with what is saved here in the browser panel, without seeing the passwords."),
        values: .onOff,
        storage: appSwitch({ context in context.vault.map { $0.isAllowedBuild && $0.isEnabled } }, { context, isOn in
            guard let vault = context.vault, vault.isAllowedBuild else {
                return HostWords.passwordsUnavailable
            }
            vault.isEnabled = isOn
            return nil
        }),
        asksEveryTime: true,
        keywords: "password, sign-in, autofill, credentials, vault")

    static let addressesAndCards = YardletSetting(
        id: "addresses_and_cards", section: .vault, symbol: "creditcard",
        title: L10n.string("Save and fill addresses and cards"),
        detail: L10n.string("Offers to save them from forms you send in the browser panel, and fills them there for you. Agents can't fill a card."),
        values: .onOff,
        storage: appSwitch({ $0.vault?.offersWallet }, { context, isOn in
            guard let vault = context.vault, vault.isAllowedBuild else {
                return HostWords.passwordsUnavailable
            }
            vault.isWalletEnabled = isOn
            return nil
        }),
        asksEveryTime: true,
        keywords: "address, credit card, payment, autofill")

#if os(Windows)
    private static let remoteConnectionsDetail = "Follow and drive this computer's tasks from Yardlet on your phone or another computer."
    private static let keepAwakeOnPowerWords = (
        title: "Keep this computer awake on power",
        detail: "While plugged in, this computer doesn't sleep on its own. The display can still turn off.")
#else
    private static let remoteConnectionsDetail = "Follow and drive this Mac's tasks from Yardlet on your phone or another computer."
    private static let keepAwakeOnPowerWords = (
        title: "Keep this Mac awake on power",
        detail: "While plugged in, this Mac doesn't sleep on its own. The display can still turn off.")
#endif

    static let remoteConnections = YardletSetting(
        id: "remote_connections", section: .remote, symbol: "iphone.radiowaves.left.and.right",
        title: L10n.string("Allow remote connections"),
        detail: L10n.string(remoteConnectionsDetail),
        values: .onOff,
        storage: appSwitch({ $0.remote?.isEnabled }, { context, isOn in
            context.remote?.setEnabled(isOn)
            return nil
        }),
        asksEveryTime: true,
        keywords: "phone, mobile, remote control, pair")

    static let connectFromOutside = YardletSetting(
        id: "connect_from_outside", section: .remote, symbol: "cloud", title: L10n.string("Connect from outside"),
        detail: L10n.string("Through the Yardlet server. It is end-to-end encrypted, so the server can't read it."),
        values: .onOff,
        storage: appSwitch({ $0.remote?.isRelayEnabled }, { context, isOn in
            context.remote?.setRelayEnabled(isOn)
            return nil
        }),
        asksEveryTime: true, shownWhileOn: remoteConnections.id, offered: { $0.remote?.relayURL != nil },
        keywords: "relay, outside network, cellular")

    static let keepAwakeOnPower = YardletSetting(
        id: "keep_awake_on_power", section: .remote, symbol: "powerplug", title: L10n.string(keepAwakeOnPowerWords.title),
        detail: L10n.string(keepAwakeOnPowerWords.detail),
        values: .onOff,
        storage: appSwitch({ $0.remote?.keepsAwakeOnPower }, { context, keepsAwake in
            context.remote?.setKeepsAwakeOnPower(keepsAwake)
            return nil
        }),
        shownWhileOn: remoteConnections.id,
        keywords: "sleep, power, awake, charger")

    static let cliAutomaticUpdates = YardletSetting(
        id: "cli_automatic_updates", section: .cliUpdates, symbol: "arrow.triangle.2.circlepath",
        title: L10n.string("CLI automatic updates"),
        detail: L10n.string("Updates each harness CLI while none of its tasks is running, and goes back to the earlier version if the new one fails."),
        values: .onOff,
        storage: appSwitch({ $0.cliUpdates?.isAutoUpdateEnabled }, { context, isOn in
            context.cliUpdates?.setAutoUpdate(isOn)
            return nil
        }),
        asksEveryTime: true,
        keywords: "auto update, CLI, Claude Code update, Codex update")
}

@MainActor
enum YardletSettingCatalog {
    static let all: [YardletSetting] = [
        .language, .showInMenuBar, .launchAtLogin, .mailbox, .calendar, .simulator, .computerUse, .checkForUpdates, .anonymousActiveCounts,
        .sendShortcut, .followUpBehavior, .antigravityLiveSteer, .nextMessageSuggestions, .claudeContextLimit, .idleCompaction, .agentCodeMode, .autoFixFailingCI, .showTaskServers, .continueAfterRestart,
        .keepScreenUnlocked, .keepWorkingWithLidClosed,
        .shareTerminal, .terminalLocation,
    ] + PlatformAppearanceSettings.all + [
        .turnCompletionNotifications, .approvalNotifications, .questionNotifications, .notificationSound,
        .personalAgentMessages, .newMail,
        .yardletInstructions, .dailyEvaluation,
        .claudeAIConnectors,
        .agentBrowserTools, .searchSuggestions, .pageSuggestions, .muteAgentTabs, .memorySaver, .memorySaverLevel,
        .hideKeysAndTokens,
        .passwordManager, .addressesAndCards,
        .remoteConnections, .connectFromOutside, .keepAwakeOnPower,
        .newTaskAccountAutomatically, .continueAtUsageLimit, .moveTasksToAccountsWithRoom,
        .tokenUsage,
        .cliAutomaticUpdates
    ]

#if os(Windows)
    static let withoutEffectHere: Set<String> = [YardletSetting.agentCodeMode.id]
#else
    static let withoutEffectHere: Set<String> = []
#endif

    static func setting(_ id: String) -> YardletSetting? {
        all.first { $0.id == id }
    }

    static func rows(in section: SettingsSection, context: YardletSettingsContext) -> [YardletSetting] {
        all.filter { $0.section == section && $0.shownWhileOn.flatMap(setting)?.section != section
            && $0.isShown(in: context) }
    }

    static func rowsWithChoices(in section: SettingsSection, context: YardletSettingsContext) -> [YardletSetting] {
        let rows = rows(in: section, context: context)
        return withChoices(rows) { !withoutEffectHere.contains($0.id) && $0.offered?(context) ?? true }
    }

    static func withChoices(_ rows: [YardletSetting], offers: (YardletSetting) -> Bool) -> [YardletSetting] {
        rows.flatMap { row in
            [row] + all.filter { $0.shownWhileOn == row.id && $0.section == row.section && offers($0) }
        }
    }
}
