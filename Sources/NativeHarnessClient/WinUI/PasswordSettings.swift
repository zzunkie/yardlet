import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class PasswordSettings {
    let view = StackPanel()
    private let vault: VaultCenter
    private let log: QAEventLog
    private let switches: CatalogSettingRows
    private let locked: PasswordLockRow
    private let wallet: WalletSettings
    private let search = TextBox()
    private let searchRow: WinUI.Grid
    private let codes: PasswordCodeList
    private let unlinked: PasswordCodeLinks
    private let items: PasswordItemList
    private let otherBrowser = ConversationStyle.compactButton()
    private let addButton = ConversationStyle.compactButton()
    private let files: PasswordFiles
    private let deleteButton = ConversationStyle.compactButton()
    private let problem = ConnectorSetupParts.problem()
    private var drawn: Drawn?
    private nonisolated(unsafe) var changes: [any NSObjectProtocol] = []

    func setPaused(_ paused: Bool) { codes.isPaused = paused }

    private struct Drawn: Equatable {
        var items: [VaultItem]
        var query: String
        var isAllowed: Bool
        var isClosed: Bool
        var canDelete: Bool
    }

    init(vault: VaultCenter, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64,
         context: @escaping @MainActor () -> YardletSettingsContext) {
        self.vault = vault
        self.log = log
        var source = SettingRowSource.app(context)
        source.isEditable = { _ in vault.isAllowedBuild }
        let rows = YardletSettingCatalog.rows(in: .vault, context: context())
        switches = CatalogSettingRows(rows.filter { $0.id != YardletSetting.addressesAndCards.id }, log: log, source: source)
        locked = PasswordLockRow(title: L10n.string("Saved passwords are locked"), isClosed: { vault.isClosed },
                                 open: { try await vault.open() })
        wallet = WalletSettings(vault: vault, log: log, source: source)
        codes = PasswordCodeList(vault: vault)
        unlinked = PasswordCodeLinks(vault: vault)
        items = PasswordItemList()
        searchRow = SearchRow.style(search, words: L10n.string("Search passwords"),
                                    height: SettingsStyle.headControlHeight, cornerRadius: SettingsStyle.headSearchRadius)
        files = PasswordFiles(vault: vault, log: log, windowHandle: windowHandle, after: otherBrowser, before: addButton)
        files.onEnd = { [weak self] in self?.refresh() }
        items.onOpen = { [weak self] in self?.edit($0) }
        view.spacing = SettingsStyle.groupSpacing

        search.textChanged.addHandler { [weak self] _, _ in self?.refresh() }

        otherBrowser.content = L10n.string("Import from Another Browser…")
        otherBrowser.click.addHandler { [weak self] _, _ in self?.importFromBrowser() }
        ConnectorSetupParts.show(otherBrowser, when: AppBrowser.isAvailable)
        let add = L10n.string("Add sign-in")
        addButton.content = ComposerParts.glyph(ComposerParts.Glyph.plus, size: 11, color: WindowsTheme.text)
        addButton.minHeight = 26
        try? AutomationProperties.setName(addButton, add)
        try? ToolTipService.setToolTip(addButton, add)
        addButton.click.addHandler { [weak self] _, _ in self?.edit(nil) }
        deleteButton.content = L10n.string("Delete all passwords…")
        deleteButton.click.addHandler { [weak self] _, _ in self?.askToDeleteAll() }
        let ending = ConnectorSetupParts.column([deleteButton, problem])
        wallet.view.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        for part in [switches.view, locked.view, searchRow, codes.view, unlinked.view,
                     ConnectorSetupParts.column([items.view, files.view]), ending, wallet.view] as [UIElement] {
            view.children.append(part)
        }
        changes = [VaultCenter.itemsDidChangeNotification, VaultCenter.didChangeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: vault, queue: nil) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.view.isLoaded else { return }
                    self.refresh()
                }
            }
        }
        view.loaded.addHandler { [weak self] _, _ in
            self?.refresh()
            self?.checkAgain()
        }
        refresh()
    }

    deinit {
        for change in changes { NotificationCenter.default.removeObserver(change) }
    }

    var places: [String: FrameworkElement] {
        switches.places.merging(wallet.places) { first, _ in first }
            .merging([SettingsSearch.Anchor.importLogins: files.view,
                      SettingsSearch.Anchor.twoFactorCodes: codes.view]) { first, _ in first }
    }

    func checkAgain() {
        guard view.isLoaded, !vault.isAllowedBuild else { return }
        Task { await vault.checkAgain() }
    }

    func refresh() {
        guard !files.isBusy else { return }
        switches.refresh()
        switches.note(vault.isAllowedBuild ? nil : HostWords.passwordsUnavailable, for: .passwordManager)
        wallet.refresh()
        let now = Drawn(items: vault.items, query: search.text.trimmingCharacters(in: .whitespacesAndNewlines),
                        isAllowed: vault.isAllowedBuild, isClosed: vault.isClosed,
                        canDelete: !vault.items.isEmpty || vault.holdsUnlistedSignIns)
        guard now != drawn else { return }
        let last = drawn
        drawn = now
        ConnectorSetupParts.show(wallet.view, when: now.query.isEmpty)
        if last?.isAllowed != now.isAllowed { ConnectorSetupParts.enable(addButton, now.isAllowed) }
        files.show(isAllowed: now.isAllowed, hasItems: !now.items.isEmpty)
        ConnectorSetupParts.show(locked.view, when: now.isClosed && !now.items.isEmpty)
        ConnectorSetupParts.show(searchRow, when: !now.items.isEmpty)
        ConnectorSetupParts.show(deleteButton, when: now.canDelete)
        codes.show(now.items.filter(\.hasOneTimeCode), matching: now.query, isOpen: now.isAllowed && !now.isClosed)
        unlinked.show(vault.unlinkedCodes, matching: now.query, isAllowed: now.isAllowed)
        if last?.items != now.items || last?.query != now.query {
            items.show(now.items.filter { $0.matches(now.query) }, isSearching: !now.query.isEmpty,
                       keepsLength: last?.query == now.query)
        }
    }

    private func edit(_ item: VaultItem?) {
        guard view.xamlRoot != nil else { return }
        log.write(item == nil ? "passwords: new sign-in" : "passwords: a sign-in opened")
        PasswordItemDialog(vault: vault, item: item).open(over: view) { [weak self] sites in
            guard let self else { return }
            self.refresh()
            if let item, sites.isEmpty || !WindowKeyboard.isInAnotherWindow(than: self.view) { self.giveKeyboard(to: item.id) }
            PasswordParts.tellPasskeySites(sites, over: self.view)
        }
    }

    private func giveKeyboard(to id: UUID) {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.giveKeyboard(to: id) }) else { return }
        if !items.focus(id) { _ = try? addButton.focus(.programmatic) }
    }

    private func importFromBrowser() {
        let title = L10n.string("Import from Another Browser")
        BrowserLoginImportDialog.open(BrowserLoginImportRequest(site: nil, scope: .newTasks), into: [nil],
                                      client: AppBrowser.shared.client, over: view) { [weak self] notice, _ in
            if let self { AgentParts.tell(title, notice, over: self.view) }
        }
    }

    private func askToDeleteAll() {
        AgentParts.confirm(L10n.string("Delete all saved passwords?"),
                           L10n.string("Every saved sign-in and its history is deleted from this PC."),
                           action: L10n.string("Delete All"), over: view) { [weak self] in
            Task { await self?.deleteAll() }
        }
    }

    private func deleteAll() async {
        ConnectorSetupParts.show(nil, in: problem)
        ConnectorSetupParts.enable(deleteButton, false)
        defer { ConnectorSetupParts.enable(deleteButton, true) }
        do {
            let sites = try await vault.clear()
            log.write("passwords: all deleted")
            PasswordParts.tellPasskeySites(sites, over: view)
        } catch {
            ConnectorSetupParts.tell(error.localizedDescription, in: problem)
        }
    }
}

