import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class SettingsPane {
    var view: Grid { frame.view }
    private let frame = SettingsPageFrame()
    private let log: QAEventLog
    private let context: @MainActor () -> YardletSettingsContext
    private let sections: [SettingsSection]
    private var pages: [SettingsSection: SettingsPage] = [:]
    private(set) var section: SettingsSection
    private let general: GeneralSettings
    private let appearance = AppearanceSettings()
    private let notifications: NotificationSettings
    private lazy var shortcuts = KeyboardShortcutSettings(log: log)
    private let accounts: HarnessAccountSettings
    private let harnesses: HarnessSettings
    private let cliUpdates: CLIUpdateSettings
    private let usage: TokenUsageSettings
    private let connectors: ConnectorSettings?
    private let browser: CatalogSettingRows
    private let browserProfiles: BrowserProfileSettings
    private let browserMissing = Border()
    private let passwords: PasswordSettings?
    private let instructions: YardletInstructionsSettings?
    private let remote: RemoteSettingsPane?
    private let yardletAccount: YardletAccountSettings?
    private let connect: ConnectToMacSection
    private let notesFolder: NotesFolderRow?
    private lazy var navigation = SettingsNavigation(sections: sections, section: section) { [weak self] in
        self?.searchItems ?? []
    }
    private var searchItems: [SettingsSearchItem] {
        WindowsSettingsSearch.items(sections: sections, places: Set(places.keys), context: context())
            + KeyboardShortcutSettings.searchItems
    }
    private static let sectionKey = "Yardlet.windows.settingsSection"
    nonisolated(unsafe) private var changes: [any NSObjectProtocol] = []
    private var willRefresh = false

    var onOfferUpdate: () -> Void {
        get { general.onOfferUpdate }
        set { general.onOfferUpdate = newValue }
    }
    var onRestart: () -> Void {
        get { general.onRestart }
        set { general.onRestart = newValue }
    }
    var noteBooks: @MainActor () -> [NoteBook] {
        get {
            guard let notesFolder else { return { [] } }
            return notesFolder.books
        }
        set { notesFolder?.books = newValue }
    }

    init(model: AppModel, directory: RemoteHostDirectory, signIn: HarnessSignIn, updater: WindowsUpdater?,
         log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64, chosenHarness: @escaping @MainActor () -> HarnessKind?) {
        self.log = log
        let context = { @MainActor in model.settingsContext }
        self.context = context
        general = GeneralSettings(updater: updater, log: log, context: context)
        notifications = NotificationSettings(center: model.systemNotificationCenter, log: log, context: context,
                                             mailAccounts: { model.connectorCenter?.mailNotificationAccounts ?? [] })
        accounts = HarnessAccountSettings(model: model, signIn: signIn, log: log, chosenHarness: chosenHarness,
                                          windowHandle: windowHandle)
        harnesses = HarnessSettings(model: model, signIn: signIn, log: log, windowHandle: windowHandle)
        cliUpdates = CLIUpdateSettings(model: model, log: log, context: context)
        usage = TokenUsageSettings(model: model, log: log, context: context)
        connectors = model.connectorCenter.map {
            ConnectorSettings(center: $0, externalAgents: WindowsAgentToolService.shared.externalAgents,
                              windowHandle: windowHandle)
        }
        let vault = model.settingsVault
        var source = SettingRowSource.app(context)
        source.isEditable = { $0.id != YardletSetting.hideKeysAndTokens.id || vault?.isAllowedBuild != false }
        browser = CatalogSettingRows(YardletSettingCatalog.rowsWithChoices(in: .browser, context: context()), log: log,
                                     source: source)
        browserProfiles = BrowserProfileSettings(browser: .shared, log: log)
        passwords = vault.map { PasswordSettings(vault: $0, log: log, windowHandle: windowHandle, context: context) }
        instructions = model.yardletInstructions.map { YardletInstructionsSettings(store: $0, evaluation: model.routingEvaluation) }
        let service = model.remoteControl
        remote = service.map { RemoteSettingsPane(service: $0, launch: model.launchAtLogin) }
        notesFolder = NewDesign.shows(.notes) ? NotesFolderRow(model: model, windowHandle: windowHandle) : nil
        connect = ConnectToMacSection(directory: directory, service: service, log: log)
        yardletAccount = service.map { YardletAccountSettings(service: $0, directory: directory, log: log) }
        sections = Self.sections(model: model)
        section = SettingsSection.initial(UserDefaults.yardlet.string(forKey: Self.sectionKey), available: sections)

        navigation.onOpen = { [weak self] in self?.open($0) }
        if let yardletAccount {
            navigation.showAccount(yardletAccount.summary)
            yardletAccount.onSummary = { [weak self] in self?.navigation.showAccount($0) }
        }
        harnesses.onShowAccounts = { [weak self] in
            self?.frame.standStill()
            self?.revealAccounts(of: $0, adding: false)
        }
        frame.add(navigation)
        let sources: [(NSNotification.Name, AnyObject?)] = [(UserDefaults.didChangeNotification, UserDefaults.yardlet),
                                                            (VaultCenter.didChangeNotification, vault)]
        changes = sources.map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.refreshSoon() }
            }
        }
    }

    deinit {
        for change in changes { NotificationCenter.default.removeObserver(change) }
    }

    private func refreshSoon() {
        guard !willRefresh, view.isLoaded else { return }
        willRefresh = true
        Task { @MainActor [weak self] in
            self?.willRefresh = false
            self?.refresh()
        }
    }

    private func refresh() {
        general.refresh()
        notifications.refreshRows()
        browser.refresh()
        browser.note(context().vault?.isAllowedBuild == false ? HostWords.keyHidingFixed : nil, for: .hideKeysAndTokens)
        if browserMissing.visibility == .visible, AppBrowser.isAvailable { showMissingBrowser() }
        accounts.refreshSwitches()
        usage.refresh()
        connectors?.refreshSwitch()
    }

    static func sections(model: AppModel) -> [SettingsSection] {
        (model.remoteControl?.relayURL == nil ? [] : [.yardletAccount])
            + [.general, .appearance, .keyboardShortcuts, .notifications] + (model.yardletInstructions == nil ? [] : [.instructions])
            + (model.connectorCenter == nil ? [] : [.connectors]) + [.browser]
            + (model.settingsVault == nil ? [] : [.vault])
            + (model.remoteControl == nil ? [] : [.remote])
            + [.accounts, .usage, .harnesses, .cliUpdates]
    }

    private var places: [String: FrameworkElement] {
        var places: [String: FrameworkElement] = [WindowsSettingsSearch.connectToMac: connect.view]
        if let notesFolder { places[WindowsSettingsSearch.notesFolder] = notesFolder.view }
        for more in [general.places, appearance.places, notifications.places, instructions?.places, connectors?.places,
                     browser.places, browserProfiles.places, passwords?.places, remote?.places,
                     accounts.places, usage.places, cliUpdates.places] {
            places.merge(more ?? [:]) { first, _ in first }
        }
        return places
    }

    func focusSearch() { navigation.focusSearch() }

    func found(_ query: String, limit: Int) -> [SettingsSearchItem] {
        SettingsSearch.results(query, in: searchItems.filter { $0.kind != .command }, limit: limit)
    }

    func open(_ destination: SettingsDestination) {
        show(destination.section)
        if section == .keyboardShortcuts { shortcuts.search(destination.shortcutQuery ?? "") }
        if section == .accounts { accounts.makeVisible(destination.anchor) }
        if section == .harnesses, let harness = HarnessCatalog.builtIns.map(\.id).first(where: { $0.rawValue == destination.anchor }) {
            harnesses.open(harness)
        }
        let place = section == destination.section ? destination.anchor.flatMap { places[$0] } : nil
        if section == .connectors, let connectors {
            connectors.whenRowsAreMade { [weak self] in
                if self?.section == .connectors { self?.frame.point(at: place, named: destination.anchor) }
            }
        } else {
            frame.point(at: place, named: destination.anchor)
        }
        guard place != nil else { return }
        log.write("settings found: \(destination.anchor ?? "")")
    }

    var onOpenHost: (String) -> Void {
        get { connect.onOpen }
        set {
            connect.onOpen = newValue
            yardletAccount?.onOpen = newValue
        }
    }

    var onRemoveHost: (String) -> Void {
        get { connect.onRemove }
        set { connect.onRemove = newValue }
    }

    func revealConnectors(adding: Bool) {
        show(.connectors)
        try? view.updateLayout()
        if adding { connectors?.add() }
    }

    func setUpConnector(_ id: String) {
        show(.connectors)
        try? view.updateLayout()
        if let preset = ConnectorPreset.preset(id: id) { connectors?.add(start: .preset(preset)) }
    }

    func revealAccounts(of harness: HarnessKind?, adding: Bool) {
        show(.accounts)
        try? view.updateLayout()
        accounts.reveal(harness, adding: adding)
    }

    func checkForUpdates() {
        show(.general)
        general.check()
    }

    func revealConnect() {
        show(.remote)
        try? view.updateLayout()
        connect.focus()
    }

    func connect(link: URL) {
        show(.remote)
        try? view.updateLayout()
        connect.connect(link: link)
    }

    func setPaused(_ paused: Bool) {
        remote?.isPaused = paused
        passwords?.setPaused(paused)
        usage.setPaused(paused)
    }

    func windowBecameActive() {
        guard view.isLoaded else { return }
        switch section {
        case .general: general.show()
        case .appearance: appearance.lookAgain()
        case .notifications: notifications.refresh()
        case .browser: if browserMissing.visibility == .visible, AppBrowser.isAvailable { showMissingBrowser() }
        case .vault: passwords?.checkAgain()
        case .accounts: accounts.windowBecameActive()
        case .harnesses: harnesses.windowBecameActive()
        default: break
        }
    }

    func show() {
        show(section, force: true)
        general.show()
        refresh()
        appearance.refresh()
        notifications.refresh()
        passwords?.refresh()
        remote?.show()
        yardletAccount?.show()
    }

    func show(_ section: SettingsSection, force: Bool = false) {
        guard sections.contains(section), force || section != self.section || frame.isEmpty else { return }
        if section != self.section {
            self.section = section
            UserDefaults.yardlet.set(section.rawValue, forKey: Self.sectionKey)
        }
        navigation.choose(section)
        frame.show(section, page: page(for: section))
        log.write("settings section: \(section.rawValue)")
    }

    private func page(for section: SettingsSection) -> SettingsPage {
        if let page = pages[section] { return page }
        let page = switch section {
        case .keyboardShortcuts: shortcuts.page
        case .accounts: accounts.page
        case .harnesses: harnesses.page
        default: SettingsPage(body: panel(for: section))
        }
        pages[section] = page
        return page
    }

    private func showMissingBrowser() {
        let isMissing = !AppBrowser.isAvailable
        browserMissing.padding = Thickness(left: 0, top: 0, right: 0, bottom: 18)
        browserMissing.visibility = isMissing ? .visible : .collapsed
        browserMissing.child = isMissing ? BrowserPanelParts.missingRuntime { [weak self] in self?.showMissingBrowser() } : nil
    }

    private func panel(for section: SettingsSection) -> UIElement {
        let panel = StackPanel()
        switch section {
        case .yardletAccount:
            if let yardletAccount { panel.children.append(yardletAccount.view) }
        case .appearance:
            panel.children.append(appearance.view)
        case .notifications:
            panel.children.append(notifications.view)
        case .cliUpdates:
            panel.children.append(cliUpdates.view)
        case .usage:
            panel.children.append(usage.view)
        case .connectors:
            if let connectors { panel.children.append(connectors.view) }
        case .browser:
            showMissingBrowser()
            panel.children.append(browserMissing)
            panel.children.append(browser.view)
            panel.children.append(browserProfiles.view)
        case .vault:
            if let passwords { panel.children.append(passwords.view) }
        case .instructions:
            if let instructions { panel.children.append(instructions.view) }
        case .remote:
            if let remote { panel.children.append(remote.view) }
            panel.children.append(SettingsGroup.groupTitle(L10n.string("Connect to another computer")))
            panel.children.append(connect.view)
        default:
            panel.children.append(general.view)
            if let notesFolder { panel.children.append(notesFolder.view) }
        }
        return panel
    }
}

