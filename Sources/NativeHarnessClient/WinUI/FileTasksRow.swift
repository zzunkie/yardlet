import Foundation
import UWP
import WinUI

@MainActor
final class FileTasksRow {
    let view = Border()
    var onChange: @MainActor () -> Void = {}
    private let services: FileTaskServices?
    private let log: QAEventLog
    private var file: URL?
    private var lookup: Task<Void, Never>?
    private var tasks = FileTasks()
    private var names: [TextBlock] = []
    private var others: [FrameworkElement] = []

    init(_ services: FileTaskServices?, log: QAEventLog) {
        self.services = services
        self.log = log
        view.visibility = .collapsed
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    var isShown: Bool { view.visibility == .visible }

    func show(_ next: URL?, refresh: Bool = false) {
        guard let services else { return }
        if next != file {
            file = next
            draw(FileTasks())
        } else if !refresh {
            return
        }
        lookup?.cancel()
        guard let next else { return }
        lookup = Task { [weak self] in
            let found = await services.lookup(next)
            guard let self, !Task.isCancelled, self.file == next else { return }
            self.log.write("file tasks: \(found.edited.count) edited, \(found.readOnly.count) read")
            self.draw(found)
        }
    }

    private func draw(_ next: FileTasks) {
        guard next != tasks else { return }
        tasks = next
        names = []
        others = []
        view.child = next.isEmpty ? nil : line(next)
        view.visibility = next.isEmpty ? .collapsed : .visible
        onChange()
        fit()
    }

    private func line(_ tasks: FileTasks) -> UIElement {
        var parts: [UIElement] = []
        func words(_ text: String, tone: ConversationStyle.Tone = .secondary) -> TextBlock {
            let block = ConversationStyle.text(text, size: ConversationStyle.captionSize, tone: tone, selectable: false,
                                               wraps: false)
            block.verticalAlignment = .center
            return block
        }
        func fixed(_ block: TextBlock) -> TextBlock {
            others.append(block)
            return block
        }
        if !tasks.edited.isEmpty { parts.append(fixed(words(L10n.string("Edited in")))) }
        for (offset, item) in tasks.edited.prefix(FileTasks.lineLimit).enumerated() {
            if offset > 0 { parts.append(fixed(words("·", tone: .tertiary))) }
            let title = item.name(in: services?.currentTaskID), day = RelativeTime.day(item.at)
            let name = words(title)
            name.foreground = WindowsTheme.accentText.brush
            names.append(name)
            let button = ConversationStyle.plainButton(ConversationStyle.row([name, fixed(words(day))], spacing: 4),
                                                       name: "\(title), \(day)") { [weak self] in self?.open(item) }
            try? ToolTipService.setToolTip(button, item.help)
            parts.append(button)
        }
        if let title = tasks.moreTitle { parts.append(moreButton(title, tasks)) }
        let row = ConversationStyle.row(parts, spacing: 6)
        row.horizontalAlignment = .left
        return row
    }

    private func moreButton(_ title: String, _ tasks: FileTasks) -> Button {
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                           wraps: false)
        let content = ConversationStyle.row([words, ConversationStyle.icon("\u{E70D}", size: 8)], spacing: 4)
        let button = ConversationStyle.plainButton(content, name: title) {}
        try? ToolTipService.setToolTip(button, L10n.string("Tasks that edited or read this file"))
        let menu = MenuFlyout()
        menu.placement = .bottomEdgeAlignedLeft
        let groups = [(L10n.string("Edited in"), tasks.more), (L10n.string("Only read in"), tasks.readOnly)]
        for (heading, items) in groups where !items.isEmpty {
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            let head = MenuFlyoutItem()
            head.text = heading
            head.isEnabled = false
            menu.items.append(head)
            for item in items.prefix(FileTasks.menuLimit) {
                let name = "\(item.name(in: services?.currentTaskID)) · \(RelativeTime.day(item.at))"
                menu.items.append(TaskActions.item(name) { [weak self] in self?.open(item) })
            }
        }
        button.flyout = menu
        others.append(button)
        return button
    }

    private func open(_ item: FileTasks.Item) {
        log.write("file tasks: opening \(item.title)")
        services?.open(item)
    }

    private func fit() {
        guard !names.isEmpty, view.actualWidth > 0 else { return }
        let gaps = Double(others.count + names.count) * 8
        let room = view.actualWidth - view.padding.left - view.padding.right - gaps - others.reduce(0) { $0 + $1.actualWidth }
        let limit = max(40, room / Double(names.count))
        for name in names where abs(name.maxWidth - limit) > 1 { name.maxWidth = limit }
    }
}
