import Foundation

/// What the menu bar item's menu lists, after the Codex app's tray menu (ChatGPT.app `app.asar`,
/// `.vite/build/main-*.js`, `getNativeTrayMenuItems` fed by the renderer's `trayMenuThreads`):
/// sections Running, Unread, Pinned and Recent, each with its first three tasks and the rest under
/// More, then Usage. Sections without tasks are left out. Each task row carries the sidebar's state
/// mark, and Usage lists one line per account. Built when the menu opens, never while it is closed.
struct MenuBarMenu: Equatable, Sendable {
    enum SectionKind: String, CaseIterable, Sendable {
        case running
        case unread
        case pinned
        case recent

        /// Codex `trayMenu.runningThreads` "Running", `unreadThreads` "Unread", `pinnedThreads`
        /// "Pinned", `recentThreads` "Recent".
        var title: String {
            switch self {
            case .running: L10n.string("Running")
            case .unread: L10n.string("Unread")
            case .pinned: L10n.string("Pinned")
            case .recent: L10n.string("Recent")
            }
        }
    }

    struct TaskRow: Equatable, Sendable {
        let sessionID: UUID
        /// The task's title, cut as the Codex menu cuts it (`MenuBarMenuProjection.menuTitle`).
        let title: String
        /// Its project, or "Chats" for a chat (Codex `sublabel`: the project or `projectlessThreads`),
        /// with the host's name before it for a task on another Mac.
        let subtitle: String
        /// The mark the task's sidebar row ends with (`SidebarTaskIndicatorProjection.status`); nil for
        /// a task with nothing to show.
        var status: SidebarTaskStatus? = nil
        /// Another Mac's ID and task ID when the row comes from an open host window.
        var remoteTask: RemoteTaskReveal? = nil
    }

    struct Section: Equatable, Sendable {
        let kind: SectionKind
        /// The rows the section shows (Codex `e7`, three).
        let rows: [TaskRow]
        /// The rest, under More.
        let more: [TaskRow]
    }

    /// One account under Usage: the account as its title, and under it the harnesses that use it,
    /// what is left of its five-hour window and of its weekly window, and how old the reading is
    /// once it is old.
    struct UsageAccount: Equatable, Sendable {
        /// The harness whose mark the line shows (the first, for an account several harnesses use).
        let harness: HarnessKind
        let line: String
        /// The account in full and each window with its reset time, for the line's help.
        let help: String
        /// The line under the title (`NSMenuItem.subtitle`).
        var detail: String = ""
    }

    /// A staged build ready to install (`YardletStagedUpdate`): one line before Quit, the sidebar's
    /// strip over its account button too.
    enum UpdateLine: Equatable, Sendable {
        /// "Restart to update", the build in its help.
        case ready(build: String?)
        /// The update waits for tasks to finish, as the app menu's dimmed "Waiting to Update" says.
        case waiting

        var title: String {
            switch self {
            case .ready: L10n.string("Restart to update")
            case .waiting: L10n.string("Waiting to Update")
            }
        }

        /// The Claude app's strip says "Relaunch to update · v1.2.3"; a staged build has a commit
        /// rather than a version.
        var help: String {
            switch self {
            case let .ready(build): [title, build].compactMap { $0 }.joined(separator: " · ")
            case .waiting: L10n.string("Yardlet installs the update and restarts once no task is running.")
            }
        }
    }

    var sections: [Section] = []
    var usage: [UsageAccount] = []
    /// Today's tokens and their API-equivalent cost, first under Usage, while Settings › Usage counts them.
    var usageToday: String?
    var update: UpdateLine?
    /// The screen is kept unlocked while tasks work: the menu says so first, with a way to stop it.
    var keepsScreenAwake = false
    /// The setting is on, but a battery under 20% lets the screen lock: the menu says so first.
    var screenAwakePausedForBattery = false
    /// The Mac stays awake with its lid closed while tasks work: the menu says so first, with a way
    /// to stop it.
    var keepsAwakeWithLidClosed = false
    /// The lid setting is on, but the battery or the heat lets the Mac sleep: the menu says so first.
    var lidAwakePause: LidAwakePause?

