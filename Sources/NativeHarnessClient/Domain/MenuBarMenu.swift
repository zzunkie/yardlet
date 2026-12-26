import Foundation

struct MenuBarMenu: Equatable, Sendable {
    enum SectionKind: String, CaseIterable, Sendable {
        case running
        case unread
        case pinned
        case recent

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
        let title: String
        let subtitle: String
        var status: SidebarTaskStatus? = nil
        var remoteTask: RemoteTaskReveal? = nil
    }

    struct Section: Equatable, Sendable {
        let kind: SectionKind
        let rows: [TaskRow]
        let more: [TaskRow]
    }

    struct UsageAccount: Equatable, Sendable {
        let harness: HarnessKind
        let line: String
        let help: String
        var detail: String = ""
        var resets: String? = nil
    }

    enum UpdateLine: Equatable, Sendable {
        case ready(build: String?)
        case waiting

        var title: String {
            switch self {
            case .ready: L10n.string("Restart to update")
            case .waiting: L10n.string("Waiting to Update")
            }
        }

        var help: String {
            switch self {
            case let .ready(build): [title, build].compactMap { $0 }.joined(separator: " · ")
            case .waiting: L10n.string("Yardlet installs the update and restarts once no task is running.")
            }
        }
    }

    var sections: [Section] = []
    var usage: [UsageAccount] = []
    var usageToday: String?
    var update: UpdateLine?
    var keepsScreenAwake = false
    var screenAwakePausedForBattery = false
    var keepsAwakeWithLidClosed = false
    var lidAwakePause: LidAwakePause?

    static let empty = MenuBarMenu()
}

enum LidAwakePause: Equatable, Sendable {
    case battery
    case heat
}

enum MenuBarMenuProjection {
    static let rowsPerSection = 3
    static let titleLimit = 35

    struct RemoteHostTasks {
        let hostID: String
        let hostName: String
        let sessions: [SessionRecord]
        let details: [UUID: TaskAttentionDetail]
        let place: (SessionRecord) -> String
    }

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

    static func menuTitle(_ title: String) -> String {
        let characters = Array(title)
        guard characters.count > titleLimit else { return title }
        let kept = String(characters.prefix(titleLimit - 1))
        return kept.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) + "…"
    }

    static func usage(choices: [AccountChoice], status: (AccountChoice) -> AccountReadingStatus? = { _ in nil },
                      isChecking: (AccountChoice) -> Bool = { _ in false }, now: Date = Date(),
                      locale: Locale = .current, timeZone: TimeZone = .current) -> [MenuBarMenu.UsageAccount] {
        usageReadings(choices: choices).map { account in
            let label = account.group.identity.displayLabel
            let windows = account.metrics.map { (kind: windowKind(of: $0), window: AccountLimitWindow(metric: $0)) }
            var parts = windowSummary(account.metrics).map(\.text)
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
                detail: detail.joined(separator: " · "),
                resets: windowResetSummary(account.metrics, now: now)
            )
        }
    }

    static func windowSummary(_ metrics: [AccountUsageMetric]) -> [(text: String, window: AccountLimitWindow)] {
        summaryWindows(metrics).map { (text: "\($0.name) \(leftText($0.window))", window: $0.window) }
    }

    static func windowResets(_ metrics: [AccountUsageMetric], now: Date = Date()) -> [String] {
        let resets = summaryWindows(metrics).compactMap { entry in
            entry.window.resetsAt.flatMap { $0 > now ? (name: entry.name, time: ProviderNoticeText.resetTime($0, now: now)) : nil }
        }
        return resets.count == 1 ? [resets[0].time] : resets.map { "\($0.name) \($0.time)" }
    }

    static func windowResetSummary(_ metrics: [AccountUsageMetric], now: Date = Date()) -> String? {
        let resets = windowResets(metrics, now: now)
        return resets.isEmpty ? nil : L10n.format("Resets %@", resets.joined(separator: " · "))
    }

    private static func summaryWindows(_ metrics: [AccountUsageMetric]) -> [(name: String, window: AccountLimitWindow)] {
        summaryMetrics(metrics).map { (name: $0.name, window: AccountLimitWindow(metric: $0.metric)) }
    }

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

    private static func generalGroup(of metrics: [AccountUsageMetric]) -> String? {
        metrics.first { $0.id.hasPrefix("codex:") }?.modelGroup
    }

    static let staleAfter: TimeInterval = 60 * 60

    static func leftText(_ window: AccountLimitWindow) -> String {
        window.remainingPercent.map { L10n.format("%lld%% left", Int64(min(max($0, 0), 100).rounded())) } ?? "–"
    }

    static func age(of date: Date, now: Date, locale: Locale) -> String {
        RelativeTime.ago(date, relativeTo: now, locale: locale)
    }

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

    static func limitAccounts(choices: [AccountChoice])
        -> [(id: String, name: String, address: String, harness: HarnessKind, metrics: [AccountUsageMetric],
             checkedAt: Date?)] {
        usageReadings(choices: choices).map { account in
            (account.group.id, account.name, account.group.identity.displayLabel, account.group.harnesses[0],
             account.metrics, account.group.usageBlocks.compactMap(\.checkedAt).max())
        }
    }

    static func accountNames(choices: [AccountChoice]) -> [String: String] {
        var names: [String: String] = [:]
        for group in AccountGroupProjection.groups(from: choices) {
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

    static func remainingText(_ window: AccountLimitWindow) -> String {
        window.remainingPercent.map { "\(Int(min(max($0, 0), 100).rounded()))%" } ?? "–"
    }

    static func limitLine(_ window: AccountLimitWindow, now: Date = Date(),
                          locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let label = "\(window.name) \(remainingText(window))"
        guard let resetsAt = window.resetsAt else { return label }
        return "\(label) · \(resetText(resetsAt, now: now, locale: locale, timeZone: timeZone))"
    }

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

enum MenuBarPreference {
    static let key = "YardletShowInMenuBar"

    static func isShown(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
