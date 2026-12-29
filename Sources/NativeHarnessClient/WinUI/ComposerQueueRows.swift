import UWP
import WinUI

@MainActor
final class ComposerQueueRows {
    enum Action: Hashable {
        case moveUp, moveDown, retry, sendNow, stopAndSend, edit, remove, resume, cancelEdit
    }

    struct Message: Equatable {
        var id: String
        var title: String
        var hasFailed: Bool
        var isFromTask = false
        var chip: ComposerQueueChip
        var offers: Set<Action>
        var isConnected = true

        var buttons: Set<Action> {
            var buttons: Set<Action> = []
            if chip.canMoveUp { buttons.insert(.moveUp) }
            if chip.canMoveDown { buttons.insert(.moveDown) }
            if hasFailed, offers.contains(.retry) {
                buttons.insert(.retry)
            } else if chip.send != nil, offers.contains(.sendNow) {
                buttons.insert(.sendNow)
            } else if chip.showsStopAndSendInline, chip.stopAndSend != nil {
                buttons.insert(.stopAndSend)
            }
            if !isFromTask { buttons.insert(.edit) }
            buttons.insert(.remove)
            return buttons.intersection(offers)
        }
    }

    enum Row: Equatable {
        case editing, paused, resuming
        case message(Message)

        var key: String {
            switch self {
            case .editing: "editing"
            case .paused, .resuming: "paused"
            case let .message(message): "message \(message.id)"
            }
        }

        var buttons: Set<Action> {
            switch self {
            case .editing: [.cancelEdit]
            case .paused, .resuming: [.resume]
            case let .message(message): message.buttons
            }
        }
    }

    private struct Drawn {
        let row: Row
        let view: FrameworkElement
        let buttons: [Action: Button]
    }

    var act: @MainActor (Action, _ message: String) -> Void = { _, _ in }
    private var task: String?
    private var drawn: [Drawn] = []

    func show(_ rows: [Row], of task: String?, in panel: StackPanel, leave: @escaping @MainActor () -> Void) {
        let held = held
        let next = task == self.task ? held.flatMap { Self.next(after: $0.action, of: $0.key, in: rows) } : nil
        self.task = task
        if held != nil, next == nil { leave() }
        let old = drawn, kept = Dictionary(old.map { ($0.row.key, $0) }, uniquingKeysWith: { first, _ in first })
        drawn = rows.map { row in
            if let same = kept[row.key], same.row == row { return same }
            return make(row)
        }
        panel.keepChildren(drawn.map(\.view), shown: old.map(\.view))
        panel.visibility = drawn.isEmpty ? .collapsed : .visible
        guard let held, let next else { return }
        guard let button = drawn.first(where: { $0.row.key == held.key })?.buttons[next] else { return leave() }
        guard button.focusState == .unfocused else { return }
        try? button.updateLayout()
        let give: @MainActor () -> Void = {
            guard (try? button.focus(held.state)) == true else { return leave() }
            if next != held.action { button.leaveOutQuickPress() }
        }
        if !WindowKeyboard.waits(for: button, give) { give() }
    }

    nonisolated static func next(after action: Action, of key: String, in rows: [Row]) -> Action? {
        guard let buttons = rows.first(where: { $0.key == key })?.buttons else { return nil }
        if buttons.contains(action) { return action }
        let other: Action? = switch action {
        case .moveUp: .moveDown
        case .moveDown: .moveUp
        default: nil
        }
        return other.flatMap { buttons.contains($0) ? $0 : nil }
    }

    private var held: (key: String, action: Action, state: FocusState)? {
        for row in drawn {
            for (action, button) in row.buttons where button.focusState != .unfocused {
                return (row.row.key, action, button.focusState)
            }
        }
        return nil
    }

    private func make(_ row: Row) -> Drawn {
        switch row {
        case .editing:
            let made = ComposerFollowUps.editingRow { [weak self] in self?.act(.cancelEdit, "") }
            return Drawn(row: row, view: made.view, buttons: [.cancelEdit: made.button])
        case .paused, .resuming:
            let made = ComposerFollowUps.pausedRow { [weak self] in self?.act(.resume, "") }
            made.view.isHitTestVisible = row == .paused
            made.view.opacity = row == .paused ? 1 : 0.5
            return Drawn(row: row, view: made.view, buttons: [.resume: made.button])
        case let .message(message):
            let id = message.id
            let made = ComposerFollowUps.queueRow(message) { [weak self] in self?.act($0, id) }
            made.view.isHitTestVisible = message.isConnected
            made.view.opacity = message.isConnected ? 1 : 0.5
            return Drawn(row: row, view: made.view, buttons: made.buttons)
        }
    }
}
