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
    private var sessionID: SessionRecord.ID?
    private var shown: CodexStatusProjection?
    private var expandedRows: Set<Int> = []
    private var generation = 0

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        let title = SettingsGroup.text(L10n.string("Status panel"))
        title.fontSize = 13
        title.verticalAlignment = .center
        try? AutomationProperties.setHeadingLevel(title, .level3)
        let close = ConversationStyle.plainButton(SettingsGroup.text(L10n.string("Close")), name: L10n.string("Close")) {
            [weak self] in self?.close()
        }
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.children.append(title)
        try? Grid.setColumn(close, 1)
        header.children.append(close)
        table.columnSpacing = 10
        table.rowSpacing = 4
        SidebarStyle.columns(table, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let content = StackPanel()
        content.spacing = 6
        content.children.append(header)
        content.children.append(table)
        view.child = content
        view.padding = Thickness(left: 12, top: 6, right: 8, bottom: 10)
        view.background = WindowsTheme.subtleFill.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        view.visibility = .collapsed
        WindowsTheme.conversationColumn(view, inset: 12, top: 6)
        try? AutomationProperties.setName(view, L10n.string("Status panel"))
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        sessionID = id
        shown = nil
        expandedRows = []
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
        guard let id = sessionID, let reading = model.codexStatusBySessionID[id], let session else { return nil }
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
        table.children.clear()
        table.rowDefinitions.clear()
        view.visibility = shown == nil ? .collapsed : .visible
        for (index, row) in (shown?.rows ?? []).enumerated() {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            table.rowDefinitions.append(height)
            switch row {
            case let .identifiers(label, ids):
                place(Self.words(label, isLabel: true), row: index)
                place(identifiers(ids, row: index), row: index, column: 1, span: 3)
            case let .value(label, text, metadata):
                place(Self.words(label, isLabel: true), row: index)
                let line = [Self.words(text)] + (metadata.map { [Self.words($0, isLabel: true)] } ?? [])
                place(ConversationStyle.row(line, spacing: 6), row: index, column: 1, span: 3)
            case let .rateLimit(label, remaining, text, metadata):
                place(Self.words(label, isLabel: true), row: index)
                let level = AccountLimits.bar(remaining / 100, tint: WindowsTheme.text)
                level.minWidth = 56
                level.verticalAlignment = .center
                place(level, row: index, column: 1)
                place(Self.words(text), row: index, column: 2)
                place(Self.words(metadata, isLabel: true), row: index, column: 3)
            case let .section(title):
                let words = Self.words(title)
                words.fontWeight = UWP.FontWeight(weight: 500)
                place(words, row: index, span: 4)
            case .spacer:
                let space = Border()
                space.height = 6
                place(space, row: index, span: 4)
            }
        }
    }

    private func identifiers(_ ids: [String], row: Int) -> FrameworkElement {
        let isExpanded = expandedRows.contains(row)
        let list = StackPanel()
        list.spacing = 4
        for id in isExpanded ? ids : Array(ids.prefix(Self.visibleIdentifiers)) {
            let words = Self.words(id)
            words.isTextSelectionEnabled = true
            words.textTrimming = .characterEllipsis
            list.children.append(words)
        }
        let hidden = ids.count - Self.visibleIdentifiers
        guard hidden > 0 else { return list }
        let name = isExpanded ? L10n.string("Collapse thread list")
            : hidden == 1 ? L10n.string("Show 1 more thread") : L10n.format("Show %lld more threads", Int64(hidden))
        let more = ConversationStyle.plainButton(SettingsGroup.text(name), name: name) { [weak self] in
            guard let self else { return }
            if isExpanded { self.expandedRows.remove(row) } else { self.expandedRows.insert(row) }
            self.draw()
        }
        more.horizontalAlignment = .left
        list.children.append(more)
        return list
    }

    private func place(_ element: FrameworkElement, row: Int, column: Int = 0, span: Int = 1) {
        try? Grid.setRow(element, Int32(row))
        try? Grid.setColumn(element, Int32(column))
        try? Grid.setColumnSpan(element, Int32(span))
        table.children.append(element)
    }

    private static func words(_ value: String, isLabel: Bool = false) -> TextBlock {
        let block = SettingsGroup.text(value)
        block.fontSize = fontSize
        block.fontFamily = ConversationStyle.codeFont()
        block.foreground = isLabel ? WindowsTheme.secondaryText.brush : WindowsTheme.text.brush
        block.textWrapping = .noWrap
        block.verticalAlignment = .center
        return block
    }
}