@MainActor
final class GeneralSettings {
    let view = StackPanel()
    var onOfferUpdate: () -> Void = {}
    var onRestart: () -> Void = {}
    private let trayToggle = SettingsGroup.toggle(named: YardletSetting.showInMenuBar.title)
    private let activeCountToggle = SettingsGroup.toggle(named: YardletSetting.anonymousActiveCounts.title)
    private let updateToggle = SettingsGroup.toggle(named: YardletSetting.checkForUpdates.title)
    private let launchToggle = SettingsGroup.toggle(named: YardletSetting.launchAtLogin.title)
    private let launch: LaunchAtLogin?
    private let updater: WindowsUpdater?
    private let log: QAEventLog
    private var beside: CatalogSettingRows?
    private let tasks: CatalogSettingRows
    private let terminal: CatalogSettingRows
    private var appPlaces: [String: FrameworkElement] = [:]
    private var launchRow: Border?
    private let checkButton = ConversationStyle.compactButton()
    private let restartButton = ConversationStyle.compactButton()
    private var updateLine = TextBlock()
    private var answer = UpdateCheckAnswer()
    private var checkPlace = NewPlace()
    private var checkTitle: String?
    private lazy var language = StoredChoice(
        named: L10n.string("Language"), options: AppLanguagePreference.availableCases.map { ($0.rawValue, $0.title) },
        stored: { GeneralSettings.storedLanguage.rawValue }) { [weak self] value in
        guard let language = AppLanguagePreference(rawValue: value) else { return }
        AppLanguagePreference.store(language, in: .yardlet)
        self?.offerRestart()
        QAEventLog.shared.write("settings: language \(value)")
    }

