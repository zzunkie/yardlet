import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteHostSettingsPane {
    var view: Grid { frame.view }
    private let model: RemoteHostModel
    private let log: QAEventLog
    private let windowHandle: @MainActor () -> UInt64
    private let frame: SettingsPageFrame
    private let permission = SettingsGroup.text("")
    private let problem = SettingsGroup.text("")
    private let navigation: SettingsNavigation
    private let waiting = StackPanel()
    private let ring = ConversationStyle.spinner()
    private var again = Button()
    private var section = SettingsSection.general
    private var wanted: SettingsSection?
    private var drawn: SettingsSection?
    private var waitsAt: SettingsSection?
    private var pages: [SettingsSection: Page] = [:]
    private var isShown = false
    private var watchesAccounts = false
    private var generation = 0
    private lazy var accounts = HarnessAccountSettings(host: model, log: log)
    private lazy var connectors = ConnectorSettings(host: model, windowHandle: windowHandle)
    private lazy var harnesses: HarnessSettings = {
        let page = HarnessSettings(host: model, log: log)
        page.onShowAccounts = { [weak self] in
            self?.frame.standStill()
            self?.openAccounts(of: $0)
        }
        return page
    }()

    private struct Page {
        var page: SettingsPage
        var settings: [String]
        var refresh: @MainActor () -> Void
        var places: @MainActor () -> [String: FrameworkElement]
    }

    init(model: RemoteHostModel, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        self.log = log
        self.windowHandle = windowHandle
        frame = SettingsPageFrame(notes: [permission, problem])
        for words in [permission, problem] {
            words.margin = Thickness(left: 0, top: 0, right: 0, bottom: SettingsStyle.headerSpacing)
            words.visibility = .collapsed
        }
        problem.foreground = ComposerParts.orange.brush
        ring.horizontalAlignment = .left
        waiting.spacing = 8
        waiting.horizontalAlignment = .left
        let doors = Doors()
        navigation = SettingsNavigation(sections: Self.sections(of: model), section: .general) { doors.items() }
        doors.items = { [weak self] in self?.searchItems ?? [] }
        navigation.onOpen = { [weak self] in self?.open($0) }
        again = ConversationStyle.grayButton(L10n.string("Try again")) { [weak self] in self?.readAgain() }
        again.visibility = .collapsed
        waiting.children.append(again)
        waiting.children.append(ring)
        frame.add(navigation)
    }

    private final class Doors {
        var items: @MainActor () -> [SettingsSearchItem] = { [] }
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        again.visibility = .collapsed
        model.commandError = nil
        model.openSettings()
        follow()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        watchAccounts(false)
        model.closeSettings()
    }

    func open(_ section: SettingsSection) {
        wanted = section
        if isShown { follow() }
    }

    func openAccounts(of harness: HarnessKind?) {
        accounts.reveal(harness, adding: false)
        open(.accounts)
    }

    func focusSearch() { navigation.focusSearch() }

    private func watchAccounts(_ watches: Bool) {
        guard watches != watchesAccounts else { return }
        watchesAccounts = watches
        Task { [model] in
            if watches { await model.watchHostAccounts() } else { model.unwatchHostAccounts() }
        }
    }

    private func open(_ destination: SettingsDestination) {
        guard let settings = model.hostSettings, Self.sections(of: model).contains(destination.section) else { return }
        draw(destination.section, settings)
        if destination.section == .accounts { accounts.makeVisible(destination.anchor) }
        let place = destination.anchor.flatMap { pages[destination.section]?.places()[$0] }
        guard destination.section == .connectors else { return frame.point(at: place, named: destination.anchor) }
        connectors.whenRowsAreMade { [weak self] in
            if self?.drawn == .connectors { self?.frame.point(at: place, named: destination.anchor) }
        }
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let (settings, refusal, sections, isReading, _, _) = withObservationTracking {
            (model.hostSettings, model.commandError, Self.sections(of: model),
             model.hostSettings == nil && model.readingHostSettings, model.name,
             model.isConnected)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        Self.show(refusal, in: problem)
        frame.name(model.name)
        navigation.offer(sections)
        guard let settings else {
            drawn = nil
            Self.show(nil, in: permission)
            navigation.choose(section)
            showWaiting(isRefused: refusal != nil && model.isConnected && !isReading)
            guard waitsAt != section else { return }
            waitsAt = section
            frame.show(section, page: SettingsPage(body: waiting))
            return
        }
        waitsAt = nil
        let next = wanted.flatMap { sections.contains($0) ? $0 : nil } ?? (sections.contains(section) ? section : .general)
        wanted = nil
        let held = KeptKeyboard(in: waiting)
        draw(next, settings)
        if held != nil { navigation.focusSection() }
    }

    private func showWaiting(isRefused: Bool) {
        if isRefused { again.visibility = .visible }
        PressUnderWay.show(!isRefused, on: again)
        ring.visibility = isRefused ? .collapsed : .visible
    }

    private func readAgain() {
        guard !model.readingHostSettings else { return }
        model.commandError = nil
        Task { [model] in await model.readHostSettings() }
    }

    private static func show(_ words: String?, in block: TextBlock) {
        WholeWords.show(words ?? "", in: block)
        block.visibility = words == nil ? .collapsed : .visible
    }

    private static func sections(of model: RemoteHostModel) -> [SettingsSection] {
        model.hostSettingsSections.filter { section in
            switch section {
            case .instructions, .cliUpdates, .accounts, .harnesses, .connectors, .usage: true
            case .general, .browser: model.hostSettings == nil || !rows(in: section, of: model).isEmpty
            default: false
            }
        }
    }

    private static func rows(in section: SettingsSection, of model: RemoteHostModel) -> [YardletSetting] {
        YardletSettingCatalog.withChoices(RemoteHostSettingsProjection.rows(in: section, model.hostSettings)) {
            model.hostSettings?.values[$0.id] != nil
        }
    }

    private func draw(_ section: SettingsSection, _ settings: RemoteHostSettings) {
        self.section = section
        let hasOwnNote = section.isConnectionSection || section == .connectors
        watchAccounts(hasOwnNote)
        Self.show(settings.writable || hasOwnNote ? nil
            : RemoteHostSettingsProjection.permissionNote(hostName: model.name), in: permission)
        let rows = Self.rows(in: section, of: model)
        let ids = rows.map(\.id) + (settings.instructions?.hasEvaluation == true ? ["evaluation"] : [])
        let keepsPlace = drawn == section
        if pages[section]?.settings != ids {
            pages[section] = page(section, rows, ids)
            drawn = nil
        }
        guard let page = pages[section] else { return }
        page.refresh()
        guard drawn != section else { return }
        drawn = section
        navigation.choose(section)
        frame.show(section, page: page.page, keepsPlace: keepsPlace)
        log.write("host settings section: \(section.rawValue), \(rows.count) rows")
    }

    private func page(_ section: SettingsSection, _ rows: [YardletSetting], _ ids: [String]) -> Page {
        switch section {
        case .instructions:
            let page = YardletInstructionsSettings(instructions)
            return Page(page: SettingsPage(body: page.view), settings: ids, refresh: { page.refresh() }, places: { page.places })
        case .cliUpdates:
            let page = CLIUpdateSettings(source: updates, rows: source, log: log)
            return Page(page: SettingsPage(body: page.view), settings: ids, refresh: {}, places: { page.places })
        case .accounts:
            return Page(page: accounts.page, settings: ids, refresh: {}, places: { [accounts] in accounts.places })
        case .harnesses:
            return Page(page: harnesses.page, settings: ids, refresh: {}, places: { [:] })
        case .connectors:
            return Page(page: SettingsPage(body: connectors.view), settings: ids, refresh: {}, places: { [connectors] in connectors.places })
        case .usage:
            let page = TokenUsageSettings(source: usage, rows: source, log: log)
            return Page(page: SettingsPage(body: page.view), settings: ids, refresh: { page.refresh() }, places: { page.places })
        default:
            return catalogPage(section, rows, ids)
        }
    }

    private func catalogPage(_ section: SettingsSection, _ rows: [YardletSetting], _ ids: [String]) -> Page {
        let panel = StackPanel()
        var groups: [CatalogSettingRows] = []
        let parts = section == .general
            ? GeneralSettingsGroup.allCases.map { group in (group.title, rows.filter { $0.generalGroup == group }) }
            : [("", rows)]
        for (title, members) in parts where !members.isEmpty {
            if !title.isEmpty { panel.children.append(SettingsGroup.groupTitle(title, isFirst: groups.isEmpty)) }
            let group = CatalogSettingRows(members, log: log, source: source)
            panel.children.append(group.view)
            groups.append(group)
        }
        return Page(page: SettingsPage(body: panel), settings: ids, refresh: { [weak self] in
            for group in groups { group.refresh() }
            self?.note(in: groups)
        }, places: {
            groups.reduce(into: [:]) { places, group in places.merge(group.places) { first, _ in first } }
        })
    }

    private func note(in groups: [CatalogSettingRows]) {
        let hidesKeys = isKeyHidingFixed ? RemoteHostSettings.keyHidingNote(model.hostSettings) : nil
        let isLidOn = model.hostSettingValue(.keepWorkingWithLidClosed) == YardletSetting.on
        let lid: String? = switch (isLidOn, model.hostSettings?.lidHelperStatus) {
        case (true, "needsApproval"?): L10n.string("Allow Yardlet in the background in System Settings")
        case (true, "off"?): L10n.string("macOS did not add Yardlet's helper")
        case (true, "unavailable"?): L10n.string("Not available in this copy of Yardlet")
        default: nil
        }
        for group in groups {
            group.note(hidesKeys, for: .hideKeysAndTokens)
            group.note(lid, for: .keepWorkingWithLidClosed)
        }
    }

    private var isWritable: Bool { model.hostSettings?.writable == true }
    private var isKeyHidingFixed: Bool { model.hostSettings?.credentialHidingAllowedBuild != true }

    private var source: SettingRowSource {
        SettingRowSource(value: { [weak self] in self?.value($0) }, set: { [weak self] setting, value in
            guard let self else { return "" }
            return await self.set(setting, to: value)
        }, isEditable: { [weak self] setting in
            guard let self, self.isWritable else { return false }
            return setting.id != YardletSetting.hideKeysAndTokens.id || !self.isKeyHidingFixed
        }, isReached: { [weak self] in self?.model.isConnected == true })
    }

    private func value(_ setting: YardletSetting) -> String? {
        if let parent = setting.shownWhileOn.flatMap(YardletSettingCatalog.setting), parent.section == setting.section,
           model.hostSettingValue(parent) != YardletSetting.on { return nil }
        return model.hostSettings?.values[setting.id]
    }

    private func set(_ setting: YardletSetting, to value: String) async -> String? {
        guard isWritable else { return "" }
        let current = model.hostSettingValue(setting)
        model.commandError = nil
        let question = RemoteHostSettingsProjection.confirmation(for: setting, from: current, to: value)
        if let question, await !confirms(question) { return "" }
        return await model.setHostSetting(setting.id, value: value, confirmed: question != nil) ? nil : Self.takeRefusal(of: model)
    }

    static func takeRefusal(of model: RemoteHostModel) -> String {
        defer { model.commandError = nil }
        return model.commandError ?? ""
    }

    private func confirms(_ question: RemoteHostSettingsProjection.Confirmation) async -> Bool {
        let dialog = AccountDialogs.dialog(title: question.title, in: view)
        dialog.content = AccountDialogs.words(question.message)
        dialog.primaryButtonText = L10n.string("Change")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        return (try? await dialog.showAsync()?.get()) == .primary
    }

    private var instructions: YardletInstructionsSettings.Source {
        var source = YardletInstructionsSettings.Source(
            state: { [model] in Self.instructions(of: model) },
            setEnabled: { [weak self] in self?.change(.yardletInstructions, to: $0) },
            setText: { [model] in model.scheduleHostInstructionsSave($0) })
        if model.hostSettings?.instructions?.hasEvaluation == true {
            source.setEvaluates = { [weak self] in self?.change(.dailyEvaluation, to: $0) }
        }
        return source
    }

    private func change(_ setting: YardletSetting, to isOn: Bool) {
        Task {
            let refusal = await set(setting, to: isOn ? YardletSetting.on : YardletSetting.off) ?? ""
            if !refusal.isEmpty { model.commandError = refusal }
            pages[.instructions]?.refresh()
        }
    }

    private static func instructions(of model: RemoteHostModel) -> YardletInstructionsSettings.Shown {
        let state = model.hostSettings?.instructions
        return YardletInstructionsSettings.Shown(
            isEnabled: model.hostSettingValue(.yardletInstructions) == YardletSetting.on, text: state?.text ?? "",
            evaluates: model.hostSettingValue(.dailyEvaluation) == YardletSetting.on,
            lastRunAt: state?.lastEvaluationAt.map(RemoteHostSettingsProjection.date),
            isEditable: model.hostSettings?.writable == true, note: model.awayInstructionsNote)
    }

    private var updates: CLIUpdateSettings.Source {
        CLIUpdateSettings.Source(state: { [model] in Self.updates(of: model) }, check: { [model] harness in
            Task { await model.performHostCLIUpdate(action: "check", harness: harness.rawValue) }
        }, useNewest: { [model] harness in
            Task { await model.performHostCLIUpdate(action: "useNewest", harness: harness.rawValue) }
        })
    }

    private static func updates(of model: RemoteHostModel) -> CLIUpdateSettings.State? {
        guard let settings = model.hostSettings, let updates = settings.cliUpdates else { return nil }
        let rows = updates.rows.map { row in
            CLIUpdateEntry.State(harness: HarnessKind(rawValue: row.harness), method: row.method, versions: row.versions,
                                 status: row.status, isWarning: row.isWarning, isWorking: row.working,
                                 newerVersion: row.newerVersion, newerWords: row.newerText)
        }
        return CLIUpdateSettings.State(
            isAutomatic: model.hostSettingValue(.cliAutomaticUpdates) == YardletSetting.on, isEditable: settings.writable,
            lastCheck: updates.lastCheckedAt.map(RemoteHostSettingsProjection.date), rows: rows)
    }

    private var usage: TokenUsageSettings.Source {
        TokenUsageSettings.Source(countingWords: { [model] in
            L10n.format("Counting the transcripts on %@…", model.name)
        }, state: { [model] in
            let overview = model.hostUsageOverview, usage = model.hostSettings?.usage
            return TokenUsageSettings.State(
                isCounting: usage?.isCounting == true, days: overview?.days ?? [], limits: overview?.limits ?? [],
                limitsCheckedAt: usage?.limitsCheckedAt.map(RemoteHostSettingsProjection.date), updatedAt: overview?.updatedAt)
        }, overview: { [model] in
            model.hostUsageOverview ?? TokenUsageOverview(days: [], limits: [], updatedAt: Date())
        })
    }

    private var searchItems: [SettingsSearchItem] {
        let values = model.hostSettings?.values ?? [:]
        let sections = Self.sections(of: model)
        let onPages = sections.contains(.accounts) ? accounts.places.merging(connectors.places) { first, _ in first } : [:]
        let settings = YardletSettingCatalog.all.compactMap { setting -> (setting: YardletSetting, target: YardletSetting)? in
            guard values[setting.id] != nil || onPages[setting.id]?.visibility == .visible else { return nil }
            guard let parent = setting.shownWhileOn.flatMap(YardletSettingCatalog.setting), parent.section == setting.section
            else { return (setting, setting) }
            return (setting, parent)
        }
        return SettingsSearch.items(sections: sections, settings: settings,
                                    pageItems: SettingsSearch.pageItems.filter {
            switch $0.destination.anchor {
            case SettingsSearch.Anchor.cliVersions?: true
            case SettingsSearch.Anchor.addConnector?: model.canSetUpHostConnectors
            default: false
            }
        })
    }
}
