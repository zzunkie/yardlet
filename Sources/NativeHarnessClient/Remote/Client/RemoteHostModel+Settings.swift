import Foundation
import YardletRemote

extension RemoteHostModel {
    func openSettings(section: String? = nil) {
        guard offersHostSettings else { return }
        requestedSettingsSection = section
        showsSettings = true
        settingsRequests += 1
        hostSummaryRead?.cancel()
        hostSummaryRead = nil
        Task { await readHostSettings() }
    }

    func closeSettings() {
        instructionsSaveTask?.cancel()
        instructionsSaveTask = nil
        if let changedHostInstructions {
            self.changedHostInstructions = nil
            unsavedInstructions = nil
            hostSettings?.instructions?.text = changedHostInstructions
            if commandError == changedInstructionsNotice { commandError = nil }
        } else if refusedInstructions != nil {
            if let instructionsHeld { hostSettings?.instructions?.text = instructionsHeld }
            forgetRefusedInstructions()
        } else if let unsavedInstructions, isConnected, !checksHostInstructions {
            Task { await saveHostInstructions(unsavedInstructions) }
        }
        showsSettings = false
        requestedSettingsSection = nil
        if offersHostSettings, isConnected, hostSummaryFollowers == 0 {
            requestInOrder(.hostSettings(watching: false))
        }
    }

    static let hostSummaryReadDelay: Duration = .seconds(30)

    func followHostSummary() {
        hostSummaryFollowers += 1
        guard hostSummaryFollowers == 1 else { return }
        watchingHostAccountsCount += 1
        hostSummaryFollowTask = Task { [weak self] in
            await self?.loadHostAccounts()
            guard let self, !Task.isCancelled, hostSummaryFollowers > 0 else { return }
            await readHostSettings()
        }
    }

    func unfollowHostSummary() {
        guard hostSummaryFollowers > 0 else { return }
        hostSummaryFollowers -= 1
        guard hostSummaryFollowers == 0 else { return }
        cancelHostSummaryReads()
        unwatchHostAccounts()
        if offersHostSettings, isConnected, !showsSettings {
            requestInOrder(.hostSettings(watching: false))
        }
    }

    func cancelHostSummaryReads() {
        hostSummaryFollowTask?.cancel()
        hostSummaryFollowTask = nil
        hostSummaryRead?.cancel()
        hostSummaryRead = nil
    }