    init(updater: WindowsUpdater?, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.updater = updater
        self.log = log
        launch = context().launchAtLogin
        tasks = CatalogSettingRows(Self.taskSettings(in: context()), log: log, context: context)
        terminal = CatalogSettingRows(Self.terminalSettings(in: context()), log: log, context: context)
        trayToggle.isOn = MenuBarPreference.isShown()
        trayToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.trayToggle.isOn != MenuBarPreference.isShown() else { return }
            UserDefaults.yardlet.set(self.trayToggle.isOn, forKey: MenuBarPreference.key)
        }
        let tray = SettingsGroup.row(title: YardletSetting.showInMenuBar.title,
                                     description: YardletSetting.showInMenuBar.detail, control: trayToggle).row
        let language = SettingsGroup.row(title: L10n.string("Language"),
                                         description: L10n.string("Applies the next time you open Yardlet"),
                                         control: languageChoice()).row
        activeCountToggle.isOn = ActiveCountPreference.isOn()
        activeCountToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.activeCountToggle.isOn != ActiveCountPreference.isOn() else { return }
            ActiveCountPreference.setOn(self.activeCountToggle.isOn)
            self.log.write("settings: anonymous usage counts \(self.activeCountToggle.isOn ? "on" : "off")")
        }
        let activeCounts = SettingsGroup.row(title: YardletSetting.anonymousActiveCounts.title,
                                             description: YardletSetting.anonymousActiveCounts.detail,
                                             control: activeCountToggle).row
        checkButton.click.addHandler { [weak self] _, _ in self?.press() }
        let version = updater.map { L10n.format("Version %@", $0.currentVersion) } ?? YardletProduct.name
        let (row, line) = SettingsGroup.row(title: version, description: Self.updateText(updater),
                                           control: updater == nil ? nil : checkButton)
        updateLine = line
        let app = SettingsGroup()
        func add(_ id: String, _ content: UIElement) { appPlaces[id] = app.append(content) }
        add(YardletSetting.language.id, language)
        add(YardletSetting.showInMenuBar.id, tray)
        if let launch {
            let (content, refusal) = SettingsGroup.row(title: YardletSetting.launchAtLogin.title, control: launchToggle)
            launchToggle.isOn = launch.isOn == true
            launchToggle.toggled.addHandler { [weak self] _, _ in
                guard let self, let launch = self.launch, self.launchToggle.isOn != (launch.isOn == true) else { return }
                let reason = launch.set(self.launchToggle.isOn) ?? ""
                WholeWords.show(reason, in: refusal)
                refusal.visibility = reason.isEmpty ? .collapsed : .visible
                self.launchToggle.isOn = launch.isOn == true
            }
            let row = app.append(content)
            appPlaces[YardletSetting.launchAtLogin.id] = row
            launchRow = row
            if SettingsStyle.look.isDesign {
                keepRoomForRefusal()
                TextScale.shared.follow(self) { [weak self] in self?.keepRoomForRefusal() }
            }
        }
        beside = CatalogSettingRows([.mailbox, .calendar], log: log, group: app, context: context)
        add(WindowsSettingsSearch.appVersion, row)
        if let updater {
            updateToggle.isOn = updater.checksAutomatically
            updateToggle.toggled.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.updater?.checksAutomatically = self.updateToggle.isOn
                self.answer.forget()
                self.describeUpdates()
            }
            add(YardletSetting.checkForUpdates.id,
                SettingsGroup.row(title: YardletSetting.checkForUpdates.title, control: updateToggle).row)
        }
        add(YardletSetting.anonymousActiveCounts.id, activeCounts)
        view.children.append(SettingsGroup.groupTitle(GeneralSettingsGroup.app.title, isFirst: true))
        view.children.append(app.view)
        view.children.append(SettingsGroup.groupTitle(GeneralSettingsGroup.tasks.title))
        view.children.append(tasks.view)
        view.children.append(SettingsGroup.groupTitle(GeneralSettingsGroup.terminal.title))
        view.children.append(terminal.view)
        view.loaded.addHandler { [weak self] _, _ in self?.describeUpdates() }
        followUpdates()
        followLaunch()
    }

    private func keepRoomForRefusal() { SettingsGroup.keepRoomForNote(in: launchRow.map { [$0] } ?? []) }

    var places: [String: FrameworkElement] {
        [beside?.places ?? [:], tasks.places, terminal.places].reduce(appPlaces) { $0.merging($1) { first, _ in first } }
    }

    static func terminalSettings(in context: YardletSettingsContext) -> [YardletSetting] {
        YardletSettingCatalog.rows(in: .general, context: context).filter { $0.generalGroup == .terminal }
    }

    static func taskSettings(in context: YardletSettingsContext) -> [YardletSetting] {
        YardletSettingCatalog.rows(in: .general, context: context)
            .filter { $0.generalGroup == .tasks }
    }

    func show() {
        launch?.refresh()
        describeUpdates()
    }

    func refresh() {
        let isShown = MenuBarPreference.isShown()
        if trayToggle.isOn != isShown { trayToggle.isOn = isShown }
        if language.refresh() { offerRestart() }
        let countsActive = ActiveCountPreference.isOn()
        if activeCountToggle.isOn != countsActive { activeCountToggle.isOn = countsActive }
        for rows in [beside, tasks, terminal] { rows?.refresh() }
        terminal.note(WindowsShortcut.attachSelection.keys.map {
            L10n.format("%@ attaches a terminal selection to your message.", $0)
        }, for: .shareTerminal)
        if let updater, updateToggle.isOn != updater.checksAutomatically {
            updateToggle.isOn = updater.checksAutomatically
        }
    }

    private static var storedLanguage: AppLanguagePreference {
        (UserDefaults.yardlet.stringArray(forKey: AppLanguagePreference.key)?.first)
            .flatMap { code in AppLanguagePreference.availableCases.first { $0 != .system && code.hasPrefix($0.rawValue) } }
            ?? .system
    }

    private func offerRestart() {
        restartButton.visibility = Self.storedLanguage.changesShownLanguage() ? .visible : .collapsed
    }

    private func followLaunch() {
        let isOn = withObservationTracking { launch?.isOn } onChange: { [weak self] in
            Task { @MainActor in self?.followLaunch() }
        }
        if launchToggle.isOn != (isOn == true) { launchToggle.isOn = isOn == true }
    }

    private func followUpdates() {
        _ = withObservationTracking { (updater?.line, updater?.automaticChecks, updater?.download) } onChange: { [weak self] in
            Task { @MainActor in self?.followUpdates() }
        }
        describeUpdates()
    }

    private func describeUpdates() {
        PressUnderWay.show(answer.isChecking, on: checkButton, as: L10n.string("Checking…"))
        guard !answer.isChecking else {
            return WholeWords.show(updater?.download?.words ?? L10n.string("Checking…"), in: updateLine)
        }
        if updater?.line != nil { answer.forget() }
        let answered = answer.shown(isSeen: view.isLoaded && ScreenReader.isInFront(view))
        WholeWords.show(answered ?? Self.updateText(updater), in: updateLine)
        let title = updater?.isWaiting == true ? YardletUpdateMenu.cancelWaiting.title
            : updater?.line?.title ?? L10n.string("Check for Updates")
        if let checkTitle, checkTitle != title { checkPlace.appear() }
        checkTitle = title
        checkButton.content = title
        try? AutomationProperties.setName(checkButton, title)
    }

    private func press() {
        guard checkPlace.takesPress else { return }
        switch updater?.line {
        case .waiting: updater?.stopWaiting()
        case .ready: onOfferUpdate()
        case nil: check()
        }
    }

    static func updateText(_ updater: WindowsUpdater?) -> String {
        guard let updater else { return L10n.string("This copy of Yardlet was not installed, so it does not update itself.") }
        if updater.isWaiting, let help = updater.line?.help { return help }
        if let download = updater.download { return download.words }
        if let version = updater.notInstalled {
            return L10n.format("Version %@ couldn't be installed. The reason is in %@.", version, WindowsUpdater.installerLog)
        }
        if let downloaded = updater.downloaded {
            return L10n.format(updater.requiresConfirmation
                ? "Version %@ is ready. Yardlet won't install it until you choose to update."
                : "Version %@ is ready and installs when Yardlet quits.", downloaded)
        }
        if let silence = updater.silence { return silence }
        return updater.checksAutomatically ? L10n.string("Yardlet checks for updates every four hours.")
            : L10n.string("Yardlet checks for updates only when you ask.")
    }

    func check() {
        guard let updater, !answer.isChecking else { return }
        answer.begin()
        describeUpdates()
        updateLine.visibility = .visible
        log.write("settings: checking for updates")
        Task {
            let outcome = await updater.check()
            answer.end(outcome)
            describeUpdates()
            guard updater.download == nil, view.isLoaded, ScreenReader.isInFront(updateLine) else { return }
            ScreenReader.say(WholeWords.plain(updateLine.text), from: updateLine)
        }
    }

    private func languageChoice() -> FrameworkElement {
        restartButton.content = L10n.string("Relaunch")
        restartButton.click.addHandler { [weak self] _, _ in self?.onRestart() }
        offerRestart()
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 8
        row.children.append(restartButton)
        row.children.append(language.view)
        return row
    }
}

