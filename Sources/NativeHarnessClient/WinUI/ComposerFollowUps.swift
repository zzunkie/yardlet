import Foundation
import UWP
import WinUI

@MainActor
enum ComposerFollowUps {
    static func queueRow(_ message: ComposerQueueRows.Message, act: @escaping @MainActor (ComposerQueueRows.Action) -> Void)
        -> (view: FrameworkElement, buttons: [ComposerQueueRows.Action: Button]) {
        let title = message.title, failed = message.hasFailed, chip = message.chip, shown = message.buttons
        let tint = failed ? ComposerParts.red : WindowsTheme.secondaryText
        let row = Grid()
        row.minHeight = 28
        row.padding = Thickness(left: 9, top: 0, right: 4, bottom: 0)
        row.cornerRadius = ComposerParts.corners(8)
        row.background = WindowsTheme.subtleFill.brush
        row.columnSpacing = 6
        for width in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star),
                      GridLength(value: 0, gridUnitType: .auto), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        let icon = ComposerParts.glyph(message.isFromTask && !failed ? ComposerParts.Glyph.fromTask : glyph(chip), size: 11,
                                       color: tint)
        icon.minWidth = 14
        row.children.append(icon)
        let words = ComposerParts.label(title, size: 12, color: failed ? ComposerParts.red : WindowsTheme.text, weight: 400)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let status = ComposerParts.label(chip.status, size: 12, color: tint, weight: 400)
        try? Grid.setColumn(status, 2)
        row.children.append(status)

        let buttons = StackPanel()
        var made: [ComposerQueueRows.Action: Button] = [:]
        buttons.orientation = .horizontal
        buttons.spacing = 2
        func place(_ button: Button, _ action: ComposerQueueRows.Action, once: Bool) {
            button.click.addHandler { _, _ in if once { PressOnce.act { act(action) } } else { act(action) } }
            buttons.children.append(button)
            made[action] = button
        }
        func button(_ code: String, _ name: String, _ action: ComposerQueueRows.Action, once: Bool = false) {
            let button = ComposerParts.iconButton(code, name: name, size: 10, foreground: tint, fill: nil, radius: 6)
            button.width = 24
            button.height = 24
            place(button, action, once: once)
        }
        let menu = MenuFlyout()
        func menuItem(_ title: String, _ action: ComposerQueueRows.Action) {
            menu.items.append(ComposerParts.menuItem(title) { act(action) })
        }
        if shown.contains(.moveUp) {
            button(ComposerParts.Glyph.arrowUp, L10n.string("Move up"), .moveUp)
            menuItem(L10n.string("Move up"), .moveUp)
        }
        if shown.contains(.moveDown) {
            button(ComposerParts.Glyph.arrowDown, L10n.string("Move down"), .moveDown)
            menuItem(L10n.string("Move down"), .moveDown)
        }
        if shown.contains(.retry) {
            button(ComposerParts.Glyph.retry, L10n.string("Retry"), .retry)
            menuItem(L10n.string("Retry"), .retry)
        } else if shown.contains(.sendNow), let send = chip.send {
            let control = rowChip(send.label, glyph: ComposerParts.Glyph.steer)
            try? ToolTipService.setToolTip(control, send.help)
            place(control, .sendNow, once: true)
            menuItem(send.label, .sendNow)
        } else if shown.contains(.stopAndSend), let stop = chip.stopAndSend {
            let control = rowChip(stop, glyph: ComposerParts.Glyph.stop)
            try? ToolTipService.setToolTip(control, stop)
            place(control, .stopAndSend, once: true)
        }
        if let stop = chip.stopAndSend, message.offers.contains(.stopAndSend) {
            menuItem(stop, .stopAndSend)
        }
        if shown.contains(.edit) {
            button(ComposerParts.Glyph.edit, L10n.string("Edit message"), .edit)
            menuItem(L10n.string("Edit message"), .edit)
        }
        if shown.contains(.remove) {
            button(ComposerParts.Glyph.remove, chip.removeLabel, .remove, once: true)
            menuItem(chip.removeLabel, .remove)
        }
        try? Grid.setColumn(buttons, 3)
        row.children.append(buttons)
        row.contextFlyout = menu
        if let help = chip.help { try? ToolTipService.setToolTip(words, help) }
        try? AutomationProperties.setName(row, "\(L10n.string("Queue")), \(chip.status): \(title)")
        return (row, made)
    }

    private static func rowChip(_ title: String, glyph: String, weight: UInt16 = 500) -> Button {
        ComposerParts.control(title: title, glyph: glyph) { label in
            label.title.fontSize = 12
            label.title.fontWeight = UWP.FontWeight(weight: weight)
        }
    }

    private static func glyph(_ chip: ComposerQueueChip) -> String {
        switch chip.icon {
        case "checkmark.circle": ComposerParts.Glyph.delivered
        case "exclamationmark.circle": ComposerParts.Glyph.failed
        default: ComposerParts.Glyph.clock
        }
    }

    static func editingRow(cancel: @escaping @MainActor () -> Void) -> (view: FrameworkElement, button: Button) {
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(ComposerParts.label(L10n.string("Edit message"), size: 12, weight: 400))
        let button = ComposerParts.control(title: L10n.string("Cancel"))
        button.click.addHandler { _, _ in cancel() }
        try? Grid.setColumn(button, 1)
        row.children.append(button)
        row.margin = Thickness(left: 5, top: 0, right: 0, bottom: 0)
        return (row, button)
    }

    static func pausedRow(resume: @escaping @MainActor () -> Void) -> (view: FrameworkElement, button: Button) {
        let row = Grid()
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        let paused = L10n.string("Queue paused because you interrupted")
        let words = ConversationStyle.row([ComposerParts.glyph(ComposerParts.Glyph.pause, size: 11),
                                           ComposerParts.label(paused, size: 12, weight: 400)], shortening: 1)
        try? ToolTipService.setToolTip(words, paused)
        row.children.append(words)
        let button = rowChip(L10n.string("Resume"), glyph: ComposerParts.Glyph.play, weight: 400)
        button.margin = Thickness(left: 0, top: -4, right: 0, bottom: -4)
        button.click.addHandler { _, _ in resume() }
        try? Grid.setColumn(button, 1)
        row.children.append(button)
        row.margin = Thickness(left: 5, top: 0, right: 0, bottom: 0)
        return (row, button)
    }

    static func menu(policy: FollowUpPolicy, returnMode: FollowUpMode, canSteer: Bool, keys: SendShortcut,
                     pause: (title: String, action: @MainActor () -> Void)? = nil,
                     send: @escaping @MainActor (FollowUpMode) -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.placement = .top
        if let pause {
            menu.items.append(ComposerParts.menuItem(pause.title, action: pause.action))
        }
        menu.items.append(ComposerParts.menuItem(FollowUpPolicy.afterTurnPhrase, glyph: ComposerParts.Glyph.queue,
                                                 keys: returnMode == .queue ? keys.sendSymbol : keys.alternateSymbol) {
            send(.queue)
        })
        if let steer = policy.steerPhrase {
            let item = ComposerParts.menuItem(steer, glyph: ComposerParts.Glyph.steer,
                                              keys: returnMode == .steer ? keys.sendSymbol : keys.alternateSymbol) {
                send(.steer)
            }
            item.isEnabled = canSteer
            menu.items.append(item)
        }
        return menu
    }
}

