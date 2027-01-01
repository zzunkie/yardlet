import Foundation
import UWP
import WinUI

@MainActor
final class ConversationMarkRail {
    private struct Dash: Equatable {
        let width: Double
        let thickness: Double
        let isActive: Bool
    }

    let view = Grid()
    var onJump: @MainActor (ConversationMark) -> Void = { _ in }
    var onMore: @MainActor () -> Void = {}
    var onLoseKeyboard: @MainActor () -> Void = {}
    var senders: @MainActor () -> TaskMessageSenderLookup? = { nil }
    private let rail = Button()
    private let more: Button
    private let column = StackPanel()
    private var lines: [(view: Border, dash: Dash)] = []
    private var list: ConversationMarkMenu?
    private var marks: [ConversationMark] = []
    private var active: Int?
    private var hasMore = false
    private var window = 0..<0
    private var keyboard = ConversationMarkKeyboard()
    private var room = ConversationMarkRoom()
    private var isPointerInside = false
    private var pressed: Int?
    private var aim: (index: Int, at: ContinuousClock.Instant)?
    private var closing: Task<Void, Never>?
    private static let slot = Double(ConversationMarkWindow.slot)
    private static let resting = DesignPartColors.color({ $0.text2.faded(0.42) }, inContrast: { $0.text })

    init() {
        more = ComposerParts.iconButton("\u{E70E}", name: L10n.string("Load more history"), size: 8,
                                        foreground: WindowsTheme.secondaryText, fill: nil, radius: 6, side: 16)
        more.minWidth = ConversationMarkRoom.railWidth
        more.allowFocusOnInteraction = false
        more.visibility = .collapsed
        more.click.addHandler { [weak self] _, _ in self?.onMore() }
        let padding = ConversationMarkRoom.padding
        column.padding = Thickness(left: padding, top: padding, right: padding, bottom: padding)
        column.background = ComposerParts.clear
        column.width = ConversationMarkRoom.railWidth
        ComposerParts.styleFlat(rail, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear)
        DesignParts.ring(around: rail)
        rail.focusVisualMargin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        rail.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        rail.allowFocusOnInteraction = false
        rail.content = column
        try? AutomationProperties.setName(rail, L10n.string("Messages in this conversation"))
        try? AutomationProperties.setHelpText(rail, L10n.string("Shows every message in a list"))
        let side = StackPanel()
        side.verticalAlignment = .center
        side.children.append(more)
        side.children.append(rail)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(side)
        view.background = ComposerParts.clear
        view.horizontalAlignment = .left
        view.verticalAlignment = .center
        view.visibility = .collapsed
        followPointer()
        followKeys()
        TextScale.shared.follow(self) { [weak self] in
            guard let self else { return }
            self.close()
            self.dropList()
        }
    }

