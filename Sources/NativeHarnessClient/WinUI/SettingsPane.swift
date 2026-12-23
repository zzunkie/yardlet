import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class SettingsPane {
    let view = Grid()
    private let log: QAEventLog
    private let nav = SidebarList()
    private let page = StackPanel()
    private let title = TextBlock()
    private let body = Border()
    private let scroller = ScrollViewer()
    private let sections: [SettingsSection]
    private var panels: [SettingsSection: UIElement] = [:]
    private(set) var section: SettingsSection
    private let general: GeneralSettings
    private let accounts: HarnessAccountSettings
    private let connectors: ConnectorSettings?
    private let instructions: YardletInstructionsSettings?
    private let remote: RemoteSettingsPane?
    private let yardletAccount: YardletAccountSettings?
    private let connect: ConnectToMacSection
    private static let sectionKey = "Yardlet.windows.settingsSection"

    var onTrayPreferenceChange: () -> Void {
        get { general.onTrayPreferenceChange }
        set { general.onTrayPreferenceChange = newValue }
    }

    init(model: AppModel, directory: RemoteHostDirectory, signIn: HarnessSignIn, updater: WindowsUpdater?,
         log: QAEventLog) {
        self.log = log
        general = GeneralSettings(updater: updater, log: log) { model.settingsContext }
        accounts = HarnessAccountSettings(model: model, signIn: signIn)
        connectors = model.connectorCenter.map { ConnectorSettings(center: $0) }
        instructions = model.yardletInstructions.map { YardletInstructionsSettings(store: $0, evaluation: model.routingEvaluation) }
        let service = model.remoteControl
        remote = service.map { RemoteSettingsPane(service: $0) }
        connect = ConnectToMacSection(directory: directory, log: log)
        yardletAccount = service.map { YardletAccountSettings(service: $0, directory: directory, log: log) }
        sections = [.general, .appearance] + (instructions == nil ? [] : [.instructions])
            + (connectors == nil ? [] : [.connectors]) + (service == nil ? [] : [.remote]) + [.accounts]
        section = SettingsSection.initial(UserDefaults.yardlet.string(forKey: Self.sectionKey), available: sections)

        SidebarStyle.columns(view, [SidebarStyle.pixels(Self.navWidth), SidebarStyle.star])
        let side = StackPanel()
        side.padding = Thickness(left: 4, top: 20, right: 4, bottom: 12)
        let heading = TextBlock()
        heading.text = L10n.string("Settings")
        heading.fontSize = 20
        heading.fontWeight = UWP.FontWeight(weight: 600)
        heading.foreground = WindowsTheme.text.brush
        heading.margin = Thickness(left: SidebarStyle.labelLeading, top: 0, right: 8, bottom: 12)
        side.children.append(heading)
        nav.fill(sections.map { (key: $0.rawValue, item: SidebarList.actionRow(glyph: Self.glyph($0), title: $0.title)) })
        try? AutomationProperties.setName(nav.view, L10n.string("Settings"))
        nav.onPick = { [weak self] key in
            guard let section = SettingsSection(rawValue: key) else { return }
            self?.show(section)
        }
        side.children.append(nav.view)
        view.children.append(side)

        page.padding = Thickness(left: 36, top: 24, right: 36, bottom: 36)
        page.maxWidth = 860
        title.fontSize = 28
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
        page.children.append(title)
        page.children.append(body)
        scroller.content = page
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setColumn(scroller, 1)
        view.children.append(scroller)
    }

    private static let navWidth: Double = 216

    private static func glyph(_ section: SettingsSection) -> String {
        switch section {
        case .appearance: "\u{E790}"
        case .accounts: "\u{E77B}"
        case .connectors: "\u{E71B}"
        case .instructions: "\u{E8A5}"
        case .remote: "\u{E703}"
        default: "\u{E713}"
        }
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

    func revealConnect() {
        show(.remote)
        try? view.updateLayout()
        connect.focusLink()
    }

    func connect(link: URL) {
        show(.remote)
        try? view.updateLayout()
        connect.connect(link: link)
    }

    func show() {
        show(section, force: true)
        general.show()
        remote?.show()
        yardletAccount?.show()
        accounts.show()
    }

    func show(_ section: SettingsSection, force: Bool = false) {
        guard sections.contains(section), force || section != self.section || body.child == nil else { return }
        self.section = section
        UserDefaults.yardlet.set(section.rawValue, forKey: Self.sectionKey)
        nav.choose(section.rawValue)
        title.text = section.title
        body.child = panel(for: section)
        _ = try? scroller.changeView(nil, 0, nil, true)
        log.write("settings section: \(section.rawValue)")
    }

    private func panel(for section: SettingsSection) -> UIElement {
        if let panel = panels[section] { return panel }
        let panel = StackPanel()
        switch section {
        case .appearance:
            panel.children.append(AppearanceSettings.make())
        case .accounts:
            panel.children.append(accounts.view)
        case .connectors:
            if let connectors { panel.children.append(connectors.view) }
        case .instructions:
            if let instructions { panel.children.append(instructions.view) }
        case .remote:
            if let remote { panel.children.append(remote.view) }
            if let yardletAccount {
                panel.children.append(SettingsGroup.groupTitle(L10n.string("Yardlet Account")))
                panel.children.append(yardletAccount.view)
            }
            panel.children.append(SettingsGroup.groupTitle(L10n.string("Connect to a Mac")))
            panel.children.append(connect.view)
        default:
            panel.children.append(general.view)
        }
        panels[section] = panel
        return panel
    }
}

@MainActor
final class GeneralSettings {
    let view = StackPanel()
    var onTrayPreferenceChange: () -> Void = {}
    private let trayToggle = SettingsGroup.toggle(named: L10n.string("Show in notification area"))
    private let activeCountToggle = SettingsGroup.toggle(named: L10n.string("Send anonymous usage counts"))
    private let updater: WindowsUpdater?
    private let log: QAEventLog
    private let tasks: CatalogSettingRows
    private let checkButton = Button()
    private var updateLine = TextBlock()
    private var isChecking = false

    init(updater: WindowsUpdater?, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.updater = updater
        self.log = log
        tasks = CatalogSettingRows(Self.taskSettings(in: context()), log: log, context: context)
        trayToggle.isOn = MenuBarPreference.isShown()
        trayToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.trayToggle.isOn != MenuBarPreference.isShown() else { return }
            UserDefaults.yardlet.set(self.trayToggle.isOn, forKey: MenuBarPreference.key)
            self.onTrayPreferenceChange()
        }
        let tray = SettingsGroup.row(title: L10n.string("Show in notification area"), description: L10n.string(
            "Lists running, unread and recent tasks and your usage. Closing the window keeps Yardlet and its tasks running there."),
                                     control: trayToggle).row
        let language = SettingsGroup.row(title: L10n.string("Language"),
                                         description: L10n.string("Applies the next time you open Yardlet"),
                                         control: Self.languageChoice()).row
        activeCountToggle.isOn = ActiveCountPreference.isOn()
        activeCountToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.activeCountToggle.isOn != ActiveCountPreference.isOn() else { return }
            ActiveCountPreference.setOn(self.activeCountToggle.isOn)
            self.log.write("settings: anonymous usage counts \(self.activeCountToggle.isOn ? "on" : "off")")
        }
        let activeCounts = SettingsGroup.row(title: L10n.string("Send anonymous usage counts"), description: L10n.string(
            "At most once a day, sends the platform, architecture and Yardlet version, and whether this is the first use of the day, week or month. No device ID, IP address, account or conversation is recorded."),
                                             control: activeCountToggle).row
        checkButton.content = L10n.string("Check for Updates")
        try? AutomationProperties.setName(checkButton, L10n.string("Check for Updates"))
        checkButton.click.addHandler { [weak self] _, _ in self?.check() }
        let version = updater.map { L10n.format("Version %@", $0.currentVersion) } ?? YardletProduct.name
        let (row, line) = SettingsGroup.row(title: version, description: Self.updateText(updater),
                                           control: updater == nil ? nil : checkButton)
        updateLine = line
        view.children.append(SettingsGroup([tray, language, row, activeCounts]).view)
        view.children.append(SettingsGroup.groupTitle(GeneralSettingsGroup.tasks.title))
        view.children.append(tasks.view)
    }

    static func taskSettings(in context: YardletSettingsContext) -> [YardletSetting] {
        YardletSettingCatalog.rows(in: .general, context: context)
            .filter { $0.generalGroup == .tasks && $0.id != YardletSetting.nextMessageSuggestions.id }
    }

    func show() {
        let isShown = MenuBarPreference.isShown()
        if trayToggle.isOn != isShown { trayToggle.isOn = isShown }
        let countsActive = ActiveCountPreference.isOn()
        if activeCountToggle.isOn != countsActive { activeCountToggle.isOn = countsActive }
        tasks.refresh()
        if !isChecking, updater?.downloaded != nil { updateLine.text = Self.updateText(updater) }
    }

    private static func updateText(_ updater: WindowsUpdater?) -> String {
        guard let updater else { return L10n.string("This copy of Yardlet was not installed, so it does not update itself.") }
        if let downloaded = updater.downloaded {
            return L10n.format("Version %@ is ready and installs when Yardlet quits.", downloaded)
        }
        return L10n.string("Yardlet checks for updates every four hours.")
    }

    private func check() {
        guard let updater, !isChecking else { return }
        isChecking = true
        checkButton.isEnabled = false
        updateLine.text = L10n.string("Checking…")
        updateLine.visibility = .visible
        log.write("settings: checking for updates")
        Task {
            let outcome = await updater.check()
            isChecking = false
            checkButton.isEnabled = true
            switch outcome {
            case .none: updateLine.text = L10n.string("Up to date")
            case let .downloaded(version):
                updateLine.text = L10n.format("Version %@ is ready and installs when Yardlet quits.", version)
            case let .failed(reason): updateLine.text = L10n.format("Couldn't check for updates: %@", reason)
            }
        }
    }

    private static func languageChoice() -> Button {
        let stored = (UserDefaults.yardlet.stringArray(forKey: AppLanguagePreference.key)?.first)
            .flatMap { code in AppLanguagePreference.availableCases.first { $0 != .system && code.hasPrefix($0.rawValue) } }
            ?? .system
        return SettingsGroup.choice(named: L10n.string("Language"),
                                    options: AppLanguagePreference.availableCases.map { ($0.rawValue, $0.title) },
                                    selected: stored.rawValue) { value in
            guard let language = AppLanguagePreference(rawValue: value) else { return }
            AppLanguagePreference.store(language, in: .yardlet)
            QAEventLog.shared.write("settings: language \(value)")
        }
    }
}

