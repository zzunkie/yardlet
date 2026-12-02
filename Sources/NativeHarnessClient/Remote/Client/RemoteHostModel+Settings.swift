import Foundation
import YardletRemote

extension RemoteHostModel {
    /// Opens the host's Settings sheet in this remote window, optionally on `section`.
    func openSettings(section: String? = nil) {
        guard offersHostSettings else { return }
        requestedSettingsSection = section
        showsSettings = true
        Task { await readHostSettings(watching: true) }
    }

    /// Closes the host's Settings sheet and stops following host settings changes.
    func closeSettings() {
        instructionsSaveTask?.cancel()
        instructionsSaveTask = nil
        showsSettings = false
        requestedSettingsSection = nil
        // A window still showing the host's usage keeps following its Settings.
        if offersHostSettings, isConnected, hostSummaryFollowers == 0 {
            requestInOrder(.hostSettings(watching: false))
        }
    }

    /// How long a change the host reports waits before the usage it changed is read again, while only the sidebar's
    /// footer and the home follow it: a running turn changes the count often, and these show it at a glance.
    static let hostSummaryReadDelay: Duration = .seconds(30)

    /// A window that shows the host's usage and accounts outside the Settings sheet starts following them: read once
    /// now, then again as the host says they changed (`hostSettingsChanged`, `hostAccountsChanged`), never on a timer.
    func followHostSummary() {
        hostSummaryFollowers += 1
        guard hostSummaryFollowers == 1 else { return }
        Task {
            await watchHostAccounts()
            await readHostSettings(watching: true)
        }
    }

    /// The last such window closed: the host stops sending changes nobody shows.
    func unfollowHostSummary() {
        guard hostSummaryFollowers > 0 else { return }
        hostSummaryFollowers -= 1
        guard hostSummaryFollowers == 0 else { return }
        hostSummaryRead?.cancel()
        hostSummaryRead = nil
        unwatchHostAccounts()
        if offersHostSettings, isConnected, !showsSettings {
            requestInOrder(.hostSettings(watching: false))
        }
    }

    /// Reads the host's Settings once a change has waited `hostSummaryReadDelay`, the changes meanwhile with it.
    func readHostSummaryLater() {
        guard hostSummaryRead == nil else { return }
        hostSummaryRead = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.hostSummaryReadDelay)
            guard let self, !Task.isCancelled else { return }
            hostSummaryRead = nil
            await readHostSettings(watching: true)
        }
    }

    /// The host's usage as Settings › Usage draws it, while the host counts it; nil before it is read or while it
    /// does not count.
    var hostUsageOverview: TokenUsageOverview? {
        hostSettings?.usage.map { RemoteHostSettingsProjection.tokenUsageOverview($0) }
    }

    /// Today's tokens on the host, as the local footer's Usage heading names this Mac's (`TokenUsageCenter.todayLine`).
    var hostUsageToday: String? {
        hostUsageOverview?.days.last.map { TokenUsageFormat.today($0.amount) }
    }

    /// The Settings sections the host's sheet offers (`RemoteHostSettingsProjection.availableSections`).
    var hostSettingsSections: [SettingsSection] {
        guard offersHostSettings else { return [] }
        return RemoteHostSettingsProjection.availableSections(hostSettings, offersAccounts: offersHostAccounts)
    }

    /// The footer menu's Usage section for the host, as the local account menu lists this Mac's
    /// (`SidebarAccountMenu.make`): today's count, then a line per account with a reading, or one Usage item. Adding an
    /// account is the host's, so the section leaves it out.
    var hostUsageMenuItems: [SidebarAccountMenu.Item] {
        SidebarAccountMenu.make(settingsSections: hostSettingsSections, usage: remoteConnections.usageLines(),
                                usageToday: hostUsageToday).items.filter {
            switch $0.destination {
            case .usage, .accountUsage, .settingsSection(.usage): true
            default: false
            }
        }
    }

    /// Opens the host's Settings on what a Usage line names: Settings › Usage for today's count, Settings › Harness
    /// Accounts for an account.
    func openSettings(for destination: SidebarAccountMenu.Destination) {
        switch destination {
        case let .settingsSection(section): openSettings(section: section.rawValue)
        case .usage, .accountUsage, .addAccount: openSettings(section: SettingsSection.accounts.rawValue)
        default: openSettings()
        }
    }

    /// Reads the host's Settings values and watches for changes while the sheet is open.
    func readHostSettings(watching: Bool = true) async {
        guard offersHostSettings, isConnected else { return }
        guard !readingHostSettings else {
            dirtyHostSettings = true
            return
        }
        readingHostSettings = true
        defer { readingHostSettings = false }
        repeat {
            dirtyHostSettings = false
            let answer: RemoteResponse = await withCheckedContinuation { continuation in
                requestInOrder(.hostSettings(watching: watching)) { continuation.resume(returning: $0) }
            }
            guard offersHostSettings else { return }
            if answer.ok, let page = answer.settingsPage, hostSettings != page {
                hostSettings = page
            } else if !answer.ok {
                commandError = Self.message(for: answer.error, host: name)
            }
        } while dirtyHostSettings && isConnected
    }

    @discardableResult
    func setHostSetting(_ id: String, value: String, confirmed: Bool = false) async -> Bool {
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.setHostSetting(setting: id, value: value, confirmed: confirmed)) {
                continuation.resume(returning: $0)
            }
        }
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name)
        return false
    }

    @discardableResult
    func saveHostInstructions(_ text: String) async -> Bool {
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.saveHostInstructions(text: text)) {
                continuation.resume(returning: $0)
            }
        }
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name)
        return false
    }

    func scheduleHostInstructionsSave(_ text: String) {
        hostSettings?.instructions?.text = text
        instructionsSaveTask?.cancel()
        instructionsSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            _ = await self.saveHostInstructions(text)
        }
    }

    @discardableResult
    func performHostCLIUpdate(action: String, harness: String? = nil) async -> Bool {
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.hostCLIUpdate(action: action, harness: harness)) {
                continuation.resume(returning: $0)
            }
        }
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name)
        return false
    }

    func hostSettingValue(_ setting: YardletSetting) -> String {
        if let value = hostSettings?.values[setting.id] {
            return value
        }
        switch setting.storage {
        case let .flag(_, defaultValue):
            return defaultValue ? YardletSetting.on : YardletSetting.off
        case let .choice(_, defaultValue):
            return defaultValue
        case .app:
            return YardletSetting.off
        }
    }
}

