import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorRegistryList {
    let view = StackPanel()
    var isNearEnd: @MainActor () -> Bool = { false }
    private let center: ConnectorCenter
    private let onProgram: @MainActor (ConnectorProgramDraft) -> Void
    private let onAdded: @MainActor () -> Void
    private let log = QAEventLog.shared
    private let ring = ConnectorSetupParts.ring(12)
    private let caption = SettingsGroup.text("")
    private let rows = StackPanel()
    private let card: Border
    private let more = ConnectorSetupParts.ring()
    private let note = SettingsGroup.text("")
    private let retry = StackPanel()
    private var query = ""
    private var limit = ConnectorRegistryList.step
    private var total = 0
    private var drawn: [Row] = []
    private var expanded: String?
    private var busy: String? {
        didSet { offerConnects() }
    }
    private var failure: (row: String, message: String)?
    private var key = ""
    private var pressedRow: String?
    private var entryField: WinUI.Control?
    private var keyField: PasswordBox?
    private var keyButton: Button?
    private var connects: [String: Button] = [:]
    private var search: Task<Void, Never>?
    private var generation = 0
    private var isClosed = false

    nonisolated static let step = 30

    private struct Row: Equatable {
        var entry: MCPRegistryEntry
        var isAdded: Bool
        var isBusy: Bool
        var isOpen: Bool
        var problem: String?
    }

    private struct Shown {
        var entries: [MCPRegistryEntry]
        var phase: MCPRegistryDirectory.Phase
        var added: Set<String>
    }

    init(center: ConnectorCenter, onProgram: @escaping @MainActor (ConnectorProgramDraft) -> Void,
         onAdded: @escaping @MainActor () -> Void) {
        self.center = center
        self.onProgram = onProgram
        self.onAdded = onAdded
        more.margin = Thickness(left: 0, top: 10, right: 0, bottom: 10)
        more.horizontalAlignment = .center
        card = ConnectorSetupParts.card([rows, more], spacing: 0)
        card.padding = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        card.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        card.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        view.spacing = 6
        view.children.append(ConnectorSetupParts.line(spacing: 6, [
            ConnectorSetupParts.heading(L10n.string("From MCP registries")), ring
        ]))
        view.children.append(caption)
        view.children.append(card)
        view.children.append(note)
        let again = ConnectorSetupParts.link(L10n.string("Try again")) { [weak self] in self?.load() }
        retry.children.append(again)
        view.children.append(retry)
        KeyboardRest.prepare(view)
    }

    func start(query: String) {
        self.query = query
        load()
        follow()
    }

    func close() {
        isClosed = true
        generation += 1
        search?.cancel()
    }

    func show(query: String) {
        guard query != self.query else { return }
        self.query = query
        limit = Self.step
        expanded = nil
        failure = nil
        key = ""
        search?.cancel()
        let registry = center.registry
        search = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await registry.search(query)
        }
        follow()
    }

    func showMore() {
        if limit < total {
            limit += Self.step
            follow()
        } else if query.isEmpty, center.registry.hasMore, center.registry.browsePhase != .loading {
            Task {
                await center.registry.loadMore()
                try? await Task.sleep(for: .milliseconds(200))
                if !isClosed, isNearEnd() { showMore() }
            }
        }
    }

    private func load() {
        let registry = center.registry
        let query = query
        search?.cancel()
        search = Task {
            await registry.loadIfNeeded()
            guard !Task.isCancelled, !query.isEmpty else { return }
            await registry.search(query)
        }
    }

    private func follow() {
        guard !isClosed else { return }
        generation += 1
        let current = generation
        let shown = withObservationTracking {
            Shown(entries: center.registry.entries(query: query,
                                                   excludingAddresses: MCPRegistryDirectory.addressesInDirectory),
                  phase: query.isEmpty ? center.registry.browsePhase : center.registry.searchPhase,
                  added: center.addedAddresses)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(shown)
    }

    private func draw(_ shown: Shown) {
        total = shown.entries.count
        ConnectorSetupParts.show(ring, when: shown.phase == .loading)
        WholeWords.show(query.isEmpty ? ConnectorProgramWords.browseCaption : ConnectorProgramWords.searchCaption, in: caption)
        let wanted = shown.entries.prefix(limit).map { entry in
            Row(entry: entry, isAdded: entry.isAdded(at: shown.added), isBusy: busy == entry.id, isOpen: expanded == entry.id,
                problem: failure.flatMap { $0.row == entry.id ? $0.message : nil })
        }
        let kept = KeptKeyboard(in: rows)
        for (index, row) in wanted.enumerated() {
            if index >= drawn.count {
                rows.children.append(element(row, isFirst: index == 0))
            } else if drawn[index] != row {
                rows.children.setAt(UInt32(index), element(row, isFirst: index == 0))
            }
        }
        while rows.children.size > UInt32(wanted.count) { rows.children.removeAtEnd() }
        if drawn.count != wanted.count { log.write("connector registry: \(wanted.count) of \(total)") }
        drawn = wanted
        let ids = Set(wanted.map(\.entry.id))
        connects = connects.filter { ids.contains($0.key) }
        ConnectorSetupParts.show(card, when: !wanted.isEmpty)
        if let kept, !kept.stays(in: rows), !kept.returns(to: rows) { KeyboardRest.take(in: view) }
        ConnectorSetupParts.show(more, when: query.isEmpty && shown.phase == .loading)
        var words = ""
        if case .failed(let message) = shown.phase {
            words = message
        } else if wanted.isEmpty, shown.phase == .loaded, !query.isEmpty {
            words = L10n.string("No registry server has that name.")
        }
        ConnectorSetupParts.show(words, in: note)
        ConnectorSetupParts.show(retry, when: { if case .failed = shown.phase { true } else { false } }())
    }

    private func element(_ row: Row, isFirst: Bool) -> UIElement {
        let entry = row.entry
        let words = ConnectorSetupParts.column(spacing: 1, [title(entry)])
        if !entry.summary.isEmpty { words.children.append(ConnectorSetupParts.short(entry.summary)) }
        if let need = entry.need {
            let block = ConnectorSetupParts.short(need)
            block.foreground = (entry.isOutOfReach ? ComposerParts.orange : WindowsTheme.tertiaryText).brush
            words.children.append(block)
        }
        let top = Grid()
        top.columnSpacing = 10
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        top.children.append(words)
        if let control = control(row) {
            control.verticalAlignment = .top
            try? Grid.setColumn(control, 1)
            top.children.append(control)
        }
        let content = ConnectorSetupParts.column([top])
        if row.isOpen, case .key(let url, let header) = entry.reach {
            content.children.append(keyEntry(entry, url: url, header: header))
        }
        if let problem = row.problem { content.children.append(ConnectorSetupParts.problem(problem)) }
        let frame = Border()
        frame.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: isFirst ? 0 : 1, right: 0, bottom: 0)
        frame.child = content
        let icon = ConnectorIcon.element(entry.title, sources: .make(serverURL: entry.remote?.url, serverIcons: entry.icons, preset: nil))
        icon.verticalAlignment = .top
        icon.margin = Thickness(left: 0, top: isFirst ? 8 : 9, right: 0, bottom: 0)
        let element = ConnectorIcon.leading(icon, frame)
        ScreenReader.gather(element)
        return element
    }

    private func title(_ entry: MCPRegistryEntry) -> TextBlock {
        let title = ConnectorSetupParts.short(entry.title, isTitle: true)
        guard entry.isPublishedByService(), let domain = entry.publisherDomain else { return title }
        let place = Run()
        place.text = " · \(domain)"
        place.fontSize = 12
        place.fontWeight = UWP.FontWeight(weight: 400)
        place.foreground = WindowsTheme.secondaryText.brush
        title.inlines.append(place)
        WholeWords.name(title, as: "\(entry.title) · \(domain)", isJoined: WholeWords.isJoined(title.text))
        try? ToolTipService.setToolTip(title, "\(entry.title) · \(domain)")
        return title
    }

    private func control(_ row: Row) -> FrameworkElement? {
        let entry = row.entry
        if row.isAdded { return SettingsGroup.text(L10n.string("Connector added")) }
        if row.isBusy { return ConnectorSetupParts.ring() }
        switch entry.reach {
        case .signIn(let url):
            let connect = button(L10n.string("Connect"), for: entry) { [weak self] in self?.add(entry, url: url) }
            ConnectorSetupParts.enable(connect, busy == nil)
            connects[entry.id] = connect
            return connect
        case .key:
            let toggle = button(row.isOpen ? L10n.string("Cancel") : L10n.string("Connect"), for: entry) { [weak self] in
                self?.toggle(entry.id)
            }
            ConnectorSetupParts.enable(toggle, busy == nil)
            connects[entry.id] = toggle
            if pressedRow == entry.id { entryField = toggle }
            return toggle
        case .local(let package):
            return button(L10n.string("Review…"), for: entry) { [weak self] in
                self?.onProgram(.registry(entry, package: package))
            }
        case .unavailable:
            return nil
        }
    }

    private func offerConnects() {
        for button in connects.values { ConnectorSetupParts.enable(button, busy == nil) }
        offerKey()
    }

    private func offerKey() {
        guard let keyButton else { return }
        ConnectorSetupParts.enable(keyButton, busy == nil && ConnectorSettings.trimmed(key) != nil)
    }

    var isEntryOpen: Bool { expanded != nil }
    var isTyping: Bool { isEntryOpen && keyField.map { $0.focusState != .unfocused } == true }

    private func toggle(_ row: String) {
        expanded = expanded == row ? nil : row
        key = ""
        failure = nil
        redraw(row)
    }

    private func redraw(_ row: String) {
        pressedRow = row
        follow()
        try? view.updateLayout()
        if let entryField { Self.enter(entryField) }
        pressedRow = nil
        entryField = nil
    }

    private static func enter(_ field: WinUI.Control) {
        guard !WindowKeyboard.waits(for: field, { enter(field) }) else { return }
        _ = try? field.focus(.programmatic)
        try? (field as? PasswordBox)?.selectAll()
    }

    private func button(_ title: String, for entry: MCPRegistryEntry, action: @escaping @MainActor () -> Void) -> Button {
        let button = SettingsGroup.button(title, action: action)
        try? AutomationProperties.setName(button, "\(entry.title), \(title)")
        return button
    }

    private func keyEntry(_ entry: MCPRegistryEntry, url: URL, header: MCPRegistryEntry.KeyHeader) -> UIElement {
        let field = PasswordBox()
        let name = L10n.string("Paste your API key")
        field.placeholderText = name
        field.password = key
        ConnectorSetupParts.compact(field)
        try? AutomationProperties.setName(field, name)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.key = field.password
            self?.offerKey()
        }
        field.keyDown.addHandler { [weak self] sender, args in
            guard let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            self?.key = field.password
            self?.add(entry, url: url, header: header)
        }
        let connect = ConversationStyle.prominentButton(L10n.string("Connect")) { [weak self] in
            self?.add(entry, url: url, header: header)
        }
        if pressedRow == entry.id { entryField = field }
        keyField = field
        keyButton = connect
        offerKey()
        let panel = ConnectorSetupParts.column([ConnectorSetupParts.ending(field, [connect])])
        if !header.input.summary.isEmpty { panel.children.append(SettingsGroup.text(header.input.summary)) }
        if let site = entry.website ?? entry.repository {
            panel.children.append(ConnectorSetupParts.link(L10n.string("Find your API key"), url: site))
        }
        return panel
    }

    private func add(_ entry: MCPRegistryEntry, url: URL, header: MCPRegistryEntry.KeyHeader? = nil) {
        guard busy == nil, header == nil || ConnectorSettings.trimmed(key) != nil else { return }
        if header == nil, KeptKeyboard(in: rows) != nil { KeyboardRest.take(in: view) }
        busy = entry.id
        failure = nil
        if header == nil { follow() } else { redraw(entry.id) }
        log.write("connector registry: add")
        Task {
            do {
                try await center.add(entry, at: url, header: header, key: key)
                busy = nil
                if expanded == entry.id {
                    expanded = nil
                    key = ""
                }
                follow()
                onAdded()
            } catch {
                busy = nil
                guard !isClosed else { return ConnectorLateWords.shared.tell(entry.title, error.localizedDescription) }
                failure = (entry.id, error.localizedDescription)
                if isTyping, expanded == entry.id { redraw(entry.id) } else { follow() }
                if KeyboardRest.has(view), let connect = connects[entry.id] {
                    try? connect.updateLayout()
                    WindowKeyboard.give(to: connect)
                }
            }
        }
    }
}
