import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorAddDialog {
    enum Start {
        case preset(ConnectorPreset)
        case program(ConnectorProgramDraft)
    }

    private let center: ConnectorCenter
    private let log = QAEventLog.shared
    private let dialog = ContentDialog()
    private let search = TextBox()
    private let list = StackPanel()
    private var expanded: String?
    private var busy: String?
    private var failure: (row: String, message: String)?
    private var typed: [String: String] = [:]
    private var onClose: () -> Void = {}
    private let windowHandle: @MainActor () -> UInt64
    private let start: Start?
    private let stage = Border()
    private let directory = StackPanel()
    private var page: (any ConnectorServicePage)?
    private var generation = 0
    private var showsOwnApps = false
    private var entryField: WinUI.Control?
    private var pressedRow: String?
    private let bridges: [(bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft)]
    private var registry: ConnectorRegistryList?

    private static let customID = "custom"
    private static let width = 540.0
    private static let height = 460.0
    private var room = ConnectorAddDialog.height

    init(center: ConnectorCenter, start: Start? = nil, query: String = "", expanded: String? = nil,
         windowHandle: @escaping @MainActor () -> UInt64) {
        self.center = center
        self.start = start
        self.expanded = expanded
        self.windowHandle = windowHandle
        bridges = center.installedLocalBridges
        search.text = query
    }

    func show(in owner: FrameworkElement, onClose: @escaping () -> Void) {
        self.onClose = onClose
        if let root = owner.xamlRoot { room = min(Self.height, max(220, Double(root.size.height) - 280)) }
        directory.spacing = 10
        directory.children.append(SettingsGroup.text(
            L10n.string("Pick a service. Sign-ins and keys stay on this computer, sealed for your Windows account.")))
        let registry = ConnectorRegistryList(center: center, onProgram: { [weak self] in self?.open($0) },
                                             onAdded: { [weak self] in self?.hide() })
        self.registry = registry
        let scroller = self.scroller(list)
        registry.isNearEnd = { scroller.verticalOffset > scroller.scrollableHeight - 400 }
        scroller.viewChanged.addHandler { [weak self] sender, _ in
            guard let sender = sender as? ScrollViewer,
                  sender.verticalOffset > sender.scrollableHeight - 400 else { return }
            self?.registry?.showMore()
        }
        search.textChanged.addHandler { [weak self] _, _ in self?.draw() }
        search.loaded.addHandler { sender, _ in _ = try? (sender as? TextBox)?.focus(.programmatic) }
        ListKeys.move(in: list, from: search)
        directory.children.append(SearchRow.style(search, words: L10n.string("Search services")))
        directory.children.append(scroller)
        list.spacing = 4
        stage.width = Self.width
        stage.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, self.goBack() else { return }
            args.handled = true
        }
        dialog.title = L10n.string("Add connector")
        _ = dialog.resources?.insert("ContentDialogMaxWidth", Self.width + 80)
        dialog.content = stage
        dialog.closeButtonText = L10n.string("Done")
        dialog.place(over: owner.xamlRoot)
        switch start {
        case .preset(let preset)? where Self.hasPage(preset): open(preset)
        case .program(let draft)?: open(draft)
        default:
            showDirectory()
            registry.start(query: query)
        }
        log.write("connector add: shown")
        Task {
            _ = try? await dialog.showAsync()?.get()
            registry.close()
            self.leavePage()
            self.onClose()
        }
    }

    private func hide() {
        try? dialog.hide()
    }

    private func scroller(_ content: FrameworkElement) -> ScrollViewer {
        let scroller = ScrollViewer()
        content.margin = Thickness(left: 0, top: 0, right: 14, bottom: 0)
        scroller.content = content
        scroller.maxHeight = room
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        return scroller
    }

    private func goBack() -> Bool {
        if page != nil {
            guard start == nil else { return false }
            showDirectory()
            return true
        }
        if let expanded {
            toggle(expanded)
            return true
        }
        guard !query.isEmpty else { return false }
        search.text = ""
        return true
    }

    private func leavePage() {
        page = nil
        generation += 1
    }

    private func showDirectory() {
        leavePage()
        draw()
        stage.child = directory
    }

    static func hasPage(_ preset: ConnectorPreset) -> Bool {
        [.googleAccount, .microsoftAccount, .appStoreConnectKey, .mailPassword].contains(preset.signIn) || preset.isZoom || preset.id == "slack"
    }

    private func makePage(_ preset: ConnectorPreset) -> any ConnectorServicePage {
        switch preset.signIn {
        case .googleAccount:
            GoogleConnectorPage(center: center, service: preset.localService) { [weak self] in
                if let mail = ConnectorPreset.preset(id: "imap-mail") { self?.open(mail) }
            }
        case .microsoftAccount: MicrosoftConnectorPage(center: center, service: preset.localService)
        case .appStoreConnectKey: AppStoreConnectPage(center: center, windowHandle: windowHandle)
        case .mailPassword: MailConnectorPage(center: center)
        default: preset.isZoom ? ZoomConnectorPage(center: center, product: preset) : SlackConnectorPage(center: center)
        }
    }

    private func open(_ preset: ConnectorPreset) {
        let subtitle = SettingsGroup.text(subtitle(of: preset))
        if preset.signIn == .registeredClient { subtitle.foreground = ComposerParts.orange.brush }
        let isGoogle = preset.signIn == .googleAccount
        show(makePage(preset), title: Self.title(of: preset), subtitle: subtitle,
             icon: ConnectorIcon.element(isGoogle ? "Google" : preset.name, presetID: preset.id,
                                         sources: isGoogle ? .google : nil, size: 34))
        log.write("connector add: page \(preset.id)")
    }

    private func open(_ draft: ConnectorProgramDraft) {
        let page = ConnectorProgramPage(center: center, draft: draft, onCancel: { [weak self] in self?.leaveProgram() },
                                        onAdded: { [weak self] in self?.hide() })
        show(page, title: ConnectorProgramWords.question(draft.name), subtitle: ConnectorProgramPage.subtitle(draft),
             icon: ConnectorIcon.element(draft.name, sources: ConnectorProgramPage.icons(draft), size: 34))
        log.write("connector add: program")
    }

    private func leaveProgram() {
        if start == nil { showDirectory() } else { hide() }
    }

    private func show(_ page: any ConnectorServicePage, title words: String, subtitle: FrameworkElement, icon: Border) {
        leavePage()
        self.page = page
        let title = SettingsGroup.groupTitle(words, isFirst: true)
        title.fontSize = 15
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let back = ConnectorSetupParts.back { [weak self] in self?.openDirectory() }
        back.loaded.addHandler { sender, _ in _ = try? (sender as? Button)?.focus(.programmatic) }
        let content = scroller(page.view)
        content.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        stage.child = ConnectorSetupParts.column(spacing: 10, [
            back, ConnectorIcon.leading(icon, ConnectorSetupParts.column(spacing: 2, [title, subtitle]), spacing: 12), content
        ])
        follow()
    }

    private func openDirectory() {
        showDirectory()
        if start != nil { registry?.start(query: query) }
    }

    private func follow() {
        guard let page else { return }
        generation += 1
        let current = generation
        withObservationTracking {
            page.refresh()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
    }

    private static func title(of preset: ConnectorPreset) -> String {
        switch preset.signIn {
        case .googleAccount: L10n.string("Connect Google")
        case .microsoftAccount: L10n.string("Connect Microsoft 365")
        default: preset.isZoom ? L10n.string("Connect Zoom") : L10n.format("Connect %@", preset.name)
        }
    }

    private func subtitle(of preset: ConnectorPreset) -> String {
        switch preset.signIn {
        case .microsoftAccount:
            center.microsoftBuiltInApp != nil ? L10n.string("Outlook, OneDrive, and Teams with one sign-in per account")
                : L10n.string("Outlook, OneDrive, and Teams with one Microsoft app")
        case .registeredClient: L10n.string("Needs an OAuth app of your own")
        default: ConnectorSetupGuide.summary(preset, gitHubSignIn: center.canSignInToGitHub) ?? ""
        }
    }

    private var query: String { search.text.trimmingCharacters(in: .whitespaces) }

    private func draw() {
        entryField = nil
        list.children.clear()
        let gitHubSignIn = center.canSignInToGitHub
        let oneClick = ConnectorSetupGuide.Kind.oneClick.presets(gitHubSignIn: gitHubSignIn)
            .filter { Self.offered($0, in: center) && ConnectorSetupGuide.matches($0, query: query) }
        let keys = ConnectorSetupGuide.Kind.key.presets(gitHubSignIn: gitHubSignIn)
            .filter { center.isAvailable($0) && ConnectorSetupGuide.matches($0, query: query) }
        let microsoftSignsIn = center.microsoftBuiltInApp != nil && ConnectorSetupGuide.matchesMicrosoft(query: query)
        let ownApps = ownAppRows()
        if !oneClick.isEmpty || microsoftSignsIn {
            list.children.append(heading(L10n.string("Connect in one click")))
            if microsoftSignsIn { list.children.append(microsoftRow()) }
            for preset in oneClick { list.children.append(presetRow(preset, kind: .oneClick)) }
        }
        let agents = bridges.filter { query.isEmpty || $0.bridge.name.localizedCaseInsensitiveContains(query) }
        if !agents.isEmpty {
            list.children.append(heading(ConnectorProgramWords.agents))
            list.children.append(SettingsGroup.text(ConnectorProgramWords.agentsCaption))
            for agent in agents { list.children.append(bridgeRow(agent.bridge, draft: agent.draft)) }
        }
        if !keys.isEmpty {
            list.children.append(heading(L10n.string("Paste a key or token")))
            for preset in keys { list.children.append(presetRow(preset, kind: .key)) }
        }
        if !ownApps.isEmpty { list.children.append(ownAppSection(ownApps)) }
        if oneClick.isEmpty, keys.isEmpty, ownApps.isEmpty, agents.isEmpty, !microsoftSignsIn {
            list.children.append(SettingsGroup.text(L10n.string("No service in the directory has that name. Add it by its address below.")))
        }
        if let registry {
            registry.show(query: query)
            list.children.append(registry.view)
        }
        list.children.append(heading(L10n.string("Another MCP server")))
        list.children.append(customRow())
    }

    static func offered(_ preset: ConnectorPreset, in center: ConnectorCenter) -> Bool {
        preset.signIn != .macPermission && center.isAvailable(preset)
    }

    private func setUpRow(_ title: String, summary: String?, preset: ConnectorPreset?, action: String? = nil,
                          icons: ConnectorIconSources? = nil) -> UIElement {
        let words = action ?? L10n.string("Set up…")
        let button = SettingsGroup.button(words) { [weak self] in
            if let preset { self?.open(preset) }
        }
        try? AutomationProperties.setName(button, title + ", " + words)
        let row = ConnectorIcon.leading(ConnectorIcon.element(title, presetID: preset?.id, sources: icons),
                                        SettingsGroup.row(title: title, description: summary, control: button).row)
        row.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        return row
    }

    private func bridgeRow(_ bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft) -> UIElement {
        let words = L10n.string("Review…")
        let button = SettingsGroup.button(words) { [weak self] in self?.open(draft) }
        try? AutomationProperties.setName(button, "\(bridge.name), \(words)")
        let row = ConnectorIcon.leading(ConnectorIcon.element(bridge.name),
                                        SettingsGroup.row(title: bridge.name, description: bridge.summary, control: button).row)
        row.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        return row
    }

    private func microsoftRow() -> UIElement {
        let preset = ConnectorPreset.preset(id: "outlook-mail")
        let signsIn = center.microsoftBuiltInApp != nil
        return setUpRow(L10n.string("Microsoft 365 · Outlook, OneDrive, Teams"),
                        summary: signsIn && center.microsoftAccounts.isEmpty
                            ? L10n.string("Sign in with Microsoft · personal and work accounts")
                            : preset.flatMap { ConnectorSettingsProjection.addSummary($0, in: center) },
                        preset: preset, action: signsIn ? L10n.string("Connect") : nil)
    }

    private func ownAppRows() -> [UIElement] {
        var rows: [UIElement] = []
        if ConnectorSetupGuide.matchesGoogle(query: query), let gmail = ConnectorPreset.preset(id: "gmail") {
            rows.append(googleNote())
            rows.append(setUpRow(L10n.string("Google · Gmail, Calendar, Drive"),
                                 summary: ConnectorSettingsProjection.addSummary(gmail, in: center), preset: gmail,
                                 icons: .google))
        }
        if center.microsoftBuiltInApp == nil, ConnectorSetupGuide.matchesMicrosoft(query: query) { rows.append(microsoftRow()) }
        if let slack = ConnectorPreset.preset(id: "slack"), ConnectorSetupGuide.matches(slack, query: query) {
            rows.append(setUpRow(slack.name, summary: ConnectorSettingsProjection.addSummary(slack, in: center), preset: slack))
        }
        if ConnectorSetupGuide.matchesZoom(query: query) {
            let added = center.zoomConnectors.count
            rows.append(setUpRow(L10n.string("Zoom · Meetings, Team Chat, Docs"),
                                 summary: added > 0 ? L10n.format("%lld products added", Int64(added))
                                     : L10n.string("A Zoom app of your own · reads only"),
                                 preset: ConnectorPreset.preset(id: "zoom-meetings")))
        }
        return rows
    }

    private func ownAppSection(_ rows: [UIElement]) -> UIElement {
        let title = L10n.string("Needs an OAuth app of your own")
        let expander = Expander()
        expander.header = title
        expander.horizontalAlignment = .stretch
        expander.horizontalContentAlignment = .stretch
        expander.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        expander.content = ConnectorSetupParts.column(spacing: 2, [
            SettingsGroup.text(L10n.string("These don't connect with a plain sign-in. A setup assistant takes you through registering the app with the service, then you paste its client ID here."))
        ] + rows)
        expander.isExpanded = showsOwnApps || !query.isEmpty
        try? AutomationProperties.setName(expander, title)
        guard query.isEmpty else { return expander }
        expander.expanding.addHandler { [weak self] _, _ in self?.showsOwnApps = true }
        expander.collapsed.addHandler { [weak self] _, _ in self?.showsOwnApps = false }
        return expander
    }

    private func googleNote() -> UIElement {
        let title = SettingsGroup.text(
            L10n.string("Gmail, Google Calendar, and Google Drive can't be connected with a plain Google sign-in."), isTitle: true)
        let name = L10n.string("Use claude.ai account connectors")
        let toggle = SettingsGroup.toggle(named: name)
        toggle.isOn = ClaudeAIConnectorPreference.isEnabled()
        toggle.toggled.addHandler { sender, _ in
            guard let toggle = sender as? ToggleSwitch else { return }
            UserDefaults.yardlet.set(toggle.isOn, forKey: ClaudeAIConnectorPreference.key)
        }
        let card = ConnectorSetupParts.card([
            title,
            SettingsGroup.text(L10n.string("Create a Personal Mode client for each Google account you use with agent tools.")),
            SettingsGroup.row(title: name, control: toggle).row
        ])
        card.borderBrush = ComposerParts.orange.brush
        card.margin = Thickness(left: 0, top: 6, right: 0, bottom: 4)
        return card
    }

    private func heading(_ words: String) -> TextBlock {
        let block = SettingsGroup.groupTitle(words)
        block.margin = Thickness(left: 0, top: 12, right: 0, bottom: 2)
        return block
    }

    private func presetRow(_ preset: ConnectorPreset, kind: ConnectorSetupGuide.Kind) -> UIElement {
        if Self.hasPage(preset) {
            return setUpRow(preset.name, summary: ConnectorSettingsProjection.addSummary(preset, in: center), preset: preset)
        }
        let panel = StackPanel()
        panel.spacing = 6
        panel.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        let isAdded = ConnectorSettingsProjection.isAdded(preset, in: center)
        let isOpen = expanded == preset.id
        let control: FrameworkElement
        if busy == preset.id {
            let ring = ProgressRing()
            ring.width = 16
            ring.height = 16
            ring.isActive = true
            control = ring
        } else if isAdded {
            let button = SettingsGroup.button(L10n.string("Added")) {}
            button.isEnabled = false
            control = button
        } else if kind == .oneClick {
            control = SettingsGroup.button(L10n.string("Connect")) { [weak self] in
                self?.add(row: preset.id, name: preset.name, serverURL: preset.serverURL, preset: preset)
            }
        } else {
            control = SettingsGroup.button(isOpen ? L10n.string("Cancel") : L10n.string("Connect")) { [weak self] in
                self?.toggle(preset.id)
            }
        }
        try? AutomationProperties.setName(control, "\(preset.name)")
        if !isOpen, pressedRow == preset.id { entryField = control as? WinUI.Control }
        panel.children.append(ConnectorIcon.leading(
            ConnectorIcon.element(preset.name, presetID: preset.id),
            SettingsGroup.row(title: preset.name, description: ConnectorSettingsProjection.addSummary(preset, in: center),
                              control: control).row))
        if isOpen, kind == .key, !isAdded {
            panel.children.append(keyEntry(preset))
            if let links = ConnectorSetupParts.links(of: preset) { panel.children.append(links) }
            if preset.acceptsRegisteredClient {
                panel.children.append(SettingsGroup.text(
                    L10n.string("You can also use an OAuth app of your own from the connector's menu after adding it.")))
            }
        }
        if let failure, failure.row == preset.id { panel.children.append(error(failure.message)) }
        return panel
    }

    private func keyEntry(_ preset: ConnectorPreset) -> UIElement {
        let key = Self.tokenKey(preset)
        let field = PasswordBox()
        field.placeholderText = preset.tokenQueryParameter == nil ? L10n.string("Paste a personal access token")
            : L10n.string("Paste your API key")
        try? AutomationProperties.setName(field, field.placeholderText)
        field.width = 280
        field.password = typed[key] ?? ""
        let connect = SettingsGroup.button(L10n.string("Connect")) { [weak self] in self?.addWithKey(preset) }
        let isBusy = busy == preset.id
        ConnectorSetupParts.enable(connect, !isBusy && ConnectorSettings.trimmed(typed[key]) != nil)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
            ConnectorSetupParts.enable(connect, !isBusy && ConnectorSettings.trimmed(field.password) != nil)
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let self, let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self.typed[key] = field.password
            self.addWithKey(preset)
        }
        entryField = field
        return ConnectorSetupParts.line(spacing: 6, [field, connect])
    }

    private static func tokenKey(_ preset: ConnectorPreset) -> String { "\(preset.id).token" }

    private func addWithKey(_ preset: ConnectorPreset) {
        guard let token = ConnectorSettings.trimmed(typed[Self.tokenKey(preset)]) else { return }
        add(row: preset.id, name: preset.name, serverURL: preset.serverURL, token: token, preset: preset)
    }

    private func customRow() -> UIElement {
        let panel = StackPanel()
        panel.spacing = 6
        panel.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        let isOpen = expanded == Self.customID
        let toggle = SettingsGroup.button(isOpen ? L10n.string("Cancel") : L10n.string("Add…")) { [weak self] in
            self?.toggle(Self.customID)
        }
        panel.children.append(SettingsGroup.row(title: L10n.string("Add by URL"),
                                                description: L10n.string("A remote MCP server (Streamable HTTP)"),
                                                control: toggle).row)
        guard isOpen else {
            if pressedRow == Self.customID { entryField = toggle }
            return panel
        }
        let name = field(L10n.string("Name"), key: "name")
        let url = field(L10n.string("MCP server URL"), key: "url", placeholder: "https://")
        entryField = failure?.row == Self.customID ? url : name
        let token = secret(L10n.string("Access token"), key: "token")
        let client = field(L10n.string("OAuth client ID"), key: "client")
        let clientSecret = secret(L10n.string("Client secret (optional)"), key: "secret")
        panel.children.append(name)
        panel.children.append(url)
        let note = SettingsGroup.text(L10n.string("Only for a server without a sign-in Yardlet can use: an access token, or an OAuth client you registered with it."))
        let details = Expander()
        details.header = L10n.string("Sign-in details (optional)")
        details.horizontalAlignment = .stretch
        details.horizontalContentAlignment = .stretch
        let inner = StackPanel()
        inner.spacing = 6
        inner.children.append(note)
        inner.children.append(token)
        inner.children.append(client)
        inner.children.append(clientSecret)
        inner.children.append(ConnectorSettings.redirectLine())
        details.content = inner
        panel.children.append(details)
        let add = SettingsGroup.button(L10n.string("Add and connect")) { [weak self] in
            self?.typed = ["name": name.text, "url": url.text, "token": token.password, "client": client.text,
                           "secret": clientSecret.password]
            self?.addCustom()
        }
        add.horizontalAlignment = .right
        panel.children.append(add)
        if let failure, failure.row == Self.customID { panel.children.append(error(failure.message)) }
        return panel
    }

    private func field(_ title: String, key: String, placeholder: String? = nil) -> TextBox {
        let field = TextBox()
        field.header = title
        field.placeholderText = placeholder ?? ""
        field.text = typed[key] ?? ""
        try? AutomationProperties.setName(field, title)
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? TextBox else { return }
            self?.typed[key] = field.text
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let self, let args, args.key == .enter, let field = sender as? TextBox else { return }
            args.handled = true
            self.typed[key] = field.text
            self.addCustom()
        }
        return field
    }

    private func secret(_ title: String, key: String) -> PasswordBox {
        let field = PasswordBox()
        field.header = title
        field.password = typed[key] ?? ""
        try? AutomationProperties.setName(field, title)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let self, let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self.typed[key] = field.password
            self.addCustom()
        }
        return field
    }

    private func error(_ message: String) -> TextBlock {
        let block = SettingsGroup.text(message)
        block.foreground = SidebarStyle.red.brush
        block.isTextSelectionEnabled = true
        return block
    }

    private func toggle(_ row: String) {
        expanded = expanded == row ? nil : row
        typed = [:]
        if failure?.row != row { failure = nil }
        redraw(row)
    }

    private func redraw(_ row: String) {
        pressedRow = row
        draw()
        guard let entryField, search.focusState == .unfocused else { return }
        try? list.updateLayout()
        _ = try? entryField.focus(.programmatic)
    }

    private func addCustom() {
        guard let url = ConnectorSettingsProjection.serverURL(from: typed["url"] ?? "") else {
            failure = (Self.customID, L10n.string("Enter a full URL, such as https://example.com"))
            redraw(Self.customID)
            return
        }
        let client = ConnectorSettings.trimmed(typed["client"]).map { (id: $0, secret: Optional(typed["secret"] ?? "")) }
        add(row: Self.customID, name: typed["name"] ?? "", serverURL: url, token: ConnectorSettings.trimmed(typed["token"]),
            client: client, preset: nil)
    }

    private func add(row: String, name: String, serverURL: URL, token: String? = nil,
                     client: (id: String, secret: String?)? = nil, preset: ConnectorPreset?) {
        guard busy == nil else { return }
        busy = row
        failure = nil
        redraw(row)
        log.write("connector add: \(preset?.id ?? "custom")")
        Task {
            do {
                let record = try await center.add(name: name, serverURL: serverURL, token: token, client: client,
                                                  preset: preset)
                center.connect(record.id)
                busy = nil
                hide()
            } catch {
                busy = nil
                failure = (row, error.localizedDescription)
                redraw(row)
            }
        }
    }
}