@MainActor
final class PasswordLockRow {
    let row: Grid
    private(set) lazy var view = SettingsGroup([row]).view
    private let isClosed: @MainActor () -> Bool
    private let unlock: @MainActor () async throws -> Void
    private let button = ConversationStyle.compactButton()
    private let detail: TextBlock
    private static let words = L10n.string("Windows Hello opens them once after Yardlet starts. They stay open until Yardlet quits.")

    init(title: String, isClosed: @escaping @MainActor () -> Bool, open: @escaping @MainActor () async throws -> Void) {
        self.isClosed = isClosed
        unlock = open
        button.content = L10n.string("Unlock")
        (row, detail) = SettingsGroup.row(title: title, description: Self.words, control: button)
        button.click.addHandler { [weak self] _, _ in self?.open() }
    }

    private func open() {
        guard !PressUnderWay.isUnderWay(button) else { return }
        PressUnderWay.show(true, on: button)
        WholeWords.show(Self.words, in: detail)
        Task {
            do {
                try await unlock()
            } catch {
                if isClosed() { WholeWords.show(Self.words + "\n" + error.localizedDescription, in: detail) }
            }
            PressUnderWay.show(false, on: button)
        }
    }
}

@MainActor
private final class PasswordCodeList {
    let view = StackPanel()
    private let vault: VaultCenter
    private let list = Border()
    private var live: [PasswordLiveCode] = []
    var isPaused = false {
        didSet { for code in live { code.isPaused = isPaused } }
    }
    private var secrets: [UUID: OneTimeCodeSecret] = [:]
    private var items: [VaultItem] = []
    private var query = ""
    private var read: [VaultItem]?
    private var reading: Task<Void, Never>?
    private var drawn: (items: [VaultItem], secrets: [UUID: OneTimeCodeSecret])?