    func readHostSummaryLater() {
        guard hostSummaryRead == nil else { return }
        hostSummaryRead = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.hostSummaryReadDelay)
            guard let self, !Task.isCancelled, hostSummaryFollowers > 0 else { return }
            hostSummaryRead = nil
            await readHostSettings()
        }
    }

    var hostUsageOverview: TokenUsageOverview? {
        hostSettings?.usage.map { RemoteHostSettingsProjection.tokenUsageOverview($0) }
    }

    var hostUsageToday: String? {
        hostUsageOverview?.days.last.map { TokenUsageFormat.today($0.amount) }
    }

    var hostUsageItems: [SidebarAccountMenu.Item] {
        SidebarAccountMenu.make(settingsSections: hostSettingsSections, usage: remoteConnections.usageLines(),
                                usageToday: hostUsageToday).items.filter {
            switch $0.destination {
            case .usage, .accountUsage, .settingsSection(.usage): true
            default: false
            }
        }
    }

    var hostSettingsSections: [SettingsSection] {
        guard offersHostSettings else { return [] }
        return RemoteHostSettingsProjection.availableSections(hostSettings, offersAccounts: offersHostAccounts)
    }

    func readHostSettings() async {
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
                requestInOrder(.hostSettings(watching: true)) { continuation.resume(returning: $0) }
            }
            guard offersHostSettings else { return }
            if answer.ok, let page = answer.settingsPage {
                take(page)
            } else if !answer.ok, answer.error != Self.notConnected {
                commandError = Self.message(for: answer.error, host: name)
            }
        } while dirtyHostSettings && isConnected
        if !showsSettings, hostSummaryFollowers == 0, isConnected {
            requestInOrder(.hostSettings(watching: false))
        }
    }

    @discardableResult
    func setHostSetting(_ id: String, value: String, confirmed: Bool = false) async -> Bool {
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.setHostSetting(setting: id, value: value, confirmed: confirmed)) {
                continuation.resume(returning: $0)
            }
        }
        if answer.ok, let page = answer.settingsPage {
            take(page)
            return true
        }
        commandError = Self.message(for: answer.error, host: name)
        return false
    }

    private func forgetRefusedInstructions() {
        if let refusedInstructions, commandError == refusedInstructions.reason { commandError = nil }
        refusedInstructions = nil
    }

    func take(_ page: RemoteHostSettings) {
        var page = page
        let earlier = instructionsHeld
        instructionsHeld = page.instructions?.text
        if let refusedInstructions, let earlier, let onHost = instructionsHeld, onHost != earlier,
           onHost != refusedInstructions.text {
            forgetRefusedInstructions()
            unsavedInstructions = refusedInstructions.text
            changedHostInstructions = onHost
        }
        if let unsavedInstructions, let onHost = page.instructions?.text {
            checkHostInstructions(onHost, unsaved: unsavedInstructions)
            page.instructions?.text = unsavedInstructions
        } else if let refusedInstructions, page.instructions != nil {
            page.instructions?.text = refusedInstructions.text
            if showsSettings, commandError != refusedInstructions.reason { commandError = refusedInstructions.reason }
        }
        if hostSettings != page { hostSettings = page }
    }

    var awayInstructionsNote: String? {
        guard !isConnected, hostSettings?.writable == true else { return nil }
        return L10n.format("%@ isn't connected now. What you write here is saved there once it is back, but is lost if Yardlet quits before that.",
                           name)
    }

    private var changedInstructionsNotice: String {
        L10n.format(
            "The instructions on %@ were changed in the meantime. Edit the text here to save yours, or close settings to keep the others.",
            name)
    }

    private func checkHostInstructions(_ onHost: String, unsaved: String) {
        let isKnown = changedHostInstructions != nil
        if checksHostInstructions {
            checksHostInstructions = false
            if instructionsOnHost.isEmpty || onHost == unsaved || instructionsOnHost.contains(onHost) {
                scheduleHostInstructionsSave(unsaved)
            } else {
                changedHostInstructions = onHost
            }
        } else if changedHostInstructions != nil {
            changedHostInstructions = onHost
        }
        guard changedHostInstructions != nil, showsSettings || !isKnown else { return }
        commandError = changedInstructionsNotice
    }

    @discardableResult
    func saveHostInstructions(_ text: String) async -> Bool {
        if unsavedInstructions != nil { instructionsOnHost.insert(text) }
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.saveHostInstructions(text: text)) {
                continuation.resume(returning: $0)
            }
        }
        return instructionsWereAnswered(text, answer)
    }

    func instructionsWereAnswered(_ text: String, _ answer: RemoteResponse) -> Bool {
        let reason = Self.message(for: answer.error, host: name)
        if answer.ok { refusedInstructions = nil }
        if unsavedInstructions == text, !Self.mayTakeLater(answer) {
            unsavedInstructions = nil
            if !answer.ok { refusedInstructions = (text, reason) }
        }
        if answer.ok, let page = answer.settingsPage {
            take(page)
            return true
        }
        commandError = reason
        return false
    }

    private static func mayTakeLater(_ answer: RemoteResponse) -> Bool {
        guard let code = answer.error?.code else { return false }
        return [.unavailable, .busy, .rateLimited].contains(code)
    }

    func resumeHostInstructionsSave() {
        guard offersHostSettings, unsavedInstructions != nil, changedHostInstructions == nil else { return }
        checksHostInstructions = true
        Task { await readHostSettings() }
    }

    func scheduleHostInstructionsSave(_ text: String) {
        if let changedHostInstructions {
            instructionsOnHost = [changedHostInstructions]
            self.changedHostInstructions = nil
            commandError = nil
        } else if unsavedInstructions == nil,
                  let shown = refusedInstructions == nil ? hostSettings?.instructions?.text : instructionsHeld {
            instructionsOnHost = [shown]
        }
        forgetRefusedInstructions()
        if !isConnected { checksHostInstructions = true }
        unsavedInstructions = text
        hostSettings?.instructions?.text = text
        instructionsSaveTask?.cancel()
        instructionsSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            guard self.checksHostInstructions else { return _ = await self.saveHostInstructions(text) }
            await self.readHostSettings()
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
            take(page)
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