@MainActor
final class AppearanceSettings {
    private let colors: ColorThemeEditor
    private let code: CodeFontSettings
    private let theme: StoredChoice
    private let size: StoredChoice
    nonisolated(unsafe) private var changes: (any NSObjectProtocol)?
    let view: UIElement
    let places: [String: FrameworkElement]

    init() {
        let theme = StoredChoice(named: L10n.string("Theme"),
                                 options: YardletAppearancePreference.allCases.map { ($0.rawValue, $0.title) },
                                 stored: { WindowsTheme.preference.rawValue }) { value in
            if let preference = YardletAppearancePreference(rawValue: value) { WindowsTheme.choose(preference) }
        }
        let setting = YardletSetting.interfaceSize
        let size = StoredChoice(named: setting.title,
                                options: YardletInterfaceSizePreference.allCases.map { ($0.rawValue, $0.title) },
                                stored: { InterfaceScale.size.rawValue }) { value in
            if let size = YardletInterfaceSizePreference(rawValue: value) { InterfaceScale.shared.choose(size) }
        }
        self.theme = theme
        self.size = size
        let group = SettingsGroup()
        let colors = ColorThemeEditor()
        self.colors = colors
        var places: [String: FrameworkElement] = [
            YardletSetting.theme.id: group.append(SettingsGroup.row(title: L10n.string("Theme"), control: theme.view).row),
            setting.id: group.append(SettingsGroup.row(title: setting.title, control: size.view).row)
        ]
        places.merge(colors.places) { first, _ in first }
        if let swatches = colors.swatchGrid { places[YardletSetting.accent.id] = swatches.view }
        let code = CodeFontSettings()
        self.code = code
        places[YardletSetting.codeFontSize.id] = code.place
        self.places = places
        let page = StackPanel()
        page.spacing = SettingsStyle.groupSpacing
        for card in [colors.swatchGrid?.view, group.view, colors.view, code.view] as [UIElement?] {
            if let card { page.children.append(card) }
        }
        view = page
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        if let changes { NotificationCenter.default.removeObserver(changes) }
    }