@MainActor
enum AppearanceSettings {
    static func make() -> UIElement {
        let theme = SettingsGroup.choice(named: L10n.string("Theme"),
                                         options: YardletAppearancePreference.allCases.map { ($0.rawValue, $0.title) },
                                         selected: WindowsTheme.preference.rawValue) { value in
            if let preference = YardletAppearancePreference(rawValue: value) { WindowsTheme.choose(preference) }
        }
        let row = SettingsGroup.row(title: L10n.string("Theme"), control: theme).row
        return SettingsGroup([row]).view
    }
}

@MainActor
final class SettingsGroup {
    let view = Border()
    private let rows = StackPanel()

    init(_ contents: [UIElement] = []) {
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        view.padding = Thickness(left: 16, top: 0, right: 16, bottom: 0)
        view.child = rows
        for content in contents { append(content) }
    }

    @discardableResult
    func append(_ content: UIElement) -> Border {
        let row = Border()
        row.padding = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        if rows.children.size > 0 {
            row.borderBrush = WindowsTheme.separator.brush
            row.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        }
        row.child = content
        rows.children.append(row)
        return row
    }

    static func groupTitle(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = 13
        block.fontWeight = UWP.FontWeight(weight: 600)
        block.foreground = WindowsTheme.text.brush
        block.margin = Thickness(left: 0, top: 20, right: 0, bottom: 8)
        return block
    }

