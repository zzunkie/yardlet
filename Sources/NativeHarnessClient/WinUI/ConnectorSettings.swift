import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorSettings {
    let view = StackPanel()
    private let center: ConnectorCenter
    private let host: RemoteHostModel?
    private let externalAgents: ExternalAgentSettings?
    private let windowHandle: @MainActor () -> UInt64
    private let log = QAEventLog.shared
    private var generation = 0
    private var drawn: Drawn?
    private var entries: [UUID: ConnectorSettingsProjection.Entry] = [:]
    private var typed: [String: String] = [:]
    private var adding: ConnectorAddDialog?
    private var settingUp: RemoteConnectorDialog?
    private let imports: ConnectorImportList?
    private var tiles: ConnectorSetupTiles?
    private(set) var places: [String: FrameworkElement] = [:]

    private struct Row: Equatable {
        var id: UUID
        var name: String
        var displayName: String
        var presetID: String?
        var icons: ConnectorIconSources
        var detail: String?
        var state: ConnectorSettingsState
        var note: String?
        var deviceCode: String?
        var showsSwitch: Bool
        var isOn: Bool
        var action: String?
        var menu: [ConnectorSettingsProjection.MenuItem]
        var asksForKey: Bool
        var oauthClientID: String?
    }

    private struct Drawn: Equatable {
        var rows: [Row]
        var cannotRead: Bool
        var entries: [UUID: ConnectorSettingsProjection.Entry]
        var host: HostState?
    }

    private struct HostState: Equatable {
        var note: String
        var isEditable: Bool
        var setsUp: Bool
        var claudeAI: Bool
    }

    init(center: ConnectorCenter, externalAgents: ExternalAgentBridge?, windowHandle: @escaping @MainActor () -> UInt64) {
        self.center = center
        host = nil
        self.windowHandle = windowHandle
        self.externalAgents = externalAgents.map { ExternalAgentSettings(bridge: $0) }
        let imports = ConnectorImportList(center: center)
        self.imports = imports
        view.spacing = 8
        imports.onSetUp = { [weak self] in self?.setUp($0) }
        imports.onReview = { [weak self] in self?.add(start: .program($0)) }
        let tiles = ConnectorSetupTiles(tiles: ConnectorSetupTile.all(in: center)) { [weak self] in
            self?.add(start: .preset($0))
        }
        self.tiles = tiles
        places.merge(tiles.places) { first, _ in first }
        follow()
        view.loaded.addHandler { _, _ in
            Task { await center.loadNativeInventory() }
        }
    }

    init(host: RemoteHostModel, windowHandle: @escaping @MainActor () -> UInt64) {
        center = host.remoteConnectorCenter
        self.host = host
        self.windowHandle = windowHandle
        externalAgents = nil
        imports = nil
        view.spacing = 8
        follow()
    }

    private func follow() {
        generation += 1
        let current = generation
        let (state, offered, services) = withObservationTracking {
            (Drawn(rows: ConnectorSettingsState.ordered(center).map(row), cannotRead: center.cannotReadSavedSettings,
                   entries: entries, host: host.map(Self.state)),
             imports == nil ? [] : ConnectorImportList.offered(in: center),
             tiles == nil ? [] : ConnectorSetupTile.all(in: center))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        imports?.show(offered)
        tiles?.show(services)
        guard state != drawn else { return }
        drawn = state
        draw(state)
    }

    private static func state(of host: RemoteHostModel) -> HostState {
        HostState(note: host.remoteConnectorsNote, isEditable: host.canEditHostSettings,
                  setsUp: host.hostAccountsState?.connectorSetup == true,
                  claudeAI: host.hostAccountsState?.claudeAIConnectors ?? false)
    }

    private func action(_ record: ConnectorRecord, _ state: ConnectorSettingsState) -> String? {
        if let host {
            let reconnects = host.hostAccountsState?.connectorSetup == true && record.status != .connected
                && ConnectorSettingsProjection.signsInRemotely(record)
            return reconnects ? L10n.string("Reconnect") : nil
        }
        return switch state {
        case .needsSignIn, .notConnected, .error: ConnectorSettingsProjection.actionTitle(record, in: center)
        case .connected, .connecting, .waitingForBrowser: nil
        }
    }

    private func menu(_ record: ConnectorRecord) -> [ConnectorSettingsProjection.MenuItem] {
        if let host {
            return ConnectorSettingsProjection.remoteMenu(record, in: center,
                                                          canReconnect: host.hostAccountsState?.connectorSetup == true)
        }
        return ConnectorSettingsProjection.menu(record, in: center).filter {
            if case .privacySettings = $0 { false } else { true }
        }
    }

    private func row(_ record: ConnectorRecord) -> Row {
        let state = ConnectorSettingsState.make(record, in: center)
        return Row(
            id: record.id, name: record.name, displayName: record.displayName, presetID: record.presetID, icons: record.iconSources,
            detail: ConnectorSettingsProjection.detail(record, in: center), state: state,
            note: ConnectorSettingsState.note(record, in: center),
            deviceCode: state == .waitingForBrowser ? center.deviceCodes[record.id] : nil,
            showsSwitch: ConnectorSettingsProjection.showsSwitch(record, in: center), isOn: center.isOn(record.id),
            action: action(record, state), menu: menu(record),
            asksForKey: record.preset?.tokenQueryParameter != nil, oauthClientID: record.oauthClientID)
    }

    private func draw(_ state: Drawn) {
        view.children.clear()
        let intro = SettingsGroup.text(L10n.string("Tools of the services you connect here work in every task, whichever harness or account it uses."))
        intro.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
        view.children.append(intro)
        if let host = state.host { view.children.append(SettingsGroup.text(host.note)) }
        if state.cannotRead {
            let warning = SettingsGroup.text(L10n.format(
                "Yardlet couldn't read %@, so your saved connectors aren't shown. The file is left as it is, and changes made here are lost when Yardlet quits.",
                host == nil ? FileConnectorRepository.live().fileURL.nativePath
                    : "~/\(YardletProduct.storageDirectoryName)/connectors.json"))
            warning.foreground = ComposerParts.orange.brush
            view.children.append(warning)
        }

        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        let title = SettingsGroup.groupTitle(L10n.string("Your connectors"))
        title.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        title.verticalAlignment = .center
        header.children.append(title)
        if !state.rows.isEmpty, let add = addButton(state.host) {
            add.verticalAlignment = .bottom
            try? Grid.setColumn(add, 1)
            header.children.append(add)
        }
        view.children.append(header)
        places[SettingsSearch.Anchor.addConnector] = header

        if state.rows.isEmpty {
            let empty = StackPanel()
            empty.spacing = 10
            empty.horizontalAlignment = .center
            empty.padding = Thickness(left: 16, top: 12, right: 16, bottom: 12)
            let words = SettingsGroup.text(L10n.string("No connectors yet"), isTitle: true)
            words.horizontalAlignment = .center
            empty.children.append(words)
            if let add = addButton(state.host) {
                add.horizontalAlignment = .center
                empty.children.append(add)
            }
            view.children.append(SettingsGroup([empty]).view)
        } else {
            let group = SettingsGroup()
            for row in state.rows { group.append(draw(row, entry: state.entries[row.id], host: state.host)) }
            view.children.append(group.view)
            view.children.append(SettingsGroup.text(
                L10n.string("Claude Code tasks get changes from their next turn, and other tasks when they next start or resume.")))
        }

        if let imports { view.children.append(imports.view) }
        if let tiles { view.children.append(tiles.view) }

        let setting = YardletSetting.claudeAIConnectors
        let toggle = SettingsGroup.toggle(named: setting.title)
        toggle.isOn = state.host?.claudeAI ?? ClaudeAIConnectorPreference.isEnabled()
        toggle.isEnabled = state.host?.isEditable != false
        toggle.toggled.addHandler { [weak self] sender, _ in
            guard let toggle = sender as? ToggleSwitch else { return }
            if state.host == nil {
                UserDefaults.yardlet.set(toggle.isOn, forKey: ClaudeAIConnectorPreference.key)
            } else {
                self?.setOnHost(setting.id, to: toggle.isOn)
            }
        }
        let claude = SettingsGroup()
        places[setting.id] = claude.append(SettingsGroup.row(title: setting.title, description: setting.detail,
                                                             control: toggle).row)
        claude.view.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        view.children.append(claude.view)
        if let externalAgents {
            view.children.append(externalAgents.view)
            places[WindowsSettingsSearch.externalAgents] = externalAgents.view
        }
        let shown = state.rows.map { "\($0.name) \($0.state.word)" }.joined(separator: ", ")
        log.write((state.host == nil ? "" : "host ") + "settings connectors: \(shown)")
    }

    private func setOnHost(_ id: String, to isOn: Bool) {
        guard let host else { return }
        Task { [weak self] in
            guard await !host.performHostAccountMutation(.setHostConnector(id: id, enabled: isOn)), let self else { return }
            self.log.write("host settings connectors: switch refused")
            self.drawn = nil
            self.follow()
        }
    }

    private func addButton(_ host: HostState?) -> Button? {
        guard host?.setsUp != false else { return nil }
        let add = SettingsGroup.button(L10n.string("Add connector")) { [weak self] in
            guard let self else { return }
            if self.host == nil { self.add() } else { self.setUpOnHost() }
        }
        add.isEnabled = host?.isEditable != false
        return add
    }

    private func draw(_ row: Row, entry: ConnectorSettingsProjection.Entry?, host: HostState?) -> UIElement {
        let isEditable = host?.isEditable != false
        let isWorking = row.state == .connecting || row.state == .waitingForBrowser
        let grid = Grid()
        grid.columnSpacing = 10
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto,
                                    SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(SettingsGroup.text(row.name, isTitle: true))
        if let detail = row.detail {
            let line = SettingsGroup.text(detail)
            line.textWrapping = .noWrap
            line.textTrimming = .characterEllipsis
            words.children.append(line)
        }
        if case let .error(reason) = row.state {
            let line = SettingsGroup.text(reason)
            line.foreground = SidebarStyle.red.brush
            line.isTextSelectionEnabled = true
            words.children.append(line)
        } else if let note = row.note {
            let line = SettingsGroup.text(note)
            line.textWrapping = .noWrap
            line.textTrimming = .characterEllipsis
            try? ToolTipService.setToolTip(line, note)
            words.children.append(line)
        }
        if let code = row.deviceCode { words.children.append(gitHubCode(code)) }
        switch entry {
        case .token?: words.children.append(tokenEntry(row))
        case .client?: words.children.append(clientEntry(row))
        case nil: break
        }
        grid.children.append(ConnectorIcon.leading(
            ConnectorIcon.element(row.name, presetID: row.presetID, sources: row.icons, size: 30), words, spacing: 12))

        place(status(row.state), in: grid, column: 1)
        if row.showsSwitch {
            let toggle = SettingsGroup.toggle(named: row.name)
            toggle.isOn = row.isOn
            toggle.isEnabled = isEditable
            toggle.toggled.addHandler { [weak self] sender, _ in
                guard let self, let toggle = sender as? ToggleSwitch else { return }
                if self.host == nil {
                    self.center.setConnector(row.id, on: toggle.isOn)
                } else {
                    self.setOnHost(row.id.uuidString, to: toggle.isOn)
                }
            }
            place(toggle, in: grid, column: 2)
        }
        if host == nil, isWorking {
            place(SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.center.cancelConnect(row.id) },
                  in: grid, column: 3)
        } else if let action = row.action, entry == nil {
            let button = SettingsGroup.button(action) { [weak self] in self?.signIn(row.id) }
            button.isEnabled = isEditable && !isWorking
            place(button, in: grid, column: 3)
        }
        if !row.menu.isEmpty {
            let more = more(row, canReconnect: !isWorking)
            more.isEnabled = isEditable
            place(more, in: grid, column: 4)
        }
        try? AutomationProperties.setName(grid, row.displayName)
        return grid
    }

    private func place(_ element: FrameworkElement, in grid: Grid, column: Int32) {
        element.verticalAlignment = .center
        try? Grid.setColumn(element, column)
        grid.children.append(element)
    }

    private func status(_ state: ConnectorSettingsState) -> FrameworkElement {
        let panel = StackPanel()
        panel.orientation = .horizontal
        panel.spacing = 5
        if state == .connecting || state == .waitingForBrowser {
            let ring = ProgressRing()
            ring.width = 12
            ring.height = 12
            ring.minWidth = 12
            ring.minHeight = 12
            ring.isActive = true
            panel.children.append(ring)
        } else {
            let dot = Ellipse()
            dot.width = 7
            dot.height = 7
            dot.fill = Self.color(state).brush
            dot.verticalAlignment = .center
            panel.children.append(dot)
        }
        let word = SettingsGroup.text(state.word)
        word.textWrapping = .noWrap
        switch state {
        case .needsSignIn: word.foreground = ComposerParts.orange.brush
        case .error: word.foreground = SidebarStyle.red.brush
        default: break
        }
        panel.children.append(word)
        return panel
    }

    static func color(_ state: ConnectorSettingsState) -> ThemeColor {
        switch state {
        case .connected: SidebarStyle.green
        case .connecting, .waitingForBrowser: WindowsTheme.accent
        case .needsSignIn: SidebarStyle.orange
        case .error: SidebarStyle.red
        case .notConnected: WindowsTheme.tertiaryText
        }
    }

    private func gitHubCode(_ code: String) -> UIElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        line.children.append(SettingsGroup.text(L10n.string("Paste this code on GitHub's page:")))
        let value = SettingsGroup.text(code, isTitle: true)
        value.fontFamily = ConversationStyle.codeFont()
        value.isTextSelectionEnabled = true
        line.children.append(value)
        let copy = SettingsGroup.button(L10n.string("Copy")) { ConversationStyle.copy(code) }
        try? AutomationProperties.setName(copy, L10n.string("Copy the GitHub code"))
        line.children.append(copy)
        return line
    }

    private func tokenEntry(_ row: Row) -> UIElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        line.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        let key = "\(row.id.uuidString).token"
        let field = secretField(row.asksForKey ? L10n.string("API key") : L10n.string("Access token"), key: key)
        field.width = 260
        let connect: @MainActor @Sendable (PasswordBox) -> Void = { [weak self] field in
            guard let self, let value = Self.trimmed(field.password) else { return }
            self.finishEntry(row.id)
            Task { try? await self.center.useToken(value, for: row.id) }
        }
        field.keyDown.addHandler { sender, args in
            guard let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            connect(field)
        }
        line.children.append(field)
        line.children.append(SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.finishEntry(row.id) })
        line.children.append(SettingsGroup.button(L10n.string("Connect")) { connect(field) })
        return line
    }

    private func clientEntry(_ row: Row) -> UIElement {
        let panel = StackPanel()
        panel.spacing = 6
        panel.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        let fields = StackPanel()
        fields.orientation = .horizontal
        fields.spacing = 6
        let idKey = "\(row.id.uuidString).client"
        if typed[idKey] == nil { typed[idKey] = row.oauthClientID ?? "" }
        let id = textField(L10n.string("OAuth client ID"), key: idKey)
        id.width = 220
        fields.children.append(id)
        let secretKey = "\(row.id.uuidString).secret"
        let secret = secretField(L10n.string("Client secret (optional)"), key: secretKey)
        secret.width = 200
        fields.children.append(secret)
        let connect: @MainActor () -> Void = { [weak self] in
            guard let self, let clientID = Self.trimmed(self.typed[idKey]) else { return }
            let secret = self.typed[secretKey] ?? ""
            self.finishEntry(row.id)
            Task { try? await self.center.useRegisteredClient(id: clientID, secret: secret, for: row.id) }
        }
        let signIn = SettingsGroup.button(L10n.string("Sign in"), action: connect)
        ConnectorSetupParts.enable(signIn, Self.trimmed(typed[idKey]) != nil)
        id.textChanged.addHandler { sender, _ in
            ConnectorSetupParts.enable(signIn, Self.trimmed((sender as? TextBox)?.text) != nil)
        }
        id.keyDown.addHandler { [weak self] sender, args in
            guard let args, args.key == .enter, let field = sender as? TextBox else { return }
            args.handled = true
            self?.typed[idKey] = field.text
            connect()
        }
        secret.keyDown.addHandler { [weak self] sender, args in
            guard let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self?.typed[secretKey] = field.password
            connect()
        }
        panel.children.append(fields)
        panel.children.append(Self.redirectLine())
        let preset = row.presetID.flatMap { ConnectorPreset.preset(id: $0) }
        if let links = preset.flatMap({ ConnectorSetupParts.links(of: $0) }) { panel.children.append(links) }
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 6
        buttons.children.append(SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.finishEntry(row.id) })
        buttons.children.append(signIn)
        panel.children.append(buttons)
        return panel
    }

    static func redirectLine() -> UIElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        line.children.append(SettingsGroup.text(L10n.string("Redirect URL")))
        let address = ConnectorOAuth.registeredClientRedirectURI.absoluteString
        let value = SettingsGroup.text(address, isTitle: true)
        value.fontFamily = ConversationStyle.codeFont()
        value.isTextSelectionEnabled = true
        line.children.append(value)
        line.children.append(SettingsGroup.button(L10n.string("Copy")) { ConversationStyle.copy(address) })
        return line
    }

    private func textField(_ placeholder: String, key: String) -> TextBox {
        let field = TextBox()
        field.placeholderText = placeholder
        field.text = typed[key] ?? ""
        try? AutomationProperties.setName(field, placeholder)
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? TextBox else { return }
            self?.typed[key] = field.text
        }
        return field
    }

    private func secretField(_ placeholder: String, key: String) -> PasswordBox {
        let field = PasswordBox()
        field.placeholderText = placeholder
        field.password = typed[key] ?? ""
        try? AutomationProperties.setName(field, placeholder)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
        }
        return field
    }

    private func finishEntry(_ id: UUID) {
        entries[id] = nil
        typed = typed.filter { !$0.key.hasPrefix(id.uuidString) }
        follow()
    }

    private func enter(_ entry: ConnectorSettingsProjection.Entry, for id: UUID) {
        entries[id] = entry
        follow()
    }

    private func more(_ row: Row, canReconnect: Bool) -> Button {
        let button = Button()
        button.content = ComposerParts.glyph("\u{E712}", size: 14, color: WindowsTheme.text)
        try? AutomationProperties.setName(button, L10n.format("More for %@", row.displayName))
        let menu = MenuFlyout()
        for item in row.menu {
            if item == .remove, menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            let entry = MenuFlyoutItem()
            entry.text = item.title
            if case let .addMicrosoftAccount(enabled) = item { entry.isEnabled = enabled }
            if host != nil, item == .reconnect { entry.isEnabled = canReconnect }
            entry.click.addHandler { [weak self] _, _ in self?.choose(item, for: row) }
            menu.items.append(entry)
        }
        button.flyout = menu
        return button
    }

    private func choose(_ item: ConnectorSettingsProjection.MenuItem, for row: Row) {
        log.write("connector menu: \(row.name) \(item.title)")
        switch item {
        case .reloadTools: center.connect(row.id)
        case .reconnect:
            if host == nil { center.reconnect(row.id) } else { setUpOnHost(row.id) }
        case .disconnect: center.disconnect(row.id)
        case .accounts: setUp(row.id)
        case .privacySettings: break
        case .useToken: enter(.token, for: row.id)
        case .useClient: enter(.client, for: row.id)
        case .addMicrosoftAccount: _ = center.addAccount(services: [.outlookMail, .outlookCalendar, .oneDrive])
        case let .setupPage(url): WindowsBrowser.openLink(url)
        case .remove: confirmRemoval(row)
        }
    }

    private func signIn(_ id: UUID) {
        guard host == nil else { return setUpOnHost(id) }
        guard let record = center.connectors.first(where: { $0.id == id }) else { return }
        switch ConnectorSettingsProjection.signIn(record, in: center) {
        case .setUp: setUp(id)
        case let .enter(entry): enter(entry, for: id)
        case .reconnect: center.reconnect(id)
        case .connect: center.connect(id)
        }
    }

    private func setUp(_ id: UUID) {
        guard let preset = center.connectors.first(where: { $0.id == id })?.preset else { return }
        if !ConnectorAddDialog.hasPage(preset), let url = preset.setupURL {
            WindowsBrowser.openLink(url)
        } else {
            setUp(preset)
        }
    }

    private func setUp(_ preset: ConnectorPreset) {
        if ConnectorAddDialog.hasPage(preset) {
            add(start: .preset(preset))
        } else {
            add(query: preset.name, expanded: preset.id)
        }
    }

    private func setUpOnHost(_ id: UUID? = nil) {
        guard let host, settingUp == nil else { return }
        let record = id.flatMap { id in center.connectors.first { $0.id == id } }
        guard record != nil || id == nil else { return }
        let dialog = RemoteConnectorDialog(model: host, reconnecting: record, windowHandle: windowHandle)
        settingUp = dialog
        dialog.show(in: view) { [weak self] in self?.settingUp = nil }
    }

    private func confirmRemoval(_ row: Row) {
        guard let record = center.connectors.first(where: { $0.id == row.id }) else { return }
        let message = TextBlock()
        message.text = ConnectorSettingsProjection.removalMessage(record, in: center)
        message.textWrapping = .wrap
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", row.displayName)
        dialog.content = message
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            center.remove(row.id)
        }
    }

    func add(query: String = "", expanded: String? = nil, start: ConnectorAddDialog.Start? = nil) {
        let dialog = ConnectorAddDialog(center: center, start: start, query: query, expanded: expanded,
                                        windowHandle: windowHandle)
        adding = dialog
        dialog.show(in: view) { [weak self] in
            self?.adding = nil
            self?.drawn = nil
            self?.follow()
        }
    }

    static func trimmed(_ text: String?) -> String? {
        let value = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
