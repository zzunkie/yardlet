import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CodexChangesRow {
    static let step = 100
    private static let pause = Duration.seconds(1)
    private static let rowHeight = 28.0
    private static let maxHeight = 124.0

    let view = Border()
    private let read: (@MainActor () -> [CodexChangeHandoff])?
    private let open: @MainActor (URL) -> Void
    private let log: QAEventLog
    private let count = ComposerParts.label("", size: ConversationStyle.captionSize, color: WindowsTheme.secondaryText,
                                            weight: 600)
    private let caret = ConversationStyle.caret(isOpen: false)
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private lazy var more = ConversationStyle.plainButton(
        ConversationStyle.text(L10n.string("Show more"), size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                               wraps: false),
        name: L10n.string("Show more")) { [weak self] in self?.drawMore() }
    private var changes: [CodexChangeHandoff] = []
    private var drawn = 0
    private var isOpen = false
    private var generation = 0

    init(_ read: (@MainActor () -> [CodexChangeHandoff])?, log: QAEventLog, open: @escaping @MainActor (URL) -> Void) {
        self.read = read
        self.log = log
        self.open = open
        ConversationStyle.steadyDigits(count)
        view.visibility = .collapsed
        guard read != nil else { return }
        make()
        follow()
    }

    func stop() { generation += 1 }

    private func make() {
        let title = ComposerParts.label(L10n.string("Codex changes"), size: ConversationStyle.captionSize,
                                        color: WindowsTheme.secondaryText, weight: 600)
        let words = ConversationStyle.row([caret, ConversationStyle.icon("\u{E71B}", size: 12), title, count], spacing: 6)
        words.minHeight = Self.rowHeight
        let toggle = ConversationStyle.disclosure(words, name: L10n.string("Codex changes"), isOpen: false) { [weak self] open in
            self?.show(open)
        }
        scroller.content = list
        scroller.maxHeight = Self.maxHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.visibility = .collapsed
        let stack = StackPanel()
        stack.children.append(toggle)
        stack.children.append(scroller)
        view.child = stack
        view.padding = Thickness(left: 10, top: 3, right: 8, bottom: 3)
        view.background = WindowsTheme.subtleFill.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
    }

    private func follow() {
        guard let read else { return }
        generation += 1
        let current = generation
        let next = withObservationTracking(read) { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: Self.pause)
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        update(next)
    }

    private func update(_ next: [CodexChangeHandoff]) {
        guard next != changes else { return }
        let grows = next.count > changes.count && Array(next.prefix(changes.count)) == changes
        changes = next
        count.text = String(next.count)
        view.visibility = next.isEmpty ? .collapsed : .visible
        log.write("codex changes: \(next.count)")
        let held = KeptKeyboard(in: list)
        defer { held?.restore(in: list) }
        if !grows {
            list.children.clear()
            drawn = 0
        }
        guard isOpen else { return }
        drawMore(keeping: grows ? drawn : Self.step)
    }

    private func show(_ open: Bool) {
        isOpen = open
        caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
        scroller.visibility = open ? .visible : .collapsed
        if open { drawMore(keeping: max(drawn, Self.step)) }
    }

    private func drawMore(keeping kept: Int? = nil) {
        var index: UInt32 = 0
        if list.children.indexOf(more, &index) { list.children.removeAt(index) }
        let end = min(changes.count, max(kept ?? drawn + Self.step, Self.step))
        while drawn < end {
            list.children.append(row(changes[drawn]))
            drawn += 1
        }
        if drawn < changes.count { list.children.append(more) }
    }

    private func row(_ change: CodexChangeHandoff) -> UIElement {
        let content = Grid()
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        content.columnSpacing = 6
        content.minHeight = Self.rowHeight
        let tint = change.isVerified ? ConversationStyle.green : ConversationStyle.red
        let status = ConversationStyle.text(change.status, size: ConversationStyle.captionSize, tone: .tertiary,
                                            selectable: false, wraps: false)
        status.verticalAlignment = .center
        let parts = [ConversationStyle.icon(change.isVerified ? "\u{E930}" : "\u{F140}", size: 12, brush: tint.solid.brush),
                     SidePanelParts.path(change.locationLabel), status] as [FrameworkElement]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            content.children.append(part)
        }
        let button = ConversationStyle.plainButton(content, name: change.locationLabel) { [weak self] in
            guard let url = change.verifiedURL else { return }
            self?.log.write("codex changes: opening \(QAEventLog.masked(url.lastPathComponent))")
            self?.open(DiffFile.url(url, line: change.line.map { Int($0) }))
        }
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        guard change.isVerified, let url = change.verifiedURL else {
            let waiting = WaitingButton(button)
            waiting.show(isReady: false, reason: L10n.string("Path is outside the task workspace"))
            return waiting.view
        }
        let help = L10n.string("Open in Files") + "\n" + url.nativePath
        try? ToolTipService.setToolTip(content, help)
        try? AutomationProperties.setHelpText(button, help)
        return button
    }
}