    static func row(title: String, description: String? = nil, control: FrameworkElement? = nil)
        -> (row: Grid, description: TextBlock) {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.verticalAlignment = .center
        words.spacing = 2
        words.children.append(text(title, isTitle: true))
        let detail = text(description ?? "")
        detail.visibility = (description ?? "").isEmpty ? .collapsed : .visible
        words.children.append(detail)
        row.children.append(words)
        if let control {
            control.verticalAlignment = .center
            try? Grid.setColumn(control, 1)
            row.children.append(control)
        }
        return (row, detail)
    }

    static func text(_ value: String, isTitle: Bool = false) -> TextBlock {
        let block = TextBlock()
        block.text = value
        block.fontSize = isTitle ? 13 : 12
        block.foreground = isTitle ? WindowsTheme.text.brush : WindowsTheme.secondaryText.brush
        if isTitle { block.fontWeight = UWP.FontWeight(weight: 500) }
        block.textWrapping = .wrap
        return block
    }

    static func toggle(named name: String) -> ToggleSwitch {
        let toggle = ToggleSwitch()
        toggle.onContent = ""
        toggle.offContent = ""
        toggle.minWidth = 0
        try? AutomationProperties.setName(toggle, name)
        return toggle
    }

    static func choice(named name: String, options: [(value: String, title: String)], selected: String,
                       pick: @escaping @MainActor (String) -> Void) -> Button {
        var captured: ComposerParts.ControlLabel?
        let current = options.first { $0.value == selected }?.title ?? ""
        let control = ComposerParts.control(title: current, chevron: true, tint: WindowsTheme.text, name: name) {
            captured = $0
        }
        let label = captured
        control.background = WindowsTheme.subtleFill.brush
        _ = control.resources?.insert("ButtonBackground", WindowsTheme.subtleFill.brush)
        label?.title.maxWidth = 220
        let menu = MenuFlyout()
        for option in options {
            let item = RadioMenuFlyoutItem()
            item.text = option.title
            item.groupName = name
            item.isChecked = option.value == selected
            item.click.addHandler { sender, _ in
                (sender as? RadioMenuFlyoutItem)?.isChecked = true
                label?.title.text = option.title
                pick(option.value)
            }
            menu.items.append(item)
        }
        control.flyout = menu
        return control
    }

