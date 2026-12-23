import Foundation
import Observation
import UWP
import WinUI

struct SidebarRowFacts: Equatable {
    var isScheduledRun = false
    var isRenaming = false
    var pullRequest: TaskPullRequestRowMark?
    var cpuPercent: Int?

    func spoken(worktree: String?) -> [String] {
        [isRenaming ? L10n.string("Renaming…") : nil,
         isScheduledRun ? L10n.string("Scheduled task") : nil,
         worktree.map { L10n.format("Worktree %@", $0) },
         pullRequest?.accessibilityName,
         cpuPercent.map(SidebarCPUWords.spoken)].compactMap(\.self)
    }

    func help(worktree: String?) -> [String] {
        [isScheduledRun ? L10n.string("Scheduled task") : nil,
         worktree.map { L10n.format("Worktree %@", $0) },
         pullRequest?.help,
         cpuPercent.map(SidebarCPUWords.help)].compactMap(\.self)
    }
}

@MainActor
final class SidebarRowEnd {
    let view = Grid()
    private(set) var facts = SidebarRowFacts()
    var onFacts: @MainActor () -> Void = {}
    var onButton: @MainActor () -> Void = {}
    private let read: @MainActor () -> SidebarRowFacts
    private let marks = StackPanel()
    private var reads = 0
    private var status: SidebarTaskStatus?
    private var isWorktree = false
    private var drawn: [SidebarRowTrailingItem] = []
    private var drewRenaming = false
    private var buttons: StackPanel?
    private var menu: FlyoutBase?
    private var startNested: (@MainActor () -> Void)?
    private var isHovering = false
    private var isMenuOpen = false
    private static let cell: Double = 14

    init(read: @escaping @MainActor () -> SidebarRowFacts) {
        self.read = read
        marks.orientation = .horizontal
        marks.minWidth = Self.cell
        marks.horizontalAlignment = .right
        marks.verticalAlignment = .center
        view.margin = Thickness(left: 3, top: 0, right: 0, bottom: 0)
        view.verticalAlignment = .center
        view.children.append(marks)
    }

    func show(status: SidebarTaskStatus?, isWorktree: Bool = false) {
        self.status = status
        self.isWorktree = isWorktree
        if reads == 0 { follow() } else { draw() }
    }

    func follow() {
        reads += 1
        let current = reads
        facts = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == current else { return }
                let before = self.facts
                self.follow()
                if self.facts != before { self.onFacts() }
            }
        }
        draw()
    }

    func offer(menu: FlyoutBase, startNested: (@MainActor () -> Void)?) {
        self.menu = menu
        self.startNested = startNested
        menu.closed.addHandler { [weak self] _, _ in
            guard let self, self.isMenuOpen else { return }
            self.isMenuOpen = false
            self.showButtons()
        }
    }

    func hover(_ isOver: Bool) {
        guard isOver != isHovering else { return }
        isHovering = isOver
        showButtons()
    }

    private func showButtons() {
        let isShown = menu != nil && (isHovering || isMenuOpen) && !facts.isRenaming
        if isShown, buttons == nil { makeButtons() }
        buttons?.visibility = isShown ? .visible : .collapsed
        marks.visibility = isShown ? .collapsed : .visible
    }

    private func makeButtons() {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 1
        row.verticalAlignment = .center
        row.margin = Thickness(left: 3, top: 0, right: 4 - SidebarStyle.rowTrailingPadding, bottom: 0)
        let options = Self.button("\u{E712}", name: L10n.string("Task options"))
        options.click.addHandler { [weak self] sender, _ in
            guard let self, let menu = self.menu, let button = sender as? FrameworkElement else { return }
            self.isMenuOpen = true
            self.onButton()
            try? menu.showAt(button)
        }
        row.children.append(options)
        if startNested != nil {
            let nested = Self.button("\u{E710}", name: L10n.string("New nested task"))
            nested.click.addHandler { [weak self] _, _ in
                self?.onButton()
                self?.startNested?()
            }
            row.children.append(nested)
        }
        buttons = row
        view.children.append(row)
    }

    private static func button(_ glyph: String, name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 10, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: 6)
        button.width = 21
        button.height = 22
        button.isTabStop = false
        return button
    }

    private func draw() {
        let items = SidebarTaskIndicatorProjection.trailingItems(
            isScheduledRun: facts.isScheduledRun, isWorktree: isWorktree, pullRequest: facts.pullRequest,
            cpuPercent: facts.cpuPercent, status: status)
        if facts.isRenaming != drewRenaming || items != drawn {
            drawn = items
            drewRenaming = facts.isRenaming
            marks.children.clear()
            if facts.isRenaming {
                marks.children.append(Self.ring())
            } else {
                for item in items { marks.children.append(Self.mark(item)) }
            }
        }
        showButtons()
    }

    private static func ring() -> FrameworkElement {
        let ring = ProgressRing()
        ring.isActive = true
        ring.width = 12
        ring.height = 12
        try? ToolTipService.setToolTip(ring, L10n.string("Renaming…"))
        return place(ring)
    }

    private static func mark(_ item: SidebarRowTrailingItem) -> FrameworkElement {
        switch item {
        case .scheduled: return place(ComposerParts.glyph(ConversationStyle.Glyph.clock, size: 10))
        case .worktree: return place(ComposerParts.glyph(ConversationStyle.Glyph.branch, size: 10))
        case let .pullRequest(mark):
            return place(ComposerParts.glyph(PullRequestTones.glyph(mark.glyph), size: 10,
                                             color: PullRequestTones.colors(mark.tone).text))
        case let .cpu(percent):
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 2
            row.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
            row.children.append(ComposerParts.glyph("\u{E950}", size: 10))
            row.children.append(ComposerParts.label("\(percent)%", size: 12, weight: 400))
            return row
        case let .status(status): return place(SidebarStatusMark.view(status))
        }
    }

    private static func place(_ mark: FrameworkElement) -> FrameworkElement {
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        let cell = Border()
        cell.width = Self.cell
        cell.height = Self.cell
        cell.child = mark
        return cell
    }
}