    func refresh() {
        theme.refresh()
        size.refresh()
    }

    func lookAgain() { code.readFamilies() }
}

@MainActor
private final class StoredChoice {
    let view = Border()
    private let name: String
    private let options: [(value: String, title: String)]
    private let stored: @MainActor () -> String
    private let pick: @MainActor (String) -> Void
    private var shown: String?

    init(named name: String, options: [(value: String, title: String)], stored: @escaping @MainActor () -> String,
         pick: @escaping @MainActor (String) -> Void) {
        self.name = name
        self.options = options
        self.stored = stored
        self.pick = pick
        refresh()
    }

    @discardableResult
    func refresh() -> Bool {
        let value = stored()
        guard value != shown else { return false }
        shown = value
        guard !SettingsGroup.choose(options.firstIndex { $0.value == value }, in: view.child) else { return true }
        view.child = SettingsGroup.choice(named: name, options: options, selected: value) { [weak self] value in
            self?.shown = value
            self?.pick(value)
        }
        return true
    }
}

@MainActor
final class SettingsGroup {
    let view = Border()
    private let rows = StackPanel()
    private let isCard: Bool
    private let leastRow: Double

    init(_ contents: [UIElement] = [], isCard: Bool = true, leastRow: Double = 0) {
        self.isCard = isCard
        self.leastRow = leastRow
        if isCard {
            Self.dressCard(view)
            view.padding = Thickness(left: 16, top: 0, right: 16, bottom: 0)
        }
        view.child = rows
        for content in contents { append(content) }
    }