    private func followPointer() {
        view.pointerEntered.addHandler { [weak self] _, args in
            if args?.pointer?.pointerDeviceType != .touch { self?.hover(true) }
        }
        view.pointerExited.addHandler { [weak self] _, args in
            if args?.pointer?.pointerDeviceType != .touch { self?.hover(false) }
        }
        column.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, args.pointer?.pointerDeviceType != .touch,
                  let point = try? args.getCurrentPoint(self.column) else { return }
            self.pressed = self.index(at: Double(point.position.y))
        }
        rail.pointerCaptureLost.addHandler { [weak self] _, _ in self?.pressed = nil }
        rail.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            guard let index = self.pressed else {
                _ = self.perform(.space)
                return
            }
            self.pressed = nil
            self.jump(to: index)
        }
    }

    private func followKeys() {
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let key = Self.key(args.key), !ComposerKeys.isShiftDown, !ComposerKeys.isAltDown,
                  !ComposerKeys.isControlDown else { return }
            let presses = key == .space || key == .enter
            if presses, self.more.focusState != .unfocused { return }
            if presses, args.keyStatus.wasKeyDown {
                args.handled = true
                return
            }
            if self.perform(key) { args.handled = true }
        }
        view.lostFocus.addHandler { [weak self] _, _ in
            guard let self, !self.hasKeyboard else { return }
            self.update { $0.focusMoved(to: nil, pointerInside: self.isPointerInside) }
        }
    }

    private static func key(_ key: VirtualKey) -> ConversationMarkKeyboard.Key? {
        switch key {
        case .space: .space
        case .enter: .enter
        case .up: .up
        case .down: .down
        case .escape: .escape
        default: nil
        }
    }

    private var hasKeyboard: Bool { rail.focusState != .unfocused || more.focusState != .unfocused }

    private func index(at height: Double) -> Int? {
        guard !window.isEmpty else { return nil }
        let line = Int(((height - ConversationMarkRoom.padding) / Self.slot).rounded(.down))
        return min(max(window.lowerBound, window.lowerBound + line), window.upperBound - 1)
    }

    func show(_ next: [ConversationMark], hasMore: Bool) {
        let changed = next != marks
        guard changed || hasMore != self.hasMore else { return }
        let added = changed ? ConversationMarkRows.added(above: marks, in: next) : 0
        let isShown = next.count > 1 || hasMore
        marks = next
        self.hasMore = hasMore
        aim = nil
        if added > 0 { active = active.map { $0 + added } }
        if active.map({ !next.indices.contains($0) }) ?? false { active = nil }
        if !isShown {
            if hasKeyboard { onLoseKeyboard() }
            close()
        } else if !hasMore, more.focusState != .unfocused {
            _ = try? rail.focus(.programmatic)
        }
        view.visibility = isShown ? .visible : .collapsed
        more.visibility = hasMore ? .visible : .collapsed
        rail.visibility = next.isEmpty ? .collapsed : .visible
        keyboard.choice = ConversationMarkRows.moved(keyboard.choice, by: added, of: next.count)
        if !hasMore, keyboard.choice == ConversationMarkKeyboard.more { keyboard.choice = next.isEmpty ? nil : 0 }
        draw()
        tellPlace()
        if keyboard.isOpen { fillList(added: added, centers: false) }
    }

    func focus(on index: Int?) {
        guard index != active else { return }
        active = index
        draw()
        tellPlace()
        if keyboard.isOpen { list?.mark(active: active, choice: keyboard.choice) }
    }

    func fit(width: Double, height: Double) {
        let next = ConversationMarkRoom(width: width, height: height)
        guard next != room else { return }
        room = next
        view.margin = Thickness(left: next.leading, top: 0, right: 0, bottom: 0)
        draw()
        if keyboard.isOpen { fillList(centers: true) }
    }

    func close() {
        closing?.cancel()
        update { $0.close() }
    }

    func readerTapped() {
        if !isPointerInside { close() }
    }

    private func tellPlace() {
        let words = active.map { L10n.format("Message %lld of %lld", Int64($0 + 1), Int64(marks.count)) } ?? ""
        try? AutomationProperties.setItemStatus(rail, words)
    }

    private func draw() {
        window = ConversationMarkWindow.range(count: marks.count, active: active,
                                              capacity: ConversationMarkWindow.capacity(height: room.height))
        while lines.count > window.count {
            lines.removeLast()
            column.children.removeAtEnd()
        }
        for (line, index) in window.enumerated() {
            let isActive = index == active
            let dash = Dash(width: Double(ConversationMarkDash.width(of: marks[index], isActive: isActive)),
                            thickness: Double(ConversationMarkDash.thickness(isActive: isActive)), isActive: isActive)
            if line == lines.count {
                let border = Border()
                border.horizontalAlignment = .left
                column.children.append(border)
                lines.append((border, dash))
            } else if lines[line].dash == dash {
                continue
            }
            lines[line].dash = dash
            dress(lines[line].view, as: dash)
        }
    }

    private func dress(_ line: Border, as dash: Dash) {
        let around = (Self.slot - dash.thickness) / 2
        line.width = dash.width
        line.height = dash.thickness
        line.margin = Thickness(left: 0, top: around, right: 0, bottom: around)
        line.cornerRadius = ConversationStyle.corners(dash.thickness / 2)
        line.background = (dash.isActive ? WindowsTheme.text : Self.resting).brush
    }

    @discardableResult
    private func perform(_ key: ConversationMarkKeyboard.Key) -> Bool {
        var next = keyboard
        let recent = aim.flatMap { $0.at.duration(to: .now) < .milliseconds(600) ? $0.index : nil }
        let effect = next.press(key, count: marks.count, active: recent ?? active, hasMore: hasMore)
        update { $0 = next }
        switch effect {
        case .ignored: return false
        case .handled: break
        case .loadMore: onMore()
        case let .jump(index):
            jump(to: index)
            if marks.indices.contains(index) { ScreenReader.say(marks[index].title, from: rail) }
        }
        return true
    }

    private func jump(to index: Int) {
        guard marks.indices.contains(index) else { return }
        aim = (index, .now)
        onJump(marks[index])
    }

    private func hover(_ inside: Bool) {
        isPointerInside = inside
        closing?.cancel()
        guard !inside else {
            if !keyboard.isOpen { update { $0.open(choosing: nil) } }
            return
        }
        closing = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, !self.isPointerInside, !self.staysOpenForKeyboard else { return }
            self.update { $0.close() }
        }
    }

    private var staysOpenForKeyboard: Bool {
        more.focusState != .unfocused || (rail.focusState != .unfocused && keyboard.choice != nil)
    }

    private func update(_ change: (inout ConversationMarkKeyboard) -> Void) {
        var next = keyboard
        change(&next)
        guard next != keyboard else { return }
        let before = keyboard
        keyboard = next
        if next.isOpen != before.isOpen {
            if next.isOpen { fillList(centers: true) }
            list?.view.visibility = next.isOpen ? .visible : .collapsed
        } else if next.isOpen {
            list?.mark(active: active, choice: next.choice)
        }
        if next.isOpen, next.choice != before.choice, let choice = next.choice, let title = list?.title(of: choice) {
            ScreenReader.say(title, from: rail)
        }
    }

    private func fillList(added: Int = 0, centers: Bool) {
        let list = self.list ?? makeList()
        let scale = TextScale.shared.value, rowHeight = ConversationMarkMenu.rowHeight(scale)
        let places = ConversationMarkRows(count: marks.count, hasMore: hasMore, rowHeight: rowHeight)
        list.view.visibility = .visible
        let height = room.listHeight(rowHeight: rowHeight, clearance: ConversationPinnedMessage.clearance)
        list.fit(width: room.listWidth(scale), height: height, of: places)
        list.show(.init(marks: marks, active: active, choice: keyboard.choice, hasMore: hasMore), added: added, centers: centers)
    }

    private func makeList() -> ConversationMarkMenu {
        let list = ConversationMarkMenu(senders: senders)
        list.view.margin = Thickness(left: ConversationMarkRoom.gap, top: 0, right: 0, bottom: 0)
        list.onMore = { [weak self] in self?.onMore() }
        list.onPick = { [weak self] index in
            self?.jump(to: index)
            self?.close()
        }
        try? Grid.setColumn(list.view, 1)
        view.children.append(list.view)
        self.list = list
        return list
    }

    private func dropList() {
        guard list != nil else { return }
        list = nil
        view.children.removeAtEnd()
    }
}