    init(vault: VaultCenter) {
        self.vault = vault
        view.children.append(SettingsGroup.groupTitle(L10n.string("Two-factor codes"), isFirst: true))
        view.children.append(list)
        view.visibility = .collapsed
    }

    func show(_ items: [VaultItem], matching query: String, isOpen: Bool) {
        self.items = items
        self.query = query
        if !isOpen {
            reading?.cancel()
            read = nil
            secrets = [:]
        } else if read != items {
            read = items
            readSecrets()
        }
        draw()
    }

    private func readSecrets() {
        reading?.cancel()
        reading = Task { [weak self, vault, items] in
            var secrets: [UUID: OneTimeCodeSecret] = [:]
            for item in items {
                secrets[item.id] = await vault.secret(of: item.id)?.oneTimeCode
                guard !Task.isCancelled else { return }
            }
            guard let self, self.secrets != secrets else { return }
            self.secrets = secrets
            self.draw()
        }
    }

    private func draw() {
        let shown = items.filter { $0.matches(query) }.map { item in
            var item = item
            item.lastUsedAt = nil
            return item
        }
        guard drawn?.items != shown || drawn?.secrets != secrets else { return }
        drawn = (shown, secrets)
        let held = KeptKeyboard(in: list), group = SettingsGroup()
        live = []
        for item in shown {
            let words = PasswordParts.words(item.name, detail: [item.identity, item.sites.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: " · "))
            var controls: [FrameworkElement] = []
            if let secret = secrets[item.id] {
                let code = PasswordLiveCode(vault: vault, secret: secret, key: "code \(item.id)")
                code.isPaused = isPaused
                live.append(code)
                controls.append(code.view)
            }
            group.append(PasswordParts.line(PasswordParts.code, words, controls), padding: 10)
        }
        list.child = group.view
        ConnectorSetupParts.show(view, when: !shown.isEmpty)
        held?.restore(in: list)
    }
}

@MainActor
private final class PasswordCodeLinks {
    let view = StackPanel()
    private let vault: VaultCenter
    private let list = Border()
    private let linkAll = ConversationStyle.compactButton()
    private let problem = ConnectorSetupParts.problem()
    private var sites: [UUID: String] = [:]
    private var links: [UUID: Button] = [:]
    private var fields: [UUID: TextBox] = [:]
    private var codes: [VaultItem] = []
    private var drawn: (codes: [VaultItem], isAllowed: Bool)?
    private var isAllowed = false
    private var place = NewPlace()