    static let empty = MenuBarMenu()
}

/// Why "Keep tasks working with the lid closed" lets the Mac sleep for now (`RunningWorkActivity`).
enum LidAwakePause: Equatable, Sendable {
    /// On a battery under 20%, until the Mac is on power.
    case battery
    /// At a critical heat, until the Mac cools down.
    case heat
}

enum MenuBarMenuProjection {
    /// Rows a section shows before More (Codex `e7`).
    static let rowsPerSection = 3
    /// The longest title shown whole (Codex `DXe`); a longer one keeps 34 characters and "…".
    static let titleLimit = 35

    /// An open host window's mirrored tasks for the menu bar: its tasks that need the person (`waiting`
    /// and `unread`) are listed under Running and Unread with the host's name in their subtitle.
    struct RemoteHostTasks {
        let hostID: String
        let hostName: String
        let sessions: [SessionRecord]
        let details: [UUID: TaskAttentionDetail]
        let place: (SessionRecord) -> String
    }

    /// The menu for the tasks the sidebar lists. Attention follows the one definition the sidebar,
    /// `⌥⌘A`, the activity view and the Dock badge read (`TaskAttentionProjection`), in its order:
    ///
    /// - Running: tasks waiting on the person or working (`waiting` first, then `active`), as a Codex
    ///   thread waiting for an approval is still running.
    /// - Unread: tasks with a finished result the person has not read.
    /// - Pinned: the tasks under Pinned in the sidebar, most recently active first, whatever their
    ///   state (Codex lists a pinned thread here as well as under Running or Unread).
    /// - Recent: every other task, most recently active first, leaving out the unread ones (Codex
    ///   `recentThreads` drops unread keys only).
    static func menu(
        sessions: [SessionRecord],
        pinnedIDs: Set<UUID>,
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [],
        place: (SessionRecord) -> String,
        remoteHosts: [RemoteHostTasks] = [],
        usage: [MenuBarMenu.UsageAccount] = []
    ) -> MenuBarMenu {
        func row(_ session: SessionRecord) -> MenuBarMenu.TaskRow {
            MenuBarMenu.TaskRow(
                sessionID: session.id, title: menuTitle(session.title), subtitle: place(session),
                status: SidebarTaskIndicatorProjection.status(
                    of: session, detail: details[session.id], isShellBusy: shellBusy.contains(session.id)))
        }
        func remoteRow(_ session: SessionRecord, in host: RemoteHostTasks) -> MenuBarMenu.TaskRow {
            let subtitle = [host.hostName, host.place(session)].filter { !$0.isEmpty }.joined(separator: " · ")
            return MenuBarMenu.TaskRow(
                sessionID: session.id, title: menuTitle(session.title), subtitle: subtitle,
                status: SidebarTaskIndicatorProjection.status(of: session, detail: host.details[session.id]),
                remoteTask: RemoteTaskReveal(hostID: host.hostID, taskID: session.id.uuidString))
        }
        let listed = TaskAttentionProjection.activityList(in: sessions, details: details, shellBusy: shellBusy)
        func state(_ session: SessionRecord) -> TaskAttentionState {
            TaskAttentionProjection.state(of: session, detail: details[session.id],
                                          isShellBusy: shellBusy.contains(session.id))
        }
        func order(_ lhs: (SessionRecord, MenuBarMenu.TaskRow), _ rhs: (SessionRecord, MenuBarMenu.TaskRow)) -> Bool {
            if lhs.0.updatedAt != rhs.0.updatedAt { return lhs.0.updatedAt > rhs.0.updatedAt }
            return lhs.0.id.uuidString < rhs.0.id.uuidString
        }
        var waitingEntries = listed.filter { state($0) == .waiting }.map { ($0, row($0)) }
        var unreadEntries = listed.filter { state($0) == .unread }.map { ($0, row($0)) }
        for host in remoteHosts {
            for session in host.sessions {
                switch TaskAttentionProjection.state(of: session, detail: host.details[session.id]) {
                case .waiting:
                    waitingEntries.append((session, remoteRow(session, in: host)))
                case .unread:
                    unreadEntries.append((session, remoteRow(session, in: host)))
                case .active, .idle:
                    break
                }
            }
        }
        waitingEntries.sort(by: order)
        unreadEntries.sort(by: order)
        let activeRows = listed.filter { state($0) == .active }.map(row)
        let runningRows = waitingEntries.map(\.1) + activeRows
        let unreadRows = unreadEntries.map(\.1)
        let unreadIDs = Set(listed.filter { state($0) == .unread }.map(\.id))
        let byRecency = sessions.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let pinned = byRecency.filter { pinnedIDs.contains($0.id) }.map(row)
        let recent = byRecency.filter { !pinnedIDs.contains($0.id) && !unreadIDs.contains($0.id) }.map(row)

        let lists: [(MenuBarMenu.SectionKind, [MenuBarMenu.TaskRow])] = [
            (.running, runningRows), (.unread, unreadRows), (.pinned, pinned), (.recent, recent),
        ]
        let sections = lists.compactMap { kind, rows -> MenuBarMenu.Section? in
            guard !rows.isEmpty else { return nil }
            return MenuBarMenu.Section(kind: kind, rows: Array(rows.prefix(rowsPerSection)),
                                       more: Array(rows.dropFirst(rowsPerSection)))
        }
        return MenuBarMenu(sections: sections, usage: usage)
    }

