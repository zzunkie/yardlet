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
    private var saving: Set<UUID> = []
    private var adding: ConnectorAddDialog?
    private var settingUp: RemoteConnectorDialog?
    private let imports: ConnectorImportList?
    private var tiles: ConnectorSetupTiles?
    private let hostNote = SettingsGroup.text("")
    private let warning = Border()
    private let late = ConnectorSetupParts.problem()
    private let empty = Border()
    private let list = StackPanel()
    private let claudeSwitch = SettingsGroup.toggle(named: YardletSetting.claudeAIConnectors.title)
    private lazy var addButton = ConnectorSetupParts.button(L10n.string("Add connector"), glyph: "\u{E710}") { [weak self] in
        self?.addOrSetUp()
    }
    private lazy var firstAddButton = ConversationStyle.prominentButton(L10n.string("Add connector")) { [weak self] in
        self?.addOrSetUp()
    }
    private lazy var rows = KeyedRows<Line>(spacing: 0) { [unowned self] in self.line($0.row) }
    private lazy var more = ShowMoreButton { [weak self] in self?.showMore() }
    private var steps = ConnectorRowSteps()
    private var known: Set<UUID> = []
    private var isGrowing = false
    private var onRowsMade: (@MainActor () -> Void)?
    private var separators: [UUID: Border] = [:]
    private var switches: [UUID: ToggleSwitch] = [:]
    private var cancelPlace = NewPlace()
    private var opened: [UUID: Opened] = [:]
    private var controls: [UUID: [WinUI.Control]] = [:]
    private var order: [UUID] = []
    private var asked: [String: [Bool]] = [:]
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
        var isAsked = false
    }

    private struct Line: Equatable {
        var row: Row
        var entry: ConnectorSettingsProjection.Entry?
        var isEditable: Bool
    }

    private struct Opened {
        var entry: ConnectorSettingsProjection.Entry
        var view: FrameworkElement
        var fields: [WinUI.Control]
        var buttons: [WinUI.Control]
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
        build()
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
        build()
        follow()
    }

    private func follow() {
        generation += 1
        let current = generation
        let (state, offered, services, lateWords) = withObservationTracking {
            (Drawn(rows: ordered().map(row), cannotRead: center.cannotReadSavedSettings,
                   entries: entries, host: host.map(Self.state)),
             imports == nil ? [] : ConnectorImportList.offered(in: center),
             tiles == nil ? [] : ConnectorSetupTile.all(in: center),
             host == nil ? ConnectorLateWords.shared.words : nil)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        ConnectorSetupParts.show(lateWords, in: late)
        imports?.show(offered)
        tiles?.show(services)
        guard state != drawn else { return }
        drawn = state
        draw(state)
    }

    private func ordered() -> [ConnectorRecord] {
        Self.keeping(order, in: ConnectorSettingsState.ordered(center), id: \.id)
    }

    nonisolated static func keeping<Item>(_ order: [UUID], in items: [Item], id: (Item) -> UUID) -> [Item] {
        let known = order.compactMap { wanted in items.first { id($0) == wanted } }
        return known + items.filter { !order.contains(id($0)) }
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
            asksForKey: record.preset?.tokenQueryParameter != nil, oauthClientID: record.oauthClientID,
            isAsked: host?.isAskingConnector(record.id.uuidString) == true)
    }

    private func sortAnew() {
        order = []
        drawn = nil
        follow()
    }

    private func build() {
        view.loaded.addHandler { [weak self] _, _ in self?.sortAnew() }
        let intro = SettingsGroup.text(L10n.string("Tools of the services you connect here work in every task, whichever harness or account it uses."))
        intro.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
        warning.child = unreadWarning()

        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.minHeight = 22
        header.margin = Thickness(left: SettingsStyle.titleLeading, top: 12, right: 0, bottom: 0)
        let title = SettingsGroup.groupTitle(L10n.string("Your connectors"))
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        title.verticalAlignment = .center
        header.children.append(title)
        addButton.verticalAlignment = .center
        try? Grid.setColumn(addButton, 1)
        header.children.append(addButton)
        places[SettingsSearch.Anchor.addConnector] = header

        let blank = StackPanel()
        blank.spacing = 10
        blank.horizontalAlignment = .center
        blank.padding = Thickness(left: 16, top: 12, right: 16, bottom: 12)
        blank.children.append(ComposerParts.glyph(SettingsStyle.glyph(.connectors), size: 22))
        let words = SettingsGroup.text(L10n.string("No connectors yet"), isTitle: true)
        words.fontWeight = UWP.FontWeight(weight: 600)
        words.horizontalAlignment = .center
        blank.children.append(words)
        firstAddButton.horizontalAlignment = .center
        blank.children.append(firstAddButton)
        empty.child = SettingsGroup([blank]).view

        let group = SettingsGroup()
        group.append(rows.view, padding: 0)
        more.view.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        more.view.visibility = .collapsed
        list.spacing = view.spacing
        list.children.append(group.view)
        list.children.append(more.view)
        list.children.append(SettingsGroup.text(
            L10n.string("Claude Code tasks get changes from their next turn, and other tasks when they next start or resume.")))

        let setting = YardletSetting.claudeAIConnectors
        claudeSwitch.toggled.addHandler { [weak self] sender, _ in
            guard let self, let toggle = sender as? ToggleSwitch, toggle.isOn != self.usesClaudeAI else { return }
            if self.host == nil {
                UserDefaults.yardlet.set(toggle.isOn, forKey: ClaudeAIConnectorPreference.key)
            } else {
                self.setOnHost(setting.id, to: toggle.isOn)
            }
        }
        let claude = SettingsGroup()
        places[setting.id] = claude.append(SettingsGroup.row(title: setting.title, description: setting.detail,
                                                             control: claudeSwitch).row)
        claude.view.margin = Thickness(left: 0, top: SettingsStyle.look.partGap(16), right: 0, bottom: 0)
        if let externalAgents { places[WindowsSettingsSearch.externalAgents] = externalAgents.view }
        let parts: [UIElement?] = [intro, host == nil ? nil : hostNote, warning, header, late, empty, list, imports?.view, tiles?.view,
                                   claude.view, externalAgents?.view]
        for part in parts.compactMap({ $0 }) { view.children.append(part) }
    }

    private func unreadWarning() -> UIElement {
        let words = SettingsGroup.text(L10n.format(
            "Yardlet couldn't read %@, so your saved connectors aren't shown. The file is left as it is, and changes made here are lost when Yardlet quits.",
            host == nil ? FileConnectorRepository.live().fileURL.nativePath
                : "~/\(YardletProduct.storageDirectoryName)/connectors.json"))
        words.foreground = WindowsTheme.text.brush
        let mark = ComposerParts.glyph(ConversationStyle.Glyph.warning, color: ComposerParts.orange)
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        return ConversationStyle.marked(mark, words, spacing: 8)
    }

    private func draw(_ state: Drawn) {
        if let host = state.host { WholeWords.show(host.note, in: hostNote) }
        ConnectorSetupParts.show(warning, when: state.cannotRead)
        ConnectorSetupParts.show(empty, when: state.rows.isEmpty)
        ConnectorSetupParts.show(list, when: !state.rows.isEmpty)
        for (button, isFirst) in [(addButton, false), (firstAddButton, true)] {
            ConnectorSetupParts.show(button, when: state.host?.setsUp != false && state.rows.isEmpty == isFirst)
            ConnectorSetupParts.enable(button, state.host?.isEditable != false)
        }
        opened = opened.filter { state.entries[$0.key] == $0.value.entry }
        let held = HeldFocus(opened.values.flatMap { $0.fields + $0.buttons })
        let pressed = held == nil ? controls.first { Self.focused(in: $0.value) != nil } : nil
        let place = pressed.flatMap { Self.focused(in: $0.value) }
        order = state.rows.map(\.id)
        if !known.isEmpty, let added = order.lastIndex(where: { !known.contains($0) }) { steps.reach(added) }
        known = Set(order)
        if let last = order.lastIndex(where: { state.entries[$0] != nil || $0 == pressed?.key }) { steps.hold(last) }
        showRows(state)
        if let held { Task { held.restore() } }
        if let pressed { keepKeyboard(in: pressed.key, from: pressed.value, at: place) }
        for row in state.rows {
            if let toggle = switches[row.id], toggle.isOn != isOn(row.id) { toggle.isOn = isOn(row.id) }
        }
        claudeSwitch.isEnabled = state.host?.isEditable != false
        refreshSwitch()
        let shown = state.rows.map { "\(QAEventLog.masked($0.name)) \($0.state.word)" }.joined(separator: ", ")
        log.write((state.host == nil ? "" : "host ") + "settings connectors: \(shown)")
    }

    private func showRows(_ state: Drawn) {
        let shown = state.rows.prefix(steps.shown(of: state.rows.count))
        rows.show(shown.map { row in
            var still = row
            still.isOn = false
            return KeyedRows<Line>.Entry(id: row.id.uuidString, row: Line(row: still, entry: state.entries[row.id],
                                                                          isEditable: state.host?.isEditable != false))
        })
        for (index, row) in shown.enumerated() { separators[row.id]?.visibility = index == 0 ? .collapsed : .visible }
        more.show(steps.next(of: state.rows.count))
        ConnectorSetupParts.show(more.view, when: steps.hidesSome(of: state.rows.count))
        if shown.count < state.rows.count { log.write("settings connectors: \(shown.count) of \(state.rows.count) rows") }
        growSoon()
    }

    private func growSoon() {
        guard !isGrowing, let drawn, steps.isGrowing(to: drawn.rows.count) else { return }
        isGrowing = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard let self else { return }
            self.isGrowing = false
            if let drawn = self.drawn, self.steps.isGrowing(to: drawn.rows.count) {
                self.steps.grow()
                self.showRows(drawn)
            }
            guard !self.isGrowing, let action = self.onRowsMade else { return }
            self.onRowsMade = nil
            action()
        }
    }

    func whenRowsAreMade(_ action: @escaping @MainActor () -> Void) {
        guard isGrowing else { return action() }
        onRowsMade = action
    }

    private func showMore() {
        guard let drawn else { return }
        let first = steps.shown(of: drawn.rows.count), hadKeyboard = more.view.focusState != .unfocused
        steps.showMore()
        showRows(drawn)
        guard hadKeyboard, more.view.visibility == .collapsed, drawn.rows.indices.contains(first) else { return }
        try? view.updateLayout()
        _ = controls[drawn.rows[first].id]?.first { (try? $0.focus(.programmatic)) == true }
    }

    private static func focused(in controls: [WinUI.Control]) -> Int? {
        controls.firstIndex { $0.focusState != .unfocused }
    }

    private func keepKeyboard(in id: UUID, from before: [WinUI.Control], at place: Int? = nil) {
        guard entries[id] == nil, let now = controls[id], let first = now.first, before.first !== first else { return }
        let place = before.count == now.count ? place : nil
        try? view.updateLayout()
        let give: @MainActor () -> Void = {
            _ = ((place.map { [now[$0]] } ?? []) + now).first { (try? $0.focus(.programmatic)) == true }
        }
        if !WindowKeyboard.waits(for: view, give) { give() }
    }

    private var usesClaudeAI: Bool {
        asked[YardletSetting.claudeAIConnectors.id]?.last ?? drawn?.host?.claudeAI ?? ClaudeAIConnectorPreference.isEnabled()
    }

    private func isOn(_ id: UUID) -> Bool { asked[id.uuidString]?.last ?? center.isOn(id) }

    func refreshSwitch() {
        if claudeSwitch.isOn != usesClaudeAI { claudeSwitch.isOn = usesClaudeAI }
    }

    private func line(_ line: Line) -> FrameworkElement {
        let row = StackPanel(), separator = Border(), content = Border()
        separator.height = 1
        separator.background = WindowsTheme.separator.brush
        separator.margin = Thickness(left: 42, top: 0, right: 0, bottom: 0)
        separators[line.row.id] = separator
        content.padding = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        content.child = draw(line.row, entry: line.entry, isEditable: line.isEditable)
        row.children.append(separator)
        row.children.append(content)
        return row
    }

    private func setOnHost(_ id: String, to isOn: Bool) {
        guard let host else { return }
        asked[id, default: []].append(isOn)
        Task { [weak self] in
            let isDone = await host.performHostAccountMutation(.setHostConnector(id: id, enabled: isOn))
            guard let self else { return }
            if !isDone { self.log.write("host settings connectors: switch refused") }
            self.asked[id]?.removeFirst()
            if self.asked[id]?.isEmpty == true { self.asked[id] = nil }
            self.drawn = nil
            self.follow()
        }
    }

    private func addOrSetUp() {
        if host == nil { add() } else { setUpOnHost() }
    }

    private func draw(_ row: Row, entry: ConnectorSettingsProjection.Entry?, isEditable: Bool) -> UIElement {
        let isWorking = row.state == .connecting || row.state == .waitingForBrowser
        let grid = Grid()
        grid.columnSpacing = 10
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(SettingsGroup.text(row.name, isTitle: true))
        if let detail = row.detail { words.children.append(MiddleLabel(detail, size: 12, weight: 400).view) }
        if case let .error(reason) = row.state {
            let line = SettingsGroup.prose(reason)
            line.foreground = SidebarStyle.red.brush
            words.children.append(line)
        } else if let note = row.note {
            words.children.append(ConnectorSetupParts.short(note))
        }
        if let code = row.deviceCode { words.children.append(gitHubCode(code)) }
        if let entry { words.children.append(self.entry(entry, for: row)) }
        grid.children.append(ConnectorIcon.leading(
            ConnectorIcon.element(row.name, presetID: row.presetID, sources: row.icons, size: 30), words, spacing: 12))

        var controls = [status(row.state)]
        var pressed: [WinUI.Control] = []
        switches[row.id] = nil
        if row.showsSwitch {
            let toggle = SettingsGroup.toggle(named: row.name)
            toggle.isOn = isOn(row.id)
            toggle.isEnabled = isEditable
            switches[row.id] = toggle
            toggle.toggled.addHandler { [weak self] sender, _ in
                guard let self, let toggle = sender as? ToggleSwitch, toggle.isOn != self.isOn(row.id) else { return }
                guard !row.isAsked else { return toggle.isOn = self.isOn(row.id) }
                if self.host == nil {
                    self.center.setConnector(row.id, on: toggle.isOn)
                } else {
                    self.setOnHost(row.id.uuidString, to: toggle.isOn)
                }
            }
            controls.append(toggle)
        }
        if host == nil, isWorking {
            let cancel = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in
                guard let self, self.cancelPlace.takesPress else { return }
                self.cancelPlace.appear()
                self.center.cancelConnect(row.id)
            }
            pressed.append(cancel)
            controls.append(cancel)
        } else if let action = row.action, entry == nil {
            let button = SettingsGroup.button(action) { [weak self] in
                if !row.isAsked, self?.cancelPlace.takesPress == true { self?.signIn(row.id) }
            }
            try? AutomationProperties.setName(button, "\(row.displayName), \(action)")
            button.isEnabled = isEditable && !isWorking
            pressed.append(button)
            controls.append(button)
        }
        if !row.menu.isEmpty {
            let more = more(row, canReconnect: !isWorking)
            ConnectorSetupParts.enable(more, isEditable)
            if row.isAsked { more.flyout = nil }
            pressed.append(more)
            controls.append(more)
        }
        if let toggle = switches[row.id] { pressed.append(toggle) }
        self.controls[row.id] = pressed
        let line = ConnectorSetupParts.line(spacing: 10, controls)
        line.verticalAlignment = .center
        PressUnderWay.show(row.isAsked, on: line)
        try? Grid.setColumn(line, 1)
        grid.children.append(line)
        SettingsGroup.wrapControl(of: grid)
        try? AutomationProperties.setName(grid, row.displayName)
        return grid
    }

    private func entry(_ entry: ConnectorSettingsProjection.Entry, for row: Row) -> UIElement {
        let made = opened[row.id] ?? (entry == .token ? tokenEntry(row) : clientEntry(row))
        opened[row.id] = made
        var index: UInt32 = 0
        if let place = made.view.parent as? StackPanel, place.children.indexOf(made.view, &index) { place.children.removeAt(index) }
        return made.view
    }

    private func status(_ state: ConnectorSettingsState) -> FrameworkElement {
        let word = ConnectorSetupParts.word(state.word)
        switch state {
        case .needsSignIn: word.foreground = ComposerParts.orange.brush
        case .error: word.foreground = SidebarStyle.red.brush
        default: break
        }
        let isWorking = state == .connecting || state == .waitingForBrowser
        let mark: FrameworkElement = if isWorking { ConnectorSetupParts.ring(12) } else { ConnectorSetupParts.dot(state) }
        return ConnectorSetupParts.line(spacing: 5, [mark, word])
    }

    static func color(_ state: ConnectorSettingsState) -> ThemeColor {
        switch state {
        case .connected: SidebarStyle.green
        case .connecting, .waitingForBrowser: WindowsTheme.accent
        case .needsSignIn: SidebarStyle.orange
        case .error: SidebarStyle.red
        case .notConnected: WindowsTheme.secondaryText
        }
    }

    private func gitHubCode(_ code: String) -> UIElement {
        let value = SettingsGroup.text(code, isTitle: true, selectable: true)
        value.fontFamily = ConversationStyle.codeFont()
        let words = SettingsGroup.text(L10n.string("Paste this code on GitHub's page:"))
        words.verticalAlignment = .center
        let line = ConnectorSetupParts.ending(words, [
            value, ConnectorSetupParts.copyButton(named: L10n.string("Copy the GitHub code")) { code }
        ])
        line.horizontalAlignment = .left
        return line
    }

    private func tokenEntry(_ row: Row) -> Opened {
        let key = "\(row.id.uuidString).token"
        let field = secretField(row.asksForKey ? L10n.string("API key") : L10n.string("Access token"), key: key)
        let send: @MainActor () -> Void = { [weak self] in
            guard let self, let value = Self.trimmed(self.typed[key]) else { return }
            self.save(row.id) { try await $0.useToken(value, for: row.id) }
        }
        let connect = ConversationStyle.prominentButton(L10n.string("Connect"), action: send)
        ConnectorSetupParts.enable(connect, Self.trimmed(typed[key]) != nil)
        field.passwordChanged.addHandler { sender, _ in
            ConnectorSetupParts.enable(connect, Self.trimmed((sender as? PasswordBox)?.password) != nil)
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self?.typed[key] = field.password
            send()
        }
        let cancel = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.finishEntry(row.id) }
        let line = ConnectorSetupParts.ending(field, [cancel, connect])
        line.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        return Opened(entry: .token, view: line, fields: [field], buttons: [cancel, connect])
    }

    private func clientEntry(_ row: Row) -> Opened {
        let idKey = "\(row.id.uuidString).client", secretKey = "\(row.id.uuidString).secret"
        if typed[idKey] == nil { typed[idKey] = row.oauthClientID ?? "" }
        let id = textField(L10n.string("OAuth client ID"), key: idKey)
        let secret = secretField(L10n.string("Client secret (optional)"), key: secretKey)
        let connect: @MainActor () -> Void = { [weak self] in
            guard let self, let clientID = Self.trimmed(self.typed[idKey]) else { return }
            let secret = self.typed[secretKey] ?? ""
            self.save(row.id) { try await $0.useRegisteredClient(id: clientID, secret: secret, for: row.id) }
        }
        let signIn = ConversationStyle.prominentButton(L10n.string("Sign in"), action: connect)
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
        let cancel = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.finishEntry(row.id) }
        let preset = row.presetID.flatMap { ConnectorPreset.preset(id: $0) }
        let parts: [UIElement?] = [
            ConnectorSetupParts.columns([id, secret], count: 2, spacing: 6), Self.redirectLine(),
            preset.flatMap { ConnectorSetupParts.links(of: $0) },
            ConnectorSetupParts.ending(StackPanel(), [cancel, signIn])
        ]
        let panel = ConnectorSetupParts.column(spacing: 6, parts.compactMap { $0 })
        panel.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        return Opened(entry: .client, view: panel, fields: [id, secret], buttons: [cancel, signIn])
    }

    static func redirectLine() -> UIElement {
        let address = ConnectorOAuth.registeredClientRedirectURI.absoluteString
        let value = ConnectorSetupParts.code(address)
        value.foreground = WindowsTheme.text.brush
        value.verticalAlignment = .center
        let title = SettingsGroup.text(L10n.string("Redirect URL"))
        title.verticalAlignment = .center
        let line = ConnectorIcon.leading(title, ConnectorSetupParts.ending(value, [
            ConnectorSetupParts.copyButton(named: L10n.string("Copy redirect URL")) { address }
        ]), spacing: 6)
        line.horizontalAlignment = .left
        return line
    }

    private func textField(_ placeholder: String, key: String) -> TextBox {
        let field = TextBox()
        DroppedWords.take(on: field)
        field.placeholderText = placeholder
        field.text = typed[key] ?? ""
        ConnectorSetupParts.compact(field)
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
        ConnectorSetupParts.compact(field)
        try? AutomationProperties.setName(field, placeholder)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
        }
        return field
    }

    private func save(_ id: UUID, _ keep: @escaping @MainActor (ConnectorCenter) async throws -> Void) {
        guard saving.insert(id).inserted else { return }
        Task { [weak self, center] in
            let isKept = (try? await keep(center)) != nil
            guard let self else { return }
            self.saving.remove(id)
            if isKept { self.finishEntry(id) }
        }
    }

    private func finishEntry(_ id: UUID) {
        let wasTyping = opened[id].map { ($0.fields + $0.buttons).contains { $0.focusState != .unfocused } } ?? false
        entries[id] = nil
        typed = typed.filter { !$0.key.hasPrefix(id.uuidString) }
        follow()
        if wasTyping { keepKeyboard(in: id, from: []) }
    }

    private func enter(_ entry: ConnectorSettingsProjection.Entry, for id: UUID) {
        entries[id] = entry
        follow()
        try? view.updateLayout()
        _ = try? opened[id]?.fields.first?.focus(.programmatic)
    }

    private func more(_ row: Row, canReconnect: Bool) -> Button {
        let button = ConnectorSetupParts.more(L10n.format("More for %@", row.displayName))
        let menu = DesignMenus.menu(of: .settingsLook)
        for item in row.menu {
            if item == .remove, menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            let entry = MenuFlyoutItem()
            entry.text = item.title
            if case let .addMicrosoftAccount(enabled) = item { entry.isEnabled = enabled }
            if item == .reloadTools || host != nil && item == .reconnect { entry.isEnabled = canReconnect }
            entry.click.addHandler { [weak self] _, _ in self?.choose(item, for: row) }
            menu.items.append(entry)
        }
        button.flyout = menu
        return button
    }

    private func choose(_ item: ConnectorSettingsProjection.MenuItem, for row: Row) {
        log.write("connector menu: \(QAEventLog.masked(row.name)) \(item.title)")
        switch item {
        case .reloadTools: center.connect(row.id)
        case .reconnect:
            if host == nil { center.reconnect(row.id) } else { setUpOnHost(row.id) }
        case .disconnect: center.disconnect(row.id)
        case .accounts: setUp(row.id)
        case let .mailSignature(accountID, address): editSignature(accountID: accountID, address: address)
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
        cancelPlace.appear()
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

    private func editSignature(accountID: UUID, address: String) {
        let store = MailSignaturesStore(defaults: .yardlet)
        let box = TextBox()
        box.acceptsReturn = true
        box.textWrapping = .wrap
        box.minHeight = 96
        box.maxHeight = 180
        box.placeholderText = L10n.string("Leave blank to omit the signature.")
        box.text = store.signature(for: accountID) ?? ""
        try? AutomationProperties.setName(box, L10n.string("Mail signature"))
        let note = SettingsGroup.text(L10n.string("Added automatically to new messages, replies, and forwards from this account. Leave blank to omit it."))
        let body = StackPanel()
        body.spacing = 8
        body.children.append(SettingsGroup.text(address, isTitle: true))
        body.children.append(box)
        body.children.append(note)
        let dialog = ContentDialog()
        dialog.title = L10n.string("Mail signature")
        dialog.content = body
        dialog.primaryButtonText = L10n.string("Save")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            store.setSignature(box.text, for: accountID)
        }
    }

    private func confirmRemoval(_ row: Row) {
        guard let record = center.connectors.first(where: { $0.id == row.id }) else { return }
        let message = TextBlock()
        WholeWords.show(ConnectorSettingsProjection.removalMessage(record, in: center), in: message)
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
            self?.sortAnew()
        }
    }

    static func trimmed(_ text: String?) -> String? {
        let value = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