    init(vault: VaultCenter) {
        self.vault = vault
        linkAll.content = L10n.string("Link All")
        linkAll.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.link(self.codes)
        }
        let title = SettingsGroup.groupTitle(L10n.string("Two-factor codes with no site"), isFirst: true)
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        title.verticalAlignment = .center
        view.spacing = SettingsStyle.groupTitleSpacing
        for part in [ConnectorSetupParts.ending(title, [linkAll]), list, problem] as [UIElement] { view.children.append(part) }
        view.visibility = .collapsed
    }

    func show(_ all: [VaultItem], matching query: String, isAllowed: Bool) {
        self.isAllowed = isAllowed
        codes = all.filter { $0.matches(query) }
        let unknown = all.filter { sites[$0.id] == nil }
        if !unknown.isEmpty { sites.merge(vault.suggestedSites(for: unknown)) { first, _ in first } }
        ConnectorSetupParts.show(view, when: !codes.isEmpty)
        guard drawn?.codes != codes || drawn?.isAllowed != isAllowed else { return }
        drawn = (codes, isAllowed)
        place.appear()
        let held = KeptKeyboard(in: list)
        let typed = fields.first { $0.value.focusState != .unfocused }.map { ($0.key, $0.value.selectionStart, $0.value.selectionLength) }
        draw()
        held?.restore(in: list)
        if let (id, start, length) = typed, let field = fields[id] {
            field.selectionStart = start
            field.selectionLength = length
        }
    }

    private func draw() {
        let group = SettingsGroup()
        links = [:]
        fields = [:]
        for item in codes {
            let field = TextBox(), id = item.id
            field.width = 180
            field.placeholderText = "example.com"
            field.text = sites[id] ?? ""
            field.isEnabled = isAllowed
            try? AutomationProperties.setName(field, L10n.format("Site for “%@”", item.name))
            field.textChanged.addHandler { [weak self] sender, _ in
                guard let self, let field = sender as? TextBox else { return }
                self.sites[id] = field.text
                self.showWhatLinks()
            }
            field.keyDown.addHandler { [weak self] _, args in
                guard args?.key == .enter else { return }
                args?.handled = true
                self?.link([item])
            }
            let button = SettingsGroup.button(L10n.string("Link")) { [weak self] in
                if self?.place.takesPress == true { self?.link([item]) }
            }
            KeptKeyboard.name(field, "site \(id)")
            KeptKeyboard.name(button, "link \(id)")
            links[id] = button
            fields[id] = field
            group.append(PasswordParts.line(PasswordParts.code, PasswordParts.words(item.name, detail: item.username),
                                            [field, button]), padding: 10)
        }
        list.child = group.view
        showWhatLinks()
    }

    private func site(for item: VaultItem) -> String? {
        VaultSite.normalize(sites[item.id] ?? "", suffixes: vault.suffixes)
    }

    private func showWhatLinks() {
        var canLink = false
        for item in codes {
            let isReady = isAllowed && site(for: item) != nil
            canLink = canLink || isReady
            links[item.id]?.isEnabled = isReady
        }
        linkAll.isEnabled = canLink
    }

    private func link(_ items: [VaultItem]) {
        guard isAllowed else { return }
        for item in items { sites[item.id] = fields[item.id]?.text ?? sites[item.id] }
        ConnectorSetupParts.show(nil, in: problem)
        Task {
            for item in items {
                guard let site = site(for: item) else { continue }
                if await vault.link(item.id, to: site) == nil {
                    ConnectorSetupParts.tell(HostWords.passwordUnreadable, in: problem)
                    return
                }
                sites[item.id] = nil
            }
        }
    }
}

@MainActor
private final class PasswordItemList {
    private enum Row: Equatable {
        case words(String)
        case signIn(VaultItem, lastUsed: String, isFirst: Bool, scale: WindowsTextScale)
    }

