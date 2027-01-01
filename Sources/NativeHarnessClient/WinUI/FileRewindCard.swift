import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class FileRewindCard {
    private static let gap = Double(DesignSpaceMetrics.s8)
    private static let side = Double(DesignSpaceMetrics.s16)

    let view = StackPanel()
    var openChanges: @MainActor () -> Void = {}
    var onLoseKeyboard: @MainActor () -> Void = {}
    private let model: AppModel
    private let log: QAEventLog
    private var rows = StackPanel()
    private var taskID: SessionRecord.ID?
    private var isCovered = false
    private var reads = 0
    private var wasIdle: Bool?
    private var shown = FileRewindCardReading()
    private var height: Double = 0

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        view.spacing = Self.gap
        view.visibility = .collapsed
        WindowsTheme.conversationColumn(view, bottom: Self.gap)
        TextScale.shared.follow(self) { [weak self] in self?.fit() }
    }

    func show(_ id: SessionRecord.ID?, isCovered: Bool) {
        guard id != taskID || isCovered != self.isCovered else { return }
        if id != taskID { wasIdle = nil }
        taskID = id
        self.isCovered = isCovered
        read()
    }

    func fit(height: Double) {
        guard height != self.height else { return }
        self.height = height
        fit()
    }

    private func fit() {
        let ratio = TextScale.shared.value.ratio(DesignParts.wordSize)
        let next: Visibility = shown.showsFiles(in: height, textRatio: ratio) ? .visible : .collapsed
        if rows.visibility != next { rows.visibility = next }
    }

    private func currentActions() -> TaskFileRewindActions? {
        taskID.flatMap(model.store.session).flatMap { model.taskFileRewindActions(for: $0) }
    }

    private func read() {
        reads += 1
        let read = reads
        let (actions, state) = withObservationTracking {
            let actions = currentActions()
            return (actions, actions?.state)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.read()
            }
        }
        guard let actions, let state else { return draw(FileRewindCardReading()) }
        draw(FileRewindCardReading(state, isIdle: actions.isIdle, isCovered: isCovered))
        guard actions.isIdle != wasIdle else { return }
        wasIdle = actions.isIdle
        Task { await actions.refresh() }
    }

    private func draw(_ next: FileRewindCardReading) {
        guard next != shown else { return }
        shown = next
        let kept = KeptKeyboard(in: view)
        view.children.clear()
        if next.offersRewind { view.children.append(card(next)) }
        for notice in next.notices { view.children.append(line(notice)) }
        view.visibility = next.isEmpty ? .collapsed : .visible
        fit()
        log.write("file rewind: \(next.count) changed, \(next.notices.count) notices")
        if let kept, !kept.restore(in: view) { onLoseKeyboard() }
    }

    private func card(_ reading: FileRewindCardReading) -> UIElement {
        let column = StackPanel()
        rows = StackPanel()
        column.children.append(head(reading.title))
        for file in reading.files { rows.children.append(row(file)) }
        if let more = reading.more { rows.children.append(framed(DesignParts.quietWords(more))) }
        column.children.append(rows)
        let frame = Border()
        frame.background = DesignPartColors.card.brush
        frame.borderBrush = DesignPartColors.outline.brush
        frame.borderThickness = DesignParts.even(1)
        frame.backgroundSizing = .outerBorderEdge
        frame.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        frame.child = column
        return frame
    }

    private func head(_ words: String) -> UIElement {
        let title = DesignParts.words(words)
        title.foreground = WindowsTheme.text.brush
        try? AutomationProperties.setHeadingLevel(title, .level3)
        let rewind = DesignParts.button(L10n.string("Rewind…"), as: .quiet, size: .small) { [weak self] in
            self?.ask(.rewind)
        }
        let changes = DesignParts.button(L10n.string("View changes"), size: .small) { [weak self] in self?.openChanges() }
        let buttons = ConversationStyle.row([rewind, changes], spacing: Self.gap)
        buttons.verticalAlignment = .center
        let head = Grid()
        head.minHeight = FileRewindCardReading.headHeight
        head.padding = DesignParts.sides(Self.side - 1, 4, 9)
        head.columnSpacing = Self.gap
        SidebarStyle.columns(head, [SidebarStyle.star, SidebarStyle.auto])
        for height in [SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            head.rowDefinitions.append(row)
        }
        try? Grid.setColumn(buttons, 1)
        head.children.append(title)
        head.children.append(buttons)
        head.sizeChanged.addHandler { sender, change in
            guard let head = sender as? Grid, let change, change.newSize.width != change.previousSize.width else { return }
            let whole = HomeRows.width(title) + HomeRows.width(buttons) + Self.gap + Self.side + 8
            let isNarrow = !WindowsDesignRoom.fits(whole, in: Double(change.newSize.width))
            for part in [title, buttons] as [FrameworkElement] { try? part.invalidateMeasure() }
            try? Grid.setColumnSpan(title, isNarrow ? 2 : 1)
            try? Grid.setRow(buttons, isNarrow ? 1 : 0)
            try? Grid.setColumn(buttons, isNarrow ? 0 : 1)
            try? Grid.setColumnSpan(buttons, isNarrow ? 2 : 1)
            head.rowSpacing = isNarrow ? 4 : 0
        }
        return head
    }

    private func row(_ file: FileRewindCardReading.File) -> UIElement {
        let name = DesignParts.words(file.name, weight: 400)
        name.foreground = WindowsTheme.text.brush
        let line = Grid()
        line.columnSpacing = Self.gap
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.children.append(name)
        if let counts = file.counts {
            let counted = SidePanelParts.counts(added: counts.additions, removed: counts.deletions)
            try? Grid.setColumn(counted, 1)
            line.children.append(counted)
        }
        HoverHint.show(file.path, on: name, over: line)
        return framed(line)
    }

    private func framed(_ content: FrameworkElement) -> UIElement {
        content.verticalAlignment = .center
        let frame = Border()
        frame.minHeight = FileRewindCardReading.rowHeight
        frame.margin = DesignParts.sides(Self.side - 1, 0)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = DesignParts.sides(0, 1, 0, 0)
        frame.child = content
        return frame
    }

    private func line(_ entry: FileRewindTimelineEntry) -> UIElement {
        let words = DesignParts.quietWords(entry.notice.timelineText)
        HoverHint.show(entry.notice.paths.prefix(20).joined(separator: "\n"), on: words)
        var parts: [UIElement] = [ConversationStyle.icon(FileRewindCardReading.sign(of: entry.notice), size: 12), words]
        if let record = entry.reapplyRecordID {
            parts.append(DesignParts.button(L10n.string("Reapply"), as: .quiet, size: .mini) { [weak self] in
                self?.ask(.reapply(record))
            })
        }
        let line = ConversationStyle.row(parts, shortening: 1, spacing: 9)
        line.minHeight = 28
        return line
    }

    private func ask(_ request: FileRewindReviewing.Request) {
        guard let actions = currentActions(), actions.isIdle else { return }
        let id = actions.taskID
        let reviewing = FileRewindReviewing(request, actions: actions) { [weak model] in
            guard let model, let session = model.store.session(id) else { return false }
            return model.taskFileRewindActions(for: session)?.isIdle == true
        }
        FileRewindDialog(reviewing, log: log).show(over: view) { [weak self] in self?.onLoseKeyboard() }
    }
}

extension DesignParts {
    static func quietWords(_ text: String, size: Double = wordSize) -> TextBlock {
        let words = words(text, size: size, weight: 400)
        words.foreground = WindowsTheme.secondaryText.brush
        return words
    }
}