    static func dressCard(_ card: Border, radius: Double = SettingsStyle.groupRadius) {
        let isDesign = SettingsStyle.look.isDesign
        card.background = (isDesign ? WindowsTheme.cardFill : WindowsTheme.elevated).brush
        card.borderBrush = (isDesign ? WindowsTheme.quietEdge : WindowsTheme.separator).brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(radius)
        if isDesign { card.backgroundSizing = .outerBorderEdge }
    }

    static func keepRoomForNote(in rows: [Border]) {
        guard let room = SettingsStyle.look.roomForNote(TextScale.shared.value) else { return }
        for row in rows { row.minHeight = room + row.padding.top + row.padding.bottom + 1 }
    }

    @discardableResult
    func append(_ content: UIElement, padding own: Double? = nil, separatorInset: Double = 0) -> Border {
        let row = Border(), padding = own ?? SettingsStyle.look.rowPadding
        if own == nil, SettingsStyle.look.leastRow > 0 {
            row.minHeight = SettingsStyle.look.leastRow
            if let content = content as? FrameworkElement, content.verticalAlignment == .stretch {
                content.verticalAlignment = .center
            }
        }
        row.padding = Thickness(left: 0, top: padding, right: 0, bottom: padding)
        if leastRow > 0 { row.minHeight = leastRow }
        if rows.children.size > 0, separatorInset > 0 {
            let separator = Border()
            separator.height = 1
            separator.background = WindowsTheme.separator.brush
            separator.margin = Thickness(left: separatorInset, top: 0, right: 0, bottom: 0)
            rows.children.append(separator)
        } else if rows.children.size > 0 || !isCard {
            row.borderBrush = WindowsTheme.separator.brush
            row.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        }
        row.child = content
        rows.children.append(row)
        return row
    }

