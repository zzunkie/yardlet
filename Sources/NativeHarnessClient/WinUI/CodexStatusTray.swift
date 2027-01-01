import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CodexStatusTray {
    private static let visibleIdentifiers = 5
    private static let fontSize: Double = 12
    let view = Border()
    private let model: AppModel
    private let log: QAEventLog
    private let table = Grid()
    private var limits: [(bar: Grid, words: TextBlock)] = []
    private var labelWidth: Double = 0
    private static let barWidth: Double = 72
    private static let columnSpacing: Double = 16
    private static let widthWithBars: Double = 400
    private var sessionID: SessionRecord.ID?
    private var shown: CodexStatusProjection?
    private var expandedRows: Set<Int> = []
    private var offsets: [Int: Double] = [:]
    private static let expandedHeight = 160.0
    private var generation = 0

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        let title = ComposerParts.label(L10n.string("Status panel"), weight: 400)
        try? AutomationProperties.setHeadingLevel(title, .level3)
        let close = ComposerTray.button(L10n.string("Close"), color: WindowsTheme.text) { [weak self] in self?.close() }
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.children.append(title)
        try? Grid.setColumn(close, 1)
        header.children.append(close)
        header.minHeight = 30
        header.margin = Thickness(left: 10, top: 0, right: 4, bottom: 0)
        table.columnSpacing = Self.columnSpacing
        table.rowSpacing = 4
        table.margin = Thickness(left: 10, top: 4, right: 10, bottom: 8)
        SidebarStyle.columns(table, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        table.sizeChanged.addHandler { [weak self] _, args in
            guard let args, args.newSize.width != args.previousSize.width else { return }
            self?.fitLimits(in: Double(args.newSize.width))
        }
        let content = StackPanel()
        content.children.append(header)
        content.children.append(table)
        view.child = content
        ComposerTray.style(view)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Status panel"))
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        sessionID = id
        shown = nil
        expandedRows = []
        offsets = [:]
        follow()
    }

    private func close() {
        guard let session else { return }
        model.closeCodexStatus(for: session)
    }

    private var session: SessionRecord? {
        sessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func follow() {
        generation += 1
        let current = generation
        let next = withObservationTracking { projection() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard next != shown || next == nil else { return }
        if (next == nil) != (shown == nil) { log.write("codex status: \(next == nil ? "closed" : "shown")") }
        shown = next
        draw()
    }

    private func projection() -> CodexStatusProjection? {
        guard let id = sessionID, let session, CodexStatusProjection.covers(session),
              let reading = model.codexStatusBySessionID[id] else { return nil }
        let state = model.codexPresentationBySessionID[id]
        return CodexStatusProjection(
            sessionID: state?.thread?.sessionID, threadID: session.providerSessionID,
            descendantThreadIDs: CodexStatusProjection.descendantThreadIDs(in: state),
            tokenUsage: state?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage
                ?? model.restoredCodexTokenUsageBySessionID[id],
            rateLimits: reading.rateLimits, isReadingRateLimits: reading.isReading,
            selectedModel: model.composerCodexCapabilities(for: session).modelCatalog.selection?.model)
    }

    private func draw() {
        let held = KeptKeyboard(in: table)
        defer { held?.restore(in: table) }
        table.children.clear()
        table.rowDefinitions.clear()
        limits = []
        labelWidth = 0
        view.visibility = shown == nil ? .collapsed : .visible
        for (index, row) in (shown?.rows ?? []).enumerated() {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            table.rowDefinitions.append(height)
            switch row {
            case let .identifiers(label, ids):
                place(label: label, row: index)
                place(identifiers(ids, row: index), row: index, column: 1, span: 2)
            case let .value(label, text, metadata):
                place(label: label, row: index)
                place(Self.words(text, metadata: metadata), row: index, column: 1, span: 2)
            case let .rateLimit(label, remaining, text, metadata):
                place(label: label, row: index)
                let level = LimitBar.make(remaining / 100, tint: WindowsTheme.text)
                level.verticalAlignment = .top
                place(level, row: index, column: 1)
                let words = Self.words(text, metadata: metadata)
                words.textWrapping = .wrap
                words.horizontalAlignment = .left
                place(words, row: index, column: 2)
                limits.append((level, words))
            case let .section(title):
                let words = Self.words(title)
                words.fontWeight = UWP.FontWeight(weight: 500)
                place(words, row: index, span: 3)
            case .spacer:
                let space = Border()
                space.height = 12
                place(space, row: index, span: 3)
            }
        }
        fitLimits(in: table.actualWidth)
    }

    private func place(label: String, row: Int) {
        let words = Self.words(label, isLabel: true)
        words.verticalAlignment = .top
        place(words, row: row)
        try? words.measure(.init(width: .infinity, height: .infinity))
        labelWidth = max(labelWidth, Double(words.desiredSize.width))
    }

    private func fitLimits(in width: Double) {
        guard width > 0 else { return }
        let showsBars = width >= Self.widthWithBars
        let room = width - labelWidth - Self.columnSpacing - (showsBars ? Self.barWidth + Self.columnSpacing : 0)
        for (bar, words) in limits {
            bar.visibility = showsBars ? .visible : .collapsed
            try? Grid.setColumn(words, showsBars ? 2 : 1)
            try? Grid.setColumnSpan(words, showsBars ? 1 : 2)
            words.maxWidth = max(0, room)
        }
    }

    private func identifiers(_ ids: [String], row: Int) -> FrameworkElement {
        let isExpanded = expandedRows.contains(row)
        let list = StackPanel()
        list.spacing = 4
        for id in isExpanded ? ids : Array(ids.prefix(Self.visibleIdentifiers)) {
            let words = Self.words(id)
            words.isTextSelectionEnabled = true
            WindowsTheme.dressSelection(of: words)
            list.children.append(words)
        }
        let hidden = ids.count - Self.visibleIdentifiers
        guard hidden > 0 else { return list }
        let column = StackPanel()
        column.spacing = 4
        column.children.append(isExpanded ? scrolled(list, row: row) : list)
        let name = isExpanded ? L10n.string("Collapse thread list")
            : hidden == 1 ? L10n.string("Show 1 more thread") : L10n.format("Show %lld more threads", Int64(hidden))
        let more = ConversationStyle.plainButton(SettingsGroup.text(name), name: name) { [weak self] in
            guard let self else { return }
            self.offsets[row] = nil
            if isExpanded { self.expandedRows.remove(row) } else { self.expandedRows.insert(row) }
            self.draw()
        }
        KeptKeyboard.name(more, "threads \(row)")
        more.horizontalAlignment = .left
        column.children.append(more)
        return column
    }

    private func scrolled(_ list: StackPanel, row: Int) -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.maxHeight = Self.expandedHeight
        list.padding = Thickness(left: 0, top: 0, right: 14, bottom: 0)
        scroller.content = list
        let offset = offsets[row] ?? 0
        scroller.loaded.addHandler { sender, _ in _ = try? (sender as? ScrollViewer)?.changeView(nil, offset, nil, true) }
        scroller.viewChanged.addHandler { [weak self] sender, _ in
            if let shown = sender as? ScrollViewer, shown.isLoaded { self?.offsets[row] = shown.verticalOffset }
        }
        return scroller
    }

    private func place(_ element: FrameworkElement, row: Int, column: Int = 0, span: Int = 1) {
        try? Grid.setRow(element, Int32(row))
        try? Grid.setColumn(element, Int32(column))
        try? Grid.setColumnSpan(element, Int32(span))
        table.children.append(element)
    }

    private static func words(_ value: String, metadata: String? = nil, isLabel: Bool = false) -> TextBlock {
        let block = SettingsGroup.text(metadata == nil ? value : "")
        block.fontSize = fontSize
        block.fontFamily = ConversationStyle.codeFont()
        block.foreground = isLabel ? WindowsTheme.secondaryText.brush : WindowsTheme.text.brush
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        block.verticalAlignment = .center
        guard let metadata else { return block }
        WholeWords.fill(block, with: [AccountEntryView.run(value, WindowsTheme.text),
                                      AccountEntryView.run(" " + metadata, WindowsTheme.secondaryText)])
        return block
    }
}