    /// A title as the Codex menu shows it: whole up to 35 characters, else its first 34 and "…".
    static func menuTitle(_ title: String) -> String {
        let characters = Array(title)
        guard characters.count > titleLimit else { return title }
        let kept = String(characters.prefix(titleLimit - 1))
        return kept.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) + "…"
    }

    // MARK: - Usage

    /// The Usage lines, one per account as Settings › Harness Accounts groups accounts (an account two
    /// harnesses use is one line), from each account's latest reading; an account without a limit is
    /// left out. Nothing here checks an account: these are the readings Yardlet already has
    /// (`account-snapshots.json` and the checks it runs), and the menus that show them check them as
    /// they open (`ProviderConnectionStore.checkUsageAccounts`).
    ///
    /// A line's title is the account in full, with its organization when that is a team's. Under
    /// it, the harnesses that use it in words (the mark alone did not tell one address's Claude and
    /// Codex accounts apart), then the five-hour and weekly windows as the Codex app's Usage menu
    /// words them ("{window} 72% left"); a reading with neither lists its windows by their own
    /// names, and the resets of them the account holds follow. A reading an hour old or older ends
    /// with its age, and one whose latest check could not
    /// finish says so, in the account list's words, before its age ("Couldn't refresh · 2 days ago").
    /// The help has each window with its reset time.
    static func usage(choices: [AccountChoice], status: (AccountChoice) -> AccountReadingStatus? = { _ in nil },
                      isChecking: (AccountChoice) -> Bool = { _ in false }, now: Date = Date(),
                      locale: Locale = .current, timeZone: TimeZone = .current) -> [MenuBarMenu.UsageAccount] {
        usageReadings(choices: choices).map { account in
            let label = account.group.identity.displayLabel
            let windows = account.metrics.map { (kind: windowKind(of: $0), window: AccountLimitWindow(metric: $0)) }
            var parts = windowSummary(account.metrics).map(\.text)
            // As the Codex app's profile menu counts them ("2 available resets").
            if let resets = account.group.choices.compactMap({ $0.snapshot?.usageResets?.availableCount }).max(),
               resets > 0 {
                parts.append(UsageResetText.available(resets))
            }
            let harnesses = account.group.harnesses.map(\.displayName).joined(separator: ", ")
            var detail = [harnesses] + parts
            let freshness = AccountFreshnessProjection.freshness(of: account.group.choices, status: status,
                                                                 isChecking: isChecking)
            if freshness.status == .checkFailed, !freshness.isChecking, let checkedAt = freshness.checkedAt {
                detail += [L10n.string("Couldn't refresh"), age(of: checkedAt, now: now, locale: locale)]
            } else if let checkedAt = account.group.usageBlocks.compactMap(\.checkedAt).max(),
               now.timeIntervalSince(checkedAt) >= staleAfter {
                detail.append(age(of: checkedAt, now: now, locale: locale))
            }
            return MenuBarMenu.UsageAccount(
                harness: account.group.harnesses[0],
                line: account.name,
                help: ([[label, harnesses].joined(separator: " · ")] + windows.map {
                    limitLine($0.window, now: now, locale: locale, timeZone: timeZone)
                }).joined(separator: "\n"),
                detail: detail.joined(separator: " · ")
            )
        }
    }

    /// A reading's five-hour and weekly windows in a Usage line's words ("5h 72% left", "Weekly 41% left"); a
    /// reading with neither lists its windows by their own names. Settings › Harness Accounts says an account's
    /// limits in the same words.
    static func windowSummary(_ metrics: [AccountUsageMetric]) -> [(text: String, window: AccountLimitWindow)] {
        summaryWindows(metrics).map { (text: "\($0.name) \(leftText($0.window))", window: $0.window) }
    }

    /// When the windows `windowSummary` names reset, in its order and words ("5h 3:00 PM", "Weekly Dec 4,
    /// 9:00 AM"), a lone window's without its name. A window without a reset still to come is left out.
    static func windowResets(_ metrics: [AccountUsageMetric], now: Date = Date()) -> [String] {
        let resets = summaryWindows(metrics).compactMap { entry in
            entry.window.resetsAt.flatMap { $0 > now ? (name: entry.name, time: ProviderNoticeText.resetTime($0, now: now)) : nil }
        }
        return resets.count == 1 ? [resets[0].time] : resets.map { "\($0.name) \($0.time)" }
    }

    /// `windowResets` on one line ("Resets 5h 3:00 PM · Weekly Dec 4, 9:00 AM"); nil when none has a reset.
    static func windowResetSummary(_ metrics: [AccountUsageMetric], now: Date = Date()) -> String? {
        let resets = windowResets(metrics, now: now)
        return resets.isEmpty ? nil : L10n.format("Resets %@", resets.joined(separator: " · "))
    }

    private static func summaryWindows(_ metrics: [AccountUsageMetric]) -> [(name: String, window: AccountLimitWindow)] {
        summaryMetrics(metrics).map { (name: $0.name, window: AccountLimitWindow(metric: $0.metric)) }
    }

    /// The windows a summary names: the five-hour and weekly windows by their short names, or every
    /// window by its own name. Limits kept by peer model groups (Antigravity's "Gemini" and "Claude and
    /// GPT", each its own models' only pool) give one window a group, the one with the least left of
    /// its five-hour and weekly windows, named after the group ("Gemini Weekly"), so the summary
    /// leaves out no group's limit and stays short. Where one group is the general pool beside limits
    /// for one model (Codex's "codex" limit and "GPT-5.3-Codex-Spark"), that pool's windows speak for
    /// the account, as the Codex app's own summary does.
    static func summaryMetrics(_ metrics: [AccountUsageMetric]) -> [(name: String, metric: AccountUsageMetric)] {
        func named(_ metrics: [AccountUsageMetric]) -> [(kind: LimitWindowKind, metric: AccountUsageMetric)] {
            [LimitWindowKind.fiveHour, .weekly].compactMap { kind in
                metrics.first { windowKind(of: $0) == kind }.map { (kind, $0) }
            }
        }
        var groups: [String?] = []
        for metric in metrics where !groups.contains(metric.modelGroup) { groups.append(metric.modelGroup) }
        let general = generalGroup(of: metrics)
        guard groups.count > 1, general == nil else {
            let windows = named(general.map { group in metrics.filter { $0.modelGroup == group } } ?? metrics)
            return windows.isEmpty ? metrics.map { ($0.label, $0) } : windows.map { ($0.kind.title, $0.metric) }
        }
        return groups.flatMap { group -> [(name: String, metric: AccountUsageMetric)] in
            let members = metrics.filter { $0.modelGroup == group }
            guard let tightest = named(members).max(by: { ($0.metric.usedFraction ?? -1) < ($1.metric.usedFraction ?? -1) })
            else { return members.map { ($0.label, $0) } }
            return [(group.map { "\($0) \(tightest.kind.title)" } ?? tightest.kind.title, tightest.metric)]
        }
    }

    /// The group that is the general pool beside limits for one model: Codex's default limit
    /// (`codex:primary`, named "codex" once the account has others). Nil where the groups are peers.
    private static func generalGroup(of metrics: [AccountUsageMetric]) -> String? {
        metrics.first { $0.id.hasPrefix("codex:") }?.modelGroup
    }

    /// A reading older than this says its age on its line: an hour is a fifth of the shortest window.
    static let staleAfter: TimeInterval = 60 * 60

    /// The Codex app's "{remainingPercent} left" (`72% left`), "–" without a figure.
    static func leftText(_ window: AccountLimitWindow) -> String {
        window.remainingPercent.map { L10n.format("%lld%% left", Int64(min(max($0, 0), 100).rounded())) } ?? "–"
    }

    /// "11 hr. ago", as the account list's "Updated 11 hr. ago" says it.
    static func age(of date: Date, now: Date, locale: Locale) -> String {
        RelativeTime.ago(date, relativeTo: now, locale: locale)
    }

    /// Each account with a limit and its latest reading, named as a Usage line names it: the account
    /// in full, with a team's organization after it, as one address can be two accounts (a personal
    /// plan and a team's).
    private static func usageReadings(choices: [AccountChoice])
        -> [(name: String, group: AccountGroup, metrics: [AccountUsageMetric])] {
        AccountGroupProjection.groups(from: choices.filter { !$0.quotas.isEmpty }).compactMap { group in
            let latest = group.usageBlocks.max { ($0.checkedAt ?? .distantPast) < ($1.checkedAt ?? .distantPast) }
            guard let latest, !latest.metrics.isEmpty, !group.harnesses.isEmpty else { return nil }
            let label = group.identity.displayLabel
            let organization = group.choices.lazy.compactMap {
                AccountIdentityProjection.sharedOrganization($0.snapshot?.accountOrganization, of: label)
            }.first
            return (organization.map { "\(label) (\($0))" } ?? label, group, latest.metrics)
        }
    }

    /// The accounts with a limit as the Usage lines name them, for Settings › Usage and the Home band:
    /// the name, the address alone, the harness whose mark it shows, its windows and when they were read.
    static func limitAccounts(choices: [AccountChoice])
        -> [(id: String, name: String, address: String, harness: HarnessKind, metrics: [AccountUsageMetric],
             checkedAt: Date?)] {
        usageReadings(choices: choices).map { account in
            (account.group.id, account.name, account.group.identity.displayLabel, account.group.harnesses[0],
             account.metrics, account.group.usageBlocks.compactMap(\.checkedAt).max())
        }
    }

    /// Every account's name as the Usage lines write it, by the id of each of its choices
    /// (`AccountChoice.id`), so a session's requests are counted against the account it ran on.
    static func accountNames(choices: [AccountChoice]) -> [String: String] {
        var names: [String: String] = [:]
        for group in AccountGroupProjection.groups(from: choices) {
            // A login that names no account now is its own group, named after the account it last
            // signed in to, so its earlier requests stay with that account's.
            guard group.identity.isIdentified else {
                for choice in group.choices {
                    let organization = choice.knownLabel == nil ? nil
                        : AccountIdentityProjection.sharedOrganization(choice.knownOrganization, of: choice.title)
                    names[choice.id] = organization.map { "\(choice.title) (\($0))" } ?? choice.title
                }
                continue
            }
            let label = group.identity.displayLabel
            let organization = group.choices.lazy.compactMap {
                AccountIdentityProjection.sharedOrganization($0.snapshot?.accountOrganization, of: label)
            }.first
            for choice in group.choices { names[choice.id] = organization.map { "\(label) (\($0))" } ?? label }
        }
        return names
    }

    /// The windows with 10% or less left (`AccountLimitWindow.isNearlySpent`), in the Usage lines'
    /// words: the account's name, the window ("5h", "Weekly" or its own name, after its model group's
    /// name when it has one other than the general pool: "Claude and GPT Weekly") and the share left.
    static func nearlySpentWindows(choices: [AccountChoice]) -> [(account: String, window: String, remaining: String)] {
        usageReadings(choices: choices).flatMap { account in
            account.metrics.compactMap { metric -> (account: String, window: String, remaining: String)? in
                let window = AccountLimitWindow(metric: metric)
                guard window.remainingPercent != nil, window.isNearlySpent else { return nil }
                let kind = windowKind(of: metric)?.title
                let group = metric.modelGroup == generalGroup(of: account.metrics) ? nil : metric.modelGroup
                return (account.name, kind.map { title in group.map { "\($0) \(title)" } ?? title } ?? window.name,
                        remainingText(window))
            }
        }
    }

    /// The two windows a Usage line names, as the Codex tray names them (`dli`: "5h", "Weekly").
    enum LimitWindowKind: Equatable, Sendable {
        case fiveHour
        case weekly

        var title: String {
            switch self {
            case .fiveHour: L10n.string("5h")
            case .weekly: L10n.string("Weekly")
            }
        }
    }

    /// Which window a reading is, from the name Yardlet gave it when it read it ("5 hour limit",
    /// "7 day limit", in English or Korean, after a Codex limit's name). A Claude limit for one
    /// model only ("Opus · 7 day limit") is neither.
    static func windowKind(of metric: AccountUsageMetric) -> LimitWindowKind? {
        let parts = metric.label.components(separatedBy: " · ")
        if metric.id.hasPrefix("claude:"), parts.count > 1 { return nil }
        let window = parts.last ?? metric.label
        func named(_ key: String, _ count: Double) -> Bool {
            ([nil] + L10n.bundledLocalizations.map(Optional.some)).contains { (language: String?) in
                let format = language.map { L10n.string(key, languageCode: $0) } ?? L10n.string(key)
                return window == String(format: format, count)
            }
        }
        if named("%.0f hour limit", 5) { return .fiveHour }
        if named("%.0f day limit", 7) { return .weekly }
        return nil
    }

    /// Codex `uli`: the share left, rounded; "–" without a figure.
    static func remainingText(_ window: AccountLimitWindow) -> String {
        window.remainingPercent.map { "\(Int(min(max($0, 0), 100).rounded()))%" } ?? "–"
    }

    /// Codex `settings.usage.limits.trayCompactLabel` "{window} {remaining}", with
    /// `trayCompactLabelWithReset` "{label} · {reset}" when the window has a reset time. The window
    /// is named as Settings › Harness Accounts names it; the share left is rounded, "–" when unknown.
    static func limitLine(_ window: AccountLimitWindow, now: Date = Date(),
                          locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let label = "\(window.name) \(remainingText(window))"
        guard let resetsAt = window.resetsAt else { return label }
        return "\(label) · \(resetText(resetsAt, now: now, locale: locale, timeZone: timeZone))"
    }

    /// Codex `mli`: "now" once the time has passed, the time of day within a day, else the date.
    static func resetText(_ date: Date, now: Date = Date(), locale: Locale = .current,
                          timeZone: TimeZone = .current) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return RelativeTime.now(locale: locale) }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        if seconds < 24 * 60 * 60 {
            formatter.dateStyle = .none
            formatter.timeStyle = .short
        } else {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
        }
        return formatter.string(from: date)
    }
}

/// Settings › General › "Show in menu bar" (Codex `macMenuBarEnabled`): on unless turned off.
enum MenuBarPreference {
    static let key = "YardletShowInMenuBar"

    static func isShown(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