    static func groupTitle(_ words: String, isFirst: Bool = false) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = 13
        block.fontWeight = UWP.FontWeight(weight: 600)
        block.foreground = WindowsTheme.text.brush
        block.margin = Thickness(left: SettingsStyle.titleLeading, top: isFirst ? 0 : SettingsStyle.groupSpacing, right: 0,
                                 bottom: SettingsStyle.groupTitleSpacing)
        try? AutomationProperties.setHeadingLevel(block, .level2)
        return block
    }

    private static let leastWords = 120.0

    static func row(title: String, description: String? = nil, control: FrameworkElement? = nil, titleWeight: UInt16 = 500,
                    wraps: Bool = true, spacing: Double = SettingsStyle.controlSpacing) -> (row: Grid, description: TextBlock) {
        let row = Grid()
        row.columnSpacing = control == nil ? 0 : spacing
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.verticalAlignment = .center
        words.spacing = 2
        let heading = text(title, isTitle: true)
        heading.fontWeight = UWP.FontWeight(weight: titleWeight)
        words.children.append(heading)
        let detail = text(description ?? "")
        detail.visibility = (description ?? "").isEmpty ? .collapsed : .visible
        words.children.append(detail)
        row.children.append(words)
        if let control {
            control.verticalAlignment = .center
            try? Grid.setColumn(control, 1)
            row.children.append(control)
            if wraps { wrapControl(of: row) }
        }
        return (row, detail)
    }

    static func wrapControl(of row: Grid, leastWords: Double = leastWords) {
        let spacing = row.columnSpacing
        for _ in 0..<2 {
            let line = RowDefinition()
            line.height = SidebarStyle.auto
            row.rowDefinitions.append(line)
        }
        row.sizeChanged.addHandler { sender, change in
            guard let row = sender as? Grid, let change, change.newSize.width != change.previousSize.width else { return }
            placeControl(of: row, spacing: spacing, leastWords: leastWords)
        }
        guard let control = row.children.getAt(1) as? FrameworkElement else { return }
        control.sizeChanged.addHandler { sender, _ in
            guard let row = (sender as? FrameworkElement)?.parent as? Grid else { return }
            placeControl(of: row, spacing: spacing, leastWords: leastWords)
        }
    }

    private static func placeControl(of row: Grid, spacing: Double, leastWords: Double) {
        guard row.children.size > 1, let control = row.children.getAt(1) as? FrameworkElement, row.actualWidth > 0 else { return }
        let isBelow = Double(control.desiredSize.width) + spacing + leastWords > row.actualWidth
        ChoiceSegments.fit(control, in: row.actualWidth)
        guard isBelow != ((try? Grid.getRow(control)) == 1) else { return }
        row.columnSpacing = isBelow ? 0 : spacing
        row.rowSpacing = isBelow ? 8 : 0
        if isBelow { control.horizontalAlignment = .left }
        try? Grid.setRow(control, isBelow ? 1 : 0)
        try? Grid.setColumn(control, isBelow ? 0 : 1)
        try? Grid.setColumnSpan(control, isBelow ? 2 : 1)
    }

    static func prose(_ value: String = "") -> TextBlock {
        let block = text(value)
        block.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: block)
        WholeWords.offerCopy(on: block, changes: value.isEmpty)
        return block
    }

    static func offerSelection(on block: TextBlock) {
        block.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: block)
        WholeWords.offerCopy(on: block, changes: true)
    }

    static func text(_ value: String, isTitle: Bool = false, selectable: Bool = false) -> TextBlock {
        let block = TextBlock()
        if selectable { block.text = value } else { WholeWords.show(value, in: block) }
        block.isTextSelectionEnabled = selectable
        if selectable { WindowsTheme.dressSelection(of: block) }
        block.fontSize = isTitle ? 13 : 12
        block.foreground = isTitle ? WindowsTheme.text.brush : WindowsTheme.secondaryText.brush
        if isTitle { block.fontWeight = UWP.FontWeight(weight: 500) }
        block.textWrapping = .wrap
        return block
    }

    static func link(_ title: String, open: @escaping @MainActor () -> Void) -> HyperlinkButton {
        let link = HyperlinkButton()
        link.content = title
        link.fontSize = 12
        link.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        link.click.addHandler { _, _ in open() }
        return link
    }

    static func toggle(named name: String) -> ToggleSwitch {
        let toggle = ToggleSwitch()
        toggle.onContent = ""
        toggle.offContent = ""
        toggle.minWidth = 0
        toggle.margin = Thickness(left: 0, top: -10, right: -12, bottom: -10)
        try? AutomationProperties.setName(toggle, name)
        return toggle
    }

    static func choiceControl(named name: String, title: String, limit: Double = 220) -> (control: Button, title: TextBlock?) {
        var label: TextBlock?
        let control = ComposerParts.control(title: title, chevron: true, tint: WindowsTheme.text, name: name) { label = $0.title }
        control.background = WindowsTheme.subtleFill.brush
        _ = control.resources?.insert("ButtonBackground", WindowsTheme.subtleFill.brush)
        label?.maxWidth = limit
        return (control, label)
    }

    static func choice(named name: String, options: [(value: String, title: String)], selected: String,
                       pick: @escaping @MainActor (String) -> Void) -> FrameworkElement {
        if options.count <= ChoiceSegments.mostChoices {
            return ChoiceSegments.make(named: name, options: options, selected: selected, pick: pick)
        }
        let control = picker(named: name, options: options, selected: selected, pick: pick)
        SidebarStyle.least(ChoiceSegments.height, of: control)
        return control
    }

    static func picker(named name: String, options: [(value: String, title: String)], selected: String, limit: Double = 220,
                       pick: @escaping @MainActor (String) -> Void, onClose: (@MainActor () -> Void)? = nil) -> Button {
        let (control, title) = choiceControl(named: name, title: options.first { $0.value == selected }?.title ?? "",
                                             limit: limit)
        offer(options, selected: selected, on: control, title: title, pick: pick, onClose: onClose)
        return control
    }

    static func offer(_ options: [(value: String, title: String)], selected: String, on control: Button, title: TextBlock?,
                      pick: @escaping @MainActor (String) -> Void, onClose: (@MainActor () -> Void)? = nil) {
        let menu = DesignMenus.menu(of: .settingsLook), group = Foundation.UUID().uuidString
        for option in options {
            let item = RadioMenuFlyoutItem()
            item.text = option.title
            item.groupName = group
            item.isChecked = option.value == selected
            item.click.addHandler { sender, _ in
                (sender as? RadioMenuFlyoutItem)?.isChecked = true
                title?.text = option.title
                if let control = button(around: title) { ComposerParts.showValue(option.title, of: control) }
                pick(option.value)
            }
            menu.items.append(item)
        }
        if let onClose {
            menu.closed.addHandler { _, _ in Task { @MainActor in onClose() } }
        }
        control.flyout = menu
    }

    static func explain(_ hint: String, named name: String, in choice: UIElement?) {
        if let track = choice as? Border {
            ChoiceSegments.explain(hint, named: name, in: track)
        } else if let control = choice as? Button {
            try? AutomationProperties.setHelpText(control, hint)
        }
    }

    static func choose(_ index: Int?, in choice: UIElement?) -> Bool {
        guard let index else { return false }
        if let track = choice as? Border { return ChoiceSegments.choose(index, in: track) }
        if let list = choice as? StackPanel, index < Int(list.children.size) {
            guard let button = list.children.getAt(UInt32(index)) as? RadioButton else { return false }
            button.isChecked = true
            return true
        }
        guard let control = choice as? Button, let menu = control.flyout as? MenuFlyout, index < Int(menu.items.size),
              let item = menu.items.getAt(UInt32(index)) as? RadioMenuFlyoutItem,
              let title = (control.content as? StackPanel)?.children.getAt(0) as? TextBlock else { return false }
        item.isChecked = true
        title.text = item.text
        ComposerParts.showValue(item.text, of: control)
        return true
    }

    private static func button(around element: DependencyObject?) -> Button? {
        var above = element
        while let part = above {
            if let button = part as? Button { return button }
            above = try? VisualTreeHelper.getParent(part)
        }
        return nil
    }

    static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.compactButton(title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func glyphButton(_ glyph: String, name: String) -> Button {
        let button = ConversationStyle.compactButton()
        button.content = ComposerParts.glyph(glyph, size: 12, color: WindowsTheme.text)
        button.minHeight = SettingsStyle.headControlHeight
        button.minWidth = SettingsStyle.headControlHeight
        button.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        return button
    }
}
