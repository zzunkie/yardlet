import Foundation
import UWP
import WinUI

struct SidebarRowFacts: Equatable {
    var isScheduledRun = false
    var isRenaming = false
    var isWaiting = false
    var pullRequest: TaskPullRequestRowMark?
    var cpuPercent: Int?

    var showsRing: Bool { isRenaming || isWaiting }

    func spoken(worktree: String?) -> [String] {
        [isRenaming ? L10n.string("Renaming…") : isWaiting ? L10n.string("In progress") : nil,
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
    struct SplitButtons {
        let isPinned: @MainActor () -> Bool
        let togglePin: @MainActor () -> Void
        let archive: @MainActor () -> Void
    }

    let view = Grid()
    var facts: SidebarRowFacts { followed.value }
    var onFacts: @MainActor () -> Void = {}
    var onButton: @MainActor () -> Void = {}
    private let followed: UnseenFacts<SidebarRowFacts>
    private var ring: ProgressRing?
    private var isPaused = false
    private let marks = StackPanel()
    private var status: SidebarTaskStatus?
    private var isWorktree = false
    private var drawn: [SidebarRowTrailingItem] = []
    private var percentLabel: TextBlock?
    private var drewRing = false
    private let showsOneMark = NewDesign.shows(.sidebarRows)
    private var mark: SidebarRowMark?
    private var drawnMark: SidebarRowMark?
    private var buttons: StackPanel?
    private var menu: FlyoutBase?
    private var startNested: (@MainActor () -> Void)?
    private var split: SplitButtons?
    private var pin: (button: Button, isPinned: Bool)?
    private var isHovering = false
    private var isMenuOpen = false
    private static let cell: Double = 14

    init(read: @escaping @MainActor () -> SidebarRowFacts) {
        followed = UnseenFacts(SidebarRowFacts(), read: read)
        marks.orientation = .horizontal
        marks.minWidth = showsOneMark ? 0 : Self.cell
        marks.horizontalAlignment = .right
        marks.verticalAlignment = .center
        view.margin = Thickness(left: 3, top: 0, right: 0, bottom: 0)
        view.verticalAlignment = .center
        view.children.append(marks)
        followed.onChange = { [weak self] isDifferent in
            self?.draw()
            if isDifferent { self?.onFacts() }
        }
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        followed.setPaused(paused)
        ring?.isActive = !paused
    }

    func show(status: SidebarTaskStatus?, isWorktree: Bool = false, mark: SidebarRowMark? = nil) {
        self.status = status
        self.mark = mark
        self.isWorktree = isWorktree
        if followed.reads == 0 { follow() } else { draw() }
    }

    func follow() {
        followed.follow()
        draw()
    }

    func offer(menu: FlyoutBase, startNested: (@MainActor () -> Void)?, split: SplitButtons? = nil) {
        self.menu = menu
        self.startNested = startNested
        self.split = split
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
        let isShown = menu != nil && (isHovering || isMenuOpen) && !facts.showsRing
        if isShown, buttons == nil { makeButtons() }
        if isShown { showPin() }
        buttons?.visibility = isShown ? .visible : .collapsed
        marks.visibility = isShown ? .collapsed : .visible
    }

    private func makeButtons() {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 1
        row.verticalAlignment = .center
        row.margin = Thickness(left: 3, top: 0, right: 4 - SidebarStyle.rowTrailingPadding, bottom: 0)
        if let split { fill(row, with: split) } else { fill(row) }
        buttons = row
        view.children.append(row)
    }

    private func fill(_ row: StackPanel, with split: SplitButtons) {
        let isPinned = split.isPinned()
        let toggle = Self.button(Self.pinGlyph(isPinned), name: Self.pinTitle(isPinned))
        toggle.click.addHandler { [weak self] _, _ in
            split.togglePin()
            self?.showPin()
        }
        pin = (toggle, isPinned)
        row.children.append(toggle)
        let archive = Self.button("\u{E7B8}", name: L10n.string("Archive"))
        archive.click.addHandler { _, _ in split.archive() }
        row.children.append(archive)
    }

    private func showPin() {
        guard let split, let pin, split.isPinned() != pin.isPinned else { return }
        let isPinned = !pin.isPinned, title = Self.pinTitle(isPinned)
        self.pin = (pin.button, isPinned)
        (pin.button.content as? FontIcon)?.glyph = Self.pinGlyph(isPinned)
        try? AutomationProperties.setName(pin.button, title)
        try? ToolTipService.setToolTip(pin.button, title)
    }

    static func pinTitle(_ isPinned: Bool) -> String { L10n.string(isPinned ? "Unpin" : "Pin") }

    private static func pinGlyph(_ isPinned: Bool) -> String { isPinned ? "\u{E77A}" : "\u{E718}" }

    private func fill(_ row: StackPanel) {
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
    }

    private static func button(_ glyph: String, name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 10, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: 6, side: 22)
        button.minWidth = 21
        button.isTabStop = false
        return button
    }

    private func draw() {
        if showsOneMark { drawMark() } else { drawItems() }
        showButtons()
    }

    private func drawMark() {
        let next = SidebarEndMark.mark(mark, with: facts.pullRequest)
        guard facts.showsRing != drewRing || next != drawnMark else { return }
        drawnMark = next
        drewRing = facts.showsRing
        marks.children.clear()
        ring = nil
        if facts.showsRing { addRing() } else if let next { marks.children.append(SidebarEndMark.view(next)) }
    }

    private func addRing() {
        let ring = ProgressRing()
        ring.isActive = !isPaused
        self.ring = ring
        marks.children.append(Self.place(ring: ring, title: L10n.string(facts.isRenaming ? "Renaming…" : "In progress")))
    }

    private func drawItems() {
        let items = SidebarTaskIndicatorProjection.trailingItems(
            isScheduledRun: facts.isScheduledRun, isWorktree: isWorktree, pullRequest: facts.pullRequest,
            cpuPercent: facts.cpuPercent, status: status)
        if !facts.showsRing, !drewRing, let percentLabel, items != drawn, Self.differOnlyInPercent(items, drawn) {
            drawn = items
            percentLabel.text = items.compactMap(Self.percent).first ?? ""
        } else if facts.showsRing != drewRing || items != drawn {
            drawn = items
            percentLabel = nil
            drewRing = facts.showsRing
            marks.children.clear()
            ring = nil
            if facts.showsRing {
                addRing()
            } else {
                for item in items { marks.children.append(view(of: item)) }
            }
        }
    }

    private static func place(ring: ProgressRing, title: String) -> FrameworkElement {
        ring.width = 12
        ring.height = 12
        try? ToolTipService.setToolTip(ring, title)
        return place(ring)
    }

    private static func percent(_ item: SidebarRowTrailingItem) -> String? {
        if case let .cpu(percent) = item { "\(percent)%" } else { nil }
    }

    private static func differOnlyInPercent(_ items: [SidebarRowTrailingItem], _ drawn: [SidebarRowTrailingItem]) -> Bool {
        items.count == drawn.count && zip(items, drawn).allSatisfy { $0 == $1 || (percent($0) != nil && percent($1) != nil) }
    }

    private func view(of item: SidebarRowTrailingItem) -> FrameworkElement {
        switch item {
        case .scheduled: return Self.place(ComposerParts.glyph(ConversationStyle.Glyph.clock, size: 10))
        case .worktree: return Self.place(ComposerParts.glyph(ConversationStyle.Glyph.branch, size: 10))
        case let .pullRequest(mark):
            return Self.place(ComposerParts.glyph(PullRequestTones.glyph(mark.glyph), size: 10,
                                                  color: PullRequestTones.colors(mark.tone).text))
        case .cpu:
            let label = ConversationStyle.steady(ComposerParts.label(Self.percent(item) ?? "", size: 12, weight: 400))
            percentLabel = label
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 2
            row.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
            row.children.append(ComposerParts.glyph("\u{E950}", size: 10))
            row.children.append(label)
            return row
        case let .status(status): return Self.place(SidebarStatusMark.view(status))
        }
    }

    private static func place(_ mark: FrameworkElement) -> FrameworkElement {
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        let frame = Border()
        SidebarStyle.leastSquare(cell, of: frame)
        frame.child = mark
        return frame
    }
}