    static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in action() }
        return button
    }
}

@MainActor
final class ConnectToMacSection {
    let view = StackPanel()
    var onOpen: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }

    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let linkField = TextBox()
    private let connectButton = Button()
    private let connectStatus = SettingsGroup.text("")
    private let pairedMacs: PairedMacsList

    init(directory: RemoteHostDirectory, log: QAEventLog) {
        self.directory = directory
        self.log = log
        pairedMacs = PairedMacsList(directory: directory, log: log)

        let content = StackPanel()
        content.spacing = 12
        content.children.append(SettingsGroup.text(L10n.string("Follow and drive another Mac's tasks here. On that Mac, open Settings › Remote, choose Pair…, then Copy link, and paste the link below.")))
        let entry = Grid()
        entry.columnSpacing = 8
        SidebarStyle.columns(entry, [SidebarStyle.star, SidebarStyle.auto])
        linkField.placeholderText = "yardlet-remote://pair?…"
        try? AutomationProperties.setName(linkField, L10n.string("Connection link"))
        entry.children.append(linkField)
        connectButton.content = L10n.string("Connect")
        try? AutomationProperties.setName(connectButton, L10n.string("Connect"))
        connectButton.click.addHandler { [weak self] _, _ in self?.connect() }
        try? Grid.setColumn(connectButton, 1)
        entry.children.append(connectButton)
        content.children.append(entry)
        connectStatus.visibility = .collapsed
        content.children.append(connectStatus)
        content.children.append(SettingsGroup.text(L10n.string("The link works once, for 5 minutes. Pair once while both computers are together; from then on this computer connects on the same network, over Tailscale or through the Yardlet server.")))
        view.children.append(SettingsGroup([content]).view)

        pairedMacs.onOpen = { [weak self] hostID in self?.onOpen(hostID) }
        pairedMacs.onRemove = { [weak self] hostID in self?.onRemove(hostID) }
        view.children.append(pairedMacs.view)
        followHosts()
    }

    func focusLink() {
        _ = try? linkField.focus(.programmatic)
    }

    func connect(link: URL) {
        linkField.text = link.absoluteString
        showStatus("")
        focusLink()
    }

    private func followHosts() {
        let hosts = withObservationTracking {
            directory.hosts
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHosts() }
        }
        pairedMacs.show(hosts)
    }

    private func showStatus(_ words: String) {
        connectStatus.text = words
        connectStatus.visibility = words.isEmpty ? .collapsed : .visible
    }

    private func connect() {
        guard connectButton.isEnabled else { return }
        let link = linkField.text
        guard !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        connectButton.isEnabled = false
        showStatus(L10n.string("Connecting…"))
        log.write("remote pairing")
        Task {
            defer { connectButton.isEnabled = true }
            do {
                let host = try await directory.pair(link: link)
                log.write("remote paired: \(host.name)")
                linkField.text = ""
                showStatus("")
                onOpen(host.id)
            } catch let failure as RemoteHostDirectory.PairingFailure {
                log.write("remote pairing failed: \(failure.message)")
                showStatus(failure.message)
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }
}
