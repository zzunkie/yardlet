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
    private lazy var still = StillPlace([stage], in: dialog)
    private let directory = StackPanel()
    private var page: (any ConnectorServicePage)?
    private var generation = 0
    private var showsOwnApps = false
    private var showsSignInDetails = false
    private var form: [ConnectorField] = []
    private var entryField: WinUI.Control?
    private var searchStandsIn = false
    private var offerAdding: @MainActor () -> Void = {}
    private var problem: FrameworkElement?
    private var pressedRow: String?
    private let bridges: [(bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft)]
    private var registry: ConnectorRegistryList?
    private var claudeSwitch: ToggleSwitch?
    private let late = ConnectorSetupParts.problem()
    private var isClosed = false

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
        directory.children.append(late)
        followLate()
        let registry = ConnectorRegistryList(center: center, onProgram: { [weak self] in self?.open($0) },
                                             onAdded: { [weak self] in self?.hideUnlessAtWork() })
        self.registry = registry
        let scroller = self.scroller(list)
        registry.isNearEnd = { scroller.verticalOffset > scroller.scrollableHeight - 400 }
        scroller.viewChanged.addHandler { [weak self] sender, _ in
            guard let sender = sender as? ScrollViewer,
                  sender.verticalOffset > sender.scrollableHeight - 400 else { return }
            self?.registry?.showMore()
        }
        search.textChanged.addHandler { [weak self] _, _ in
            self?.searchStandsIn = false
            self?.draw()
        }
        search.lostFocus.addHandler { [weak self] sender, _ in
            if (sender as? TextBox)?.focusState == .unfocused { self?.searchStandsIn = false }
        }
        search.loaded.addHandler { [weak self] sender, _ in
            _ = try? (sender as? TextBox)?.focus(.programmatic)
            if self?.expanded != nil { Task { try? self?.entryField?.startBringIntoView() } }
        }
        ListKeys.move(in: list, from: search)
        directory.children.append(SearchRow.style(search, words: L10n.string("Search services")))
        directory.children.append(scroller)
        list.spacing = 22
        list.padding = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        stage.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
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
        ShownPreferences.shared.follow({ _ = $0.usesClaudeAIConnectors }) { [weak self] in
            let isOn = ClaudeAIConnectorPreference.isEnabled()
            if let toggle = self?.claudeSwitch, toggle.isOn != isOn { toggle.isOn = isOn }
            return self != nil
        }
        log.write("connector add: shown")
        Task {
            _ = try? await dialog.showAsync()?.get()
            registry.close()
            self.isClosed = true
            if self.page == nil { ConnectorLateWords.shared.clear() }
            self.leavePage()
            self.onClose()
        }
    }

    private func followLate() {
        guard !isClosed else { return }
        let words = withObservationTracking { ConnectorLateWords.shared.words } onChange: { [weak self] in
            Task { @MainActor in self?.followLate() }
        }
        ConnectorSetupParts.show(words, in: late)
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
        page?.leave()
        page = nil
        generation += 1
    }

    private func showDirectory() {
        leavePage()
        still.appear()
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
        still.appear()
        ConnectorLateWords.shared.clear()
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
        offerAdding = {}
        problem = nil
        form = []
        list.children.clear()
        let gitHubSignIn = center.canSignInToGitHub
        let oneClick = ConnectorSetupGuide.Kind.oneClick.presets(gitHubSignIn: gitHubSignIn)
            .filter { Self.offered($0, in: center) && ConnectorSetupGuide.matches($0, query: query) }
        let keys = ConnectorSetupGuide.Kind.key.presets(gitHubSignIn: gitHubSignIn)
            .filter { center.isAvailable($0) && ConnectorSetupGuide.matches($0, query: query) }
        let microsoftSignsIn = center.microsoftBuiltInApp != nil && ConnectorSetupGuide.matchesMicrosoft(query: query)
        if !oneClick.isEmpty || microsoftSignsIn {
            var parts: [FrameworkElement] = []
            if microsoftSignsIn { parts.append(Self.card([microsoftRow()])) }
            if !oneClick.isEmpty {
                parts.append(ConnectorSetupParts.columns(oneClick.map(tile), count: 2, spacing: 8, rowSpacing: 8))
            }
            list.children.append(section(L10n.string("Connect in one click"), caption: L10n.string(
                "Yardlet adds the service at once. For one with a sign-in, your browser opens: sign in and allow, and that is all."),
                                         parts))
        }
        let agents = bridges.filter { query.isEmpty || $0.bridge.name.localizedCaseInsensitiveContains(query) }
        if !agents.isEmpty {
            list.children.append(section(ConnectorProgramWords.agents, caption: ConnectorProgramWords.agentsCaption,
                                         [Self.card(agents.map { bridgeRow($0.bridge, draft: $0.draft) })]))
        }
        if !keys.isEmpty {
            list.children.append(section(
                L10n.string("Paste a key or token"),
                caption: L10n.string("Create one with the service, paste it, and Yardlet connects."),
                [Self.card(keys.map(keyRow))]))
        }
        let ownApps = ownAppSection()
        if let ownApps { list.children.append(ownApps) }
        if oneClick.isEmpty, keys.isEmpty, ownApps == nil, agents.isEmpty, !microsoftSignsIn {
            list.children.append(SettingsGroup.text(L10n.string("No service in the directory has that name. Add it by its address below.")))
        }
        if let registry {
            registry.show(query: query)
            list.children.append(registry.view)
        }
        list.children.append(section(L10n.string("Another MCP server"), [Self.card([customRow()])]))
    }

    private func section(_ title: String, caption: String? = nil, _ parts: [FrameworkElement]) -> StackPanel {
        parts.first?.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        let head: [UIElement?] = [ConnectorSetupParts.heading(title), caption.map { SettingsGroup.text($0) }]
        return ConnectorSetupParts.column(spacing: 6, head.compactMap { $0 } + parts)
    }

    private static func card(_ rows: [UIElement]) -> Border {
        ConnectorSetupParts.list(rows, inset: 34)
    }

    private func row(_ icon: Border, _ title: String, summary: String?, control: FrameworkElement) -> Grid {
        let (row, detail) = SettingsGroup.row(title: title, description: summary, control: control)
        ConnectorSetupParts.shorten(detail)
        return ConnectorIcon.leading(icon, row)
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
        return row(ConnectorIcon.element(title, presetID: preset?.id, sources: icons), title, summary: summary, control: button)
    }

    private func bridgeRow(_ bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft) -> UIElement {
        let words = L10n.string("Review…")
        let button = SettingsGroup.button(words) { [weak self] in self?.open(draft) }
        try? AutomationProperties.setName(button, "\(bridge.name), \(words)")
        return row(ConnectorIcon.element(bridge.name), bridge.name, summary: bridge.summary, control: button)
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
                                 summary: added > 0 ? L10n.counted(added, "%lld product added", "%lld products added")
                                     : L10n.string("A Zoom app of your own · reads only"),
                                 preset: ConnectorPreset.preset(id: "zoom-meetings")))
        }
        return rows
    }

    private func ownAppSection() -> UIElement? {
        let rows = ownAppRows()
        guard !rows.isEmpty else { return nil }
        let words = L10n.string("Needs an OAuth app of your own")
        let names = ConnectorSetupParts.short(ConnectorSetupGuide.ownAppNames(microsoftBuiltIn: center.microsoftBuiltInApp != nil))
        names.verticalAlignment = .center
        try? Grid.setColumn(names, 1)
        let title = Grid()
        title.columnSpacing = 8
        SidebarStyle.columns(title, [SidebarStyle.auto, SidebarStyle.star])
        title.children.append(ConnectorSetupParts.heading(words))
        title.children.append(names)
        let contents = ConnectorSetupParts.column()
        if ConnectorSetupGuide.matchesGoogle(query: query) { contents.children.append(googleNote()) }
        contents.children.append(Self.card(rows))
        let note = SettingsGroup.text(L10n.string("These don't connect with a plain sign-in. A setup assistant takes you through registering the app with the service, then you paste its client ID here."))
        let isSearching = !query.isEmpty
        return ConnectorSetupParts.fold(title, name: words, isOpen: showsOwnApps || isSearching, note: note, contents) {
            [weak self] isOpen in
            guard !isSearching else { return }
            self?.showsOwnApps = isOpen
            if isOpen { Task { try? contents.startBringIntoView() } }
        }
    }

    private func googleNote() -> UIElement {
        let title = SettingsGroup.text(
            L10n.string("Gmail, Google Calendar, and Google Drive can't be connected with a plain Google sign-in."), isTitle: true)
        title.fontWeight = UWP.FontWeight(weight: 600)
        let mark = ComposerParts.glyph(ConversationStyle.Glyph.info, size: 14, color: ComposerParts.orange)
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        let name = L10n.string("Use claude.ai account connectors")
        let toggle = SettingsGroup.toggle(named: name)
        toggle.isOn = ClaudeAIConnectorPreference.isEnabled()
        claudeSwitch = toggle
        toggle.toggled.addHandler { sender, _ in
            guard let toggle = sender as? ToggleSwitch, toggle.isOn != ClaudeAIConnectorPreference.isEnabled() else { return }
            UserDefaults.yardlet.set(toggle.isOn, forKey: ClaudeAIConnectorPreference.key)
        }
        let card = ConnectorSetupParts.card([
            ConversationStyle.marked(mark, title, spacing: 8),
            SettingsGroup.text(L10n.string("Create a Personal Mode client for each Google account you use with agent tools.")),
            SettingsGroup.row(title: name, control: toggle).row
        ])
        card.background = ConversationStyle.orange.opacity(0.08).brush
        card.borderBrush = ConversationStyle.orange.opacity(0.25).brush
        return card
    }

    private func control(_ preset: ConnectorPreset, _ title: String, action: @escaping @MainActor () -> Void) -> FrameworkElement {
        guard busy != preset.id else { return ConnectorSetupParts.ring() }
        guard !ConnectorSettingsProjection.isAdded(preset, in: center) else { return SettingsGroup.text(L10n.string("Connector added")) }
        let button = SettingsGroup.button(title, action: action)
        try? AutomationProperties.setName(button, "\(preset.name), \(title)")
        ConnectorSetupParts.enable(button, busy == nil)
        if pressedRow == preset.id { entryField = button }
        return button
    }

    private func told(_ words: String) -> TextBlock {
        let block = ConnectorSetupParts.problem(words)
        if !words.isEmpty { problem = block }
        return block
    }

    private func tile(_ preset: ConnectorPreset) -> FrameworkElement {
        let words = ConnectorSetupParts.column(spacing: 1, [ConnectorSetupParts.short(preset.name, isTitle: true)])
        words.verticalAlignment = .center
        if let summary = ConnectorSettingsProjection.addSummary(preset, in: center) {
            words.children.append(ConnectorSetupParts.short(summary))
        }
        let control = control(preset, L10n.string("Connect")) { [weak self] in
            self?.add(row: preset.id, name: preset.name, serverURL: preset.serverURL, preset: preset)
        }
        let row = ConnectorIcon.leading(ConnectorIcon.element(preset.name, presetID: preset.id, size: 22),
                                        ConnectorSetupParts.ending(words, [control]), spacing: 8)
        row.minHeight = 44
        let failure = failure?.row == preset.id ? failure?.message : nil
        let tile = ConnectorSetupParts.card([row] + (failure.map { [told($0)] } ?? []), spacing: 0)
        tile.padding = Thickness(left: 10, top: 0, right: 10, bottom: failure == nil ? 0 : 8)
        tile.verticalAlignment = .top
        return tile
    }

    private func keyRow(_ preset: ConnectorPreset) -> UIElement {
        let summary = ConnectorSettingsProjection.addSummary(preset, in: center)
        guard !Self.hasPage(preset) else { return setUpRow(preset.name, summary: summary, preset: preset) }
        let isOpen = expanded == preset.id && !ConnectorSettingsProjection.isAdded(preset, in: center)
        let control = control(preset, L10n.string(isOpen ? "Cancel" : "Connect")) { [weak self] in self?.toggle(preset.id) }
        let panel = ConnectorSetupParts.column(spacing: 8, [
            row(ConnectorIcon.element(preset.name, presetID: preset.id), preset.name, summary: summary, control: control)
        ])
        let entry = ConnectorSetupParts.column()
        entry.margin = Thickness(left: 34, top: 0, right: 0, bottom: 0)
        if isOpen {
            entry.children.append(keyEntry(preset))
            if let links = ConnectorSetupParts.links(of: preset) { entry.children.append(links) }
            if preset.acceptsRegisteredClient {
                entry.children.append(SettingsGroup.text(
                    L10n.string("You can also use an OAuth app of your own from the connector's menu after adding it.")))
            }
        }
        if let failure, failure.row == preset.id { entry.children.append(told(failure.message)) }
        if entry.children.size > 0 { panel.children.append(entry) }
        return panel
    }

    private func keyEntry(_ preset: ConnectorPreset) -> UIElement {
        let key = Self.tokenKey(preset)
        let field = PasswordBox()
        field.placeholderText = preset.tokenQueryParameter == nil ? L10n.string("Paste a personal access token")
            : L10n.string("Paste your API key")
        ConnectorSetupParts.compact(field)
        try? AutomationProperties.setName(field, field.placeholderText)
        field.password = typed[key] ?? ""
        let connect = ConversationStyle.prominentButton(L10n.string("Connect")) { [weak self] in self?.addWithKey(preset) }
        offerAdding = { [weak self] in
            ConnectorSetupParts.enable(connect, self?.busy == nil && ConnectorSettings.trimmed(self?.typed[key]) != nil)
        }
        offerAdding()
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
            self?.offerAdding()
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let self, let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self.typed[key] = field.password
            self.addWithKey(preset)
        }
        entryField = field
        return ConnectorSetupParts.ending(field, [connect])
    }

    private static func tokenKey(_ preset: ConnectorPreset) -> String { "\(preset.id).token" }

    private func addWithKey(_ preset: ConnectorPreset) {
        guard let token = ConnectorSettings.trimmed(typed[Self.tokenKey(preset)]) else { return }
        add(row: preset.id, name: preset.name, serverURL: preset.serverURL, token: token, preset: preset)
    }

    private func customRow() -> UIElement {
        let isOpen = expanded == Self.customID
        let toggle = SettingsGroup.button(isOpen ? L10n.string("Cancel") : L10n.string("Add…")) { [weak self] in
            self?.toggle(Self.customID)
        }
        let icon = Border()
        icon.width = 24
        icon.height = 24
        icon.background = WindowsTheme.subtleFill.brush
        icon.cornerRadius = ConversationStyle.corners(6)
        icon.child = ComposerParts.glyph(SettingsStyle.glyph(.connectors), size: 11)
        let head = row(icon, L10n.string("Add by URL"), summary: L10n.string("A remote MCP server (Streamable HTTP)"), control: toggle)
        guard isOpen else {
            if pressedRow == Self.customID { entryField = toggle }
            return head
        }
        let form = customForm()
        form.margin = Thickness(left: 34, top: 0, right: 0, bottom: 0)
        return ConnectorSetupParts.column(spacing: 8, [head, form])
    }

    private func customForm() -> StackPanel {
        let labels = TextScale.shared.value.width(100, holding: 12, atMost: 200)
        let name = field(L10n.string("Name"), key: "name", label: .beside(labels))
        let url = field(L10n.string("MCP server URL"), key: "url", placeholder: "https://", label: .beside(labels))
        entryField = failure?.row == Self.customID ? url.input : name.input
        let token = field(L10n.string("Access token"), key: "token", isSecret: true)
        let client = field(L10n.string("OAuth client ID"), key: "client")
        let secret = field(L10n.string("Client secret (optional)"), key: "secret", isSecret: true)
        let words = L10n.string("Sign-in details (optional)")
        let inner = ConnectorSetupParts.column([
            SettingsGroup.text(L10n.string("Only for a server without a sign-in Yardlet can use: an access token, or an OAuth client you registered with it.")),
            token.view, ConnectorSetupParts.columns([client.view, secret.view], count: 2, spacing: 6), ConnectorSettings.redirectLine()
        ])
        let details = ConnectorSetupParts.fold(SettingsGroup.text(words), name: words, isOpen: showsSignInDetails, inner) {
            [weak self] in self?.showsSignInDetails = $0
        }
        let problem = told(failure?.row == Self.customID ? failure?.message ?? "" : "")
        problem.verticalAlignment = .center
        let add = ConversationStyle.prominentButton(L10n.string("Add and connect")) { [weak self] in self?.addCustom() }
        let offer: @MainActor () -> Void = { [weak self] in
            ConnectorSetupParts.enable(add, self?.busy == nil && ConnectorSettings.trimmed(self?.typed["url"]) != nil)
        }
        offerAdding = offer
        url.onChange = { [weak self, weak url] in
            self?.typed["url"] = url?.text ?? ""
            offer()
        }
        offer()
        return ConnectorSetupParts.column([
            name.view, url.view, details,
            ConnectorSetupParts.ending(problem, [add])
        ])
    }

    private func field(_ title: String, key: String, isSecret: Bool = false, placeholder: String = "",
                       label: ConnectorField.Label = .inside) -> ConnectorField {
        let field = ConnectorField(title, isSecret: isSecret, placeholder: placeholder, label: label)
        field.text = typed[key] ?? ""
        field.onChange = { [weak self, weak field] in self?.typed[key] = field?.text ?? "" }
        field.onSubmit = { [weak self] in self?.addCustom() }
        form.append(field)
        return field
    }

    private func toggle(_ row: String) {
        expanded = expanded == row ? nil : row
        typed = typed.filter { $0.key == "name" || $0.key == "url" }
        showsSignInDetails = false
        if failure?.row != row { failure = nil }
        redraw(row)
    }

    private func redraw(_ row: String) {
        pressedRow = row
        let held = KeptKeyboard(in: list)
        draw()
        try? list.updateLayout()
        if let entryField, searchStandsIn || search.focusState == .unfocused {
            WindowKeyboard.give(to: entryField)
        } else if let held, !held.returns(to: list) {
            searchStandsIn = WindowKeyboard.give(to: search)
        }
        guard failure?.row == row else { return }
        Task { try? problem?.startBringIntoView() }
    }

    private func addCustom() {
        for field in form { field.onChange() }
        guard let url = ConnectorSettingsProjection.serverURL(from: typed["url"] ?? "") else {
            failure = (Self.customID, L10n.string("Enter a full URL, such as https://example.com"))
            redraw(Self.customID)
            return
        }
        let client = ConnectorSettings.trimmed(typed["client"]).map { (id: $0, secret: Optional(typed["secret"] ?? "")) }
        add(row: Self.customID, name: typed["name"] ?? "", serverURL: url, token: ConnectorSettings.trimmed(typed["token"]),
            client: client, preset: nil)
    }

    private var isTyping: Bool {
        registry?.isTyping == true || (form.map(\.input) + [entryField].compactMap { $0 }).contains { $0.focusState != .unfocused }
    }

    private func hideUnlessAtWork() {
        if page == nil, expanded == nil, registry?.isEntryOpen != true { hide() }
    }

    private func added(_ row: String) {
        busy = nil
        if expanded == row {
            expanded = nil
            typed = [:]
        }
        hideUnlessAtWork()
        guard page == nil, expanded != nil || registry?.isEntryOpen == true else { return }
        if isTyping { offerAdding() } else { draw() }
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
                added(row)
            } catch {
                busy = nil
                guard !isClosed else {
                    return ConnectorLateWords.shared.tell(name.isEmpty ? serverURL.host() ?? "" : name, error.localizedDescription)
                }
                failure = (row, error.localizedDescription)
                redraw(row)
            }
        }
    }
}