    let view = StackPanel()
    var onOpen: @MainActor (VaultItem) -> Void = { _ in }
    private static let batch = 60
    private static let leastWidthForUse: Double = 420
    private let more = ConversationStyle.compactButton()
    private var items: [VaultItem] = []
    private var isSearching = false
    private var buttons: [UUID: Button] = [:]
    private var listed = 0
    private lazy var rows = KeyedRows<Row>(spacing: 0) { [unowned self] in self.make($0.row) }

    init() {
        view.spacing = 8
        more.horizontalAlignment = .center
        more.click.addHandler { [weak self] _, _ in self?.showMore() }
        let group = SettingsGroup()
        group.append(rows.view, padding: 0)
        view.children.append(group.view)
        view.children.append(more)
    }

    func show(_ items: [VaultItem], isSearching: Bool, keepsLength: Bool) {
        let count = keepsLength ? max(listed, Self.batch) : Self.batch
        let held = buttons.first { $0.value.focusState != .unfocused }?.key
        self.items = items
        self.isSearching = isSearching
        listed = 0
        add(count)
        if let held, buttons[held]?.focusState == .unfocused { focus(held) }
    }

    @discardableResult
    func focus(_ id: UUID) -> Bool {
        guard let button = buttons[id] else { return false }
        try? view.updateLayout()
        return (try? button.focus(.programmatic)) == true
    }

    private func showMore() {
        let first = items.dropFirst(listed).first
        add(Self.batch)
        if listed == items.count, let first { focus(first.id) }
    }

    private func add(_ count: Int) {
        let now = Date(), scale = TextScale.shared.value
        listed = min(listed + count, items.count)
        var entries = items.prefix(listed).enumerated().map { place, item in
            let lastUsed = item.lastUsedAt.map { RelativeTime.ago($0, relativeTo: now, named: true) } ?? "—"
            return KeyedRows<Row>.Entry(id: item.id.uuidString,
                                        row: .signIn(item, lastUsed: lastUsed, isFirst: place == 0, scale: scale))
        }
        if entries.isEmpty {
            let words = L10n.string(isSearching ? "No matching passwords" : "No saved passwords")
            entries.append(.init(id: "words", row: .words(words)))
        }
        rows.show(entries)
        let shown = Set(items.prefix(listed).map(\.id))
        buttons = buttons.filter { shown.contains($0.key) }
        let rest = items.count - listed
        more.content = L10n.format("Show %lld more", Int64(min(Self.batch, rest)))
        ConnectorSetupParts.show(more, when: rest > 0)
    }

    private func make(_ row: Row) -> FrameworkElement {
        let cell = Border()
        switch row {
        case let .words(words):
            cell.padding = Thickness(left: 0, top: 14, right: 0, bottom: 14)
            cell.child = SettingsGroup.text(words)
        case let .signIn(item, lastUsed, isFirst, scale):
            if !isFirst {
                cell.borderBrush = WindowsTheme.separator.brush
                cell.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
            }
            let button = button(for: item, lastUsed: lastUsed, scale: scale)
            buttons[item.id] = button
            cell.child = button
        }
        return cell
    }

    private func button(for item: VaultItem, lastUsed: String, scale: WindowsTextScale) -> Button {
        let policy = PasswordParts.small(item.policy.title), used = PasswordParts.small(lastUsed)
        policy.width = scale.width(104, holding: 12)
        used.width = scale.width(84, holding: 12)
        let leastWidth = Self.leastWidthForUse - 104 - 84 + policy.width + used.width
        used.horizontalTextAlignment = .right
        let line = PasswordParts.line(PasswordParts.key,
                                      PasswordParts.words(item.name, beside: item.identity, detail: item.sitesAndKinds),
                                      [policy, used, ComposerParts.glyph("\u{E76C}", size: 10, color: WindowsTheme.tertiaryText)])
        line.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            let hasRoom = Double(change.newSize.width) >= leastWidth
            for words in [policy, used] { ConnectorSetupParts.show(words, when: hasRoom) }
        }
        let name = [item.name, item.identity, item.sitesAndKinds, item.policy.title, item.lastUsedAt == nil ? "" : lastUsed]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        return PasswordParts.opening(line, name: name) { [weak self] in self?.onOpen(item) }
    }
}
