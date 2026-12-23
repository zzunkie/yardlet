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
    private let note = SettingsGroup.text("")
    private let retry = StackPanel()
    private var query = ""
    private var limit = ConnectorRegistryList.step
    private var total = 0
    private var drawn: [Row] = []
    private var expanded: String?
    private var busy: String?
    private var failure: (row: String, message: String)?
    private var key = ""
    private var search: Task<Void, Never>?
    private var generation = 0
    private var isClosed = false

    private static let step = 30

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
        view.spacing = 4
        let title = SettingsGroup.groupTitle(L10n.string("From MCP registries"))
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let header = ConnectorSetupParts.line(spacing: 6, [title, ring])
        header.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        view.children.append(header)
        view.children.append(caption)
        view.children.append(rows)
        view.children.append(note)
        let again = ConnectorSetupParts.link(L10n.string("Try again")) { [weak self] in self?.load() }
        retry.children.append(again)
        view.children.append(retry)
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
        Task {
            await registry.loadIfNeeded()
            if !query.isEmpty { await registry.search(query) }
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
        caption.text = query.isEmpty ? ConnectorProgramWords.browseCaption : ConnectorProgramWords.searchCaption
        let wanted = shown.entries.prefix(limit).map { entry in
            Row(entry: entry, isAdded: entry.isAdded(at: shown.added), isBusy: busy == entry.id, isOpen: expanded == entry.id,
                problem: failure.flatMap { $0.row == entry.id ? $0.message : nil })
        }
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
        let words = StackPanel()
        words.spacing = 1
        words.verticalAlignment = .center
        var title = entry.title
        if entry.isPublishedByService(), let domain = entry.publisherDomain { title += " · \(domain)" }
        words.children.append(line(title, isTitle: true))
        if !entry.summary.isEmpty { words.children.append(line(entry.summary)) }
        if let need = entry.need {
            let block = line(need)
            block.foreground = (entry.isOutOfReach ? ComposerParts.orange : WindowsTheme.tertiaryText).brush
            words.children.append(block)
        }
        let top = Grid()
        top.columnSpacing = 10
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        let icon = ConnectorIcon.element(entry.title, sources: .make(serverURL: entry.remote?.url, serverIcons: entry.icons, preset: nil))
        top.children.append(ConnectorIcon.leading(icon, words))
        if let control = control(row) {
            control.verticalAlignment = .center
            try? Grid.setColumn(control, 1)
            top.children.append(control)
        }
        let content = ConnectorSetupParts.column(spacing: 6, [top])
        if row.isOpen, case .key(let url, let header) = entry.reach {
            content.children.append(keyEntry(entry, url: url, header: header))
        }
        if let problem = row.problem { content.children.append(ConnectorSetupParts.problem(problem)) }
        let frame = Border()
        frame.padding = Thickness(left: 0, top: 8, right: 0, bottom: 8)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: isFirst ? 0 : 1, right: 0, bottom: 0)
        frame.child = content
        return frame
    }

    private func line(_ words: String, isTitle: Bool = false) -> TextBlock {
        let block = SettingsGroup.text(words, isTitle: isTitle)
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        if !isTitle { try? ToolTipService.setToolTip(block, words) }
        return block
    }

    private func control(_ row: Row) -> FrameworkElement? {
        let entry = row.entry
        if row.isAdded { return SettingsGroup.text(L10n.string("Connector added")) }
        if row.isBusy { return ConnectorSetupParts.ring() }
        switch entry.reach {
        case .signIn(let url):
            return button(L10n.string("Connect"), for: entry) { [weak self] in self?.add(entry, url: url) }
        case .key:
            return button(row.isOpen ? L10n.string("Cancel") : L10n.string("Connect"), for: entry) { [weak self] in
                guard let self else { return }
                self.expanded = self.expanded == entry.id ? nil : entry.id
                self.key = ""
                self.failure = nil
                self.follow()
            }
        case .local(let package):
            return button(L10n.string("Review…"), for: entry) { [weak self] in
                self?.onProgram(.registry(entry, package: package))
            }
        case .unavailable:
            return nil
        }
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
        field.width = 300
        try? AutomationProperties.setName(field, name)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.key = field.password
        }
        let connect: @MainActor @Sendable (PasswordBox) -> Void = { [weak self] field in
            self?.key = field.password
            self?.add(entry, url: url, header: header)
        }
        field.keyDown.addHandler { sender, args in
            guard let args, args.key == .enter, let field = sender as? PasswordBox else { return }
            args.handled = true
            connect(field)
        }
        let panel = ConnectorSetupParts.column(spacing: 4, [
            ConnectorSetupParts.line(spacing: 6, [field, SettingsGroup.button(L10n.string("Connect")) { connect(field) }])
        ])
        if !header.input.summary.isEmpty { panel.children.append(SettingsGroup.text(header.input.summary)) }
        if let site = entry.website ?? entry.repository {
            panel.children.append(ConnectorSetupParts.link(L10n.string("Find your API key"), url: site))
        }
        return panel
    }

    private func add(_ entry: MCPRegistryEntry, url: URL, header: MCPRegistryEntry.KeyHeader? = nil) {
        guard busy == nil, header == nil || ConnectorSettings.trimmed(key) != nil else { return }
        busy = entry.id
        failure = nil
        follow()
        log.write("connector registry: add")
        Task {
            do {
                try await center.add(entry, at: url, header: header, key: key)
                busy = nil
                onAdded()
            } catch {
                busy = nil
                failure = (entry.id, error.localizedDescription)
                follow()
            }
        }
    }
}