@MainActor
enum RemoteHostSettingsProjection {
    struct Confirmation: Identifiable, Equatable {
        let settingID: String
        let title: String
        let message: String
        let value: String
        var id: String { settingID + ":" + value }
    }

    /// With `hostAccounts` (§15.37) the host's Accounts, Harnesses and Connectors sections show too.
    static func availableSections(_ settings: RemoteHostSettings?, offersAccounts: Bool = false) -> [SettingsSection] {
        SettingsSection.available(
            hasAccounts: offersAccounts,
            hasConnectors: offersAccounts,
            hasVault: false,
            hasRemote: false,
            hasCLIUpdates: settings?.cliUpdates != nil,
            hasInstructions: settings?.instructions != nil,
            hasUsage: settings?.usage != nil
        ).filter { $0 != .appearance && $0 != .keyboardShortcuts && $0 != .notifications }
    }

    /// The rows of General or Browser the host sent values for, less the ones another row draws under itself. The
    /// section is this Mac's: a host that keeps a setting in another section sends it by its id all the same.
    static func rows(in section: SettingsSection, _ settings: RemoteHostSettings?) -> [YardletSetting] {
        YardletSettingCatalog.all.filter { setting in
            setting.section == section
                && setting.shownWhileOn.flatMap(YardletSettingCatalog.setting)?.section != section
                && settings?.values[setting.id] != nil
        }
    }

    static func usageRows(_ settings: RemoteHostSettings?) -> [YardletSetting] {
        YardletSettingCatalog.all.filter { setting in
            setting.section == .usage && settings?.values[setting.id] != nil
        }
    }

    static func confirmation(for setting: YardletSetting, from current: String, to value: String) -> Confirmation? {
        guard setting.asksEveryTime, current != value else { return nil }
        return Confirmation(
            settingID: setting.id,
            title: AppModel.settingCardTitle(setting),
            message: AppModel.settingCardDetail(setting, from: current, to: value),
            value: value
        )
    }

    static func permissionNote(hostName: String) -> String {
        L10n.format("To change settings here, allow it in %@'s Settings › Remote › Paired devices.", hostName)
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    nonisolated static func tokenUsageOverview(_ usage: RemoteHostSettings.Usage?) -> TokenUsageOverview {
        guard let usage else {
            return TokenUsageOverview(days: [], limits: [], updatedAt: Date())
        }
        let days = usage.days.map {
            TokenUsageDay(start: Date(timeIntervalSince1970: Double($0.start) / 1000), amount: decodeAmount($0.amount))
        }
        let limits = usage.limits.map { line -> TokenUsageLimitLine in
            let harness = HarnessKind(rawValue: line.harness)
            let windows = line.windows.map { window in
                AccountUsageMetric(
                    id: window.id,
                    label: window.label,
                    usedFraction: window.usedFraction,
                    detail: window.detail,
                    resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                    evidence: UsageEvidenceKind(rawValue: window.evidence) ?? .notExposed,
                    windowMinutes: window.windowMinutes,
                    model: window.model
                )
            }
            let runsOutAt = line.runsOutAt.mapValues { Date(timeIntervalSince1970: Double($0) / 1000) }
            return TokenUsageLimitLine(
                id: line.id,
                account: line.account,
                address: line.address,
                harness: harness,
                windows: windows,
                runsOutAt: runsOutAt
            )
        }
        let rowsByRangeAndGroup = usage.rows
        return TokenUsageOverview(
            days: days,
            limits: limits,
            updatedAt: Date(timeIntervalSince1970: Double(usage.updatedAt) / 1000),
            rows: { range, grouping in
                (rowsByRangeAndGroup[range.rawValue]?[grouping.rawValue] ?? []).map { row in
                    TokenUsageRow(
                        id: row.id,
                        title: row.title,
                        detail: row.detail,
                        harness: row.harness.map(HarnessKind.init(rawValue:)),
                        amount: decodeAmount(row.amount)
                    )
                }
            }
        )
    }

    nonisolated private static func decodeAmount(_ amount: RemoteHostSettings.Usage.Amount) -> TokenUsageAmount {
        var kindCost: [TokenUsageKind: Double] = [:]
        for (raw, cost) in amount.kindCost {
            let kind: TokenUsageKind? = switch raw {
            case "cacheRead": .cacheRead
            case "freshInput": .freshInput
            case "cacheWrite": .cacheWrite
            case "output": .output
            default: nil
            }
            if let kind { kindCost[kind] = cost }
        }
        return TokenUsageAmount(
            freshInput: amount.freshInput,
            cacheWrite: amount.cacheWrite,
            cacheRead: amount.cacheRead,
            output: amount.output,
            requests: amount.requests,
            kindCost: kindCost
        )
    }
}