@MainActor
final class ComposerFollowUpButton {
    let button: Button
    private let count = TextBlock()

    init() {
        button = ComposerParts.iconButton(ComposerParts.Glyph.queue, name: L10n.string("Queue or steer"),
                                          foreground: WindowsTheme.secondaryText, fill: WindowsTheme.subtleFill,
                                          radius: ComposerParts.buttonSize / 2)
        let content = StackPanel()
        content.orientation = .horizontal
        content.spacing = 3
        content.horizontalAlignment = .center
        content.children.append(ComposerParts.glyph(ComposerParts.Glyph.queue, size: 12))
        count.fontSize = 10
        ConversationStyle.steadyDigits(count)
        count.foreground = WindowsTheme.secondaryText.brush
        count.verticalAlignment = .center
        count.visibility = .collapsed
        content.children.append(count)
        button.content = content
        button.minWidth = ComposerParts.buttonSize
        button.width = .nan
        button.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        button.visibility = .collapsed
    }

    func show(count waiting: Int) {
        count.text = waiting == 0 ? "" : "\(waiting)"
        count.visibility = waiting == 0 ? .collapsed : .visible
    }
}

@MainActor
final class ComposerEditBanner {
    let view = Grid()
    private var cancel = Button()
    private let taken = TextBlock()
    private var canCancel: Bool?
    private lazy var reading = LateSign { [weak self] _ in self?.draw() }

    init(onCancel: @escaping @MainActor () -> Void) {
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            view.columnDefinitions.append(column)
        }
        WindowsTheme.conversationColumn(view, top: 6)
        view.visibility = .collapsed
        let label = ConversationStyle.row([
            ConversationStyle.icon(ConversationStyle.Glyph.edit, size: 12),
            ConversationStyle.text(L10n.string("Editing message"), size: ConversationStyle.captionSize, selectable: false,
                                   wraps: false)
        ], spacing: 6)
        label.verticalAlignment = .center
        view.children.append(label)
        cancel = ConversationStyle.plainButton(
            ConversationStyle.text(L10n.string("Cancel edit"), size: ConversationStyle.captionSize, selectable: false,
                                   wraps: false),
            name: L10n.string("Cancel edit"), action: onCancel)
        taken.fontSize = ConversationStyle.captionSize
        taken.foreground = WindowsTheme.secondaryText.brush
        taken.verticalAlignment = .center
        for trailing in [cancel as FrameworkElement, taken] {
            try? Grid.setColumn(trailing, 1)
            view.children.append(trailing)
        }
    }

    func show(canCancel: Bool?, isReading: Bool = false) {
        self.canCancel = canCancel
        reading.show(isReading && canCancel == nil)
        draw()
    }

    private func draw() {
        view.visibility = canCancel == nil && !reading.isShown ? .collapsed : .visible
        cancel.visibility = canCancel == true ? .visible : .collapsed
        taken.text = L10n.string(canCancel == nil ? "Loading…" : "Conversation changed. Send the edited message to continue.")
        taken.visibility = canCancel == true ? .collapsed : .visible
    }
}
