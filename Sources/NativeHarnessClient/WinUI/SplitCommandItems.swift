import Foundation

@MainActor
struct SplitCommandItems {
    var canSplit: @MainActor (SplitDirection) -> Bool = { _ in false }
    var split: @MainActor (SplitDirection) -> Void = { _ in }
    var active: SplitGroup?
    var name = ""
    var isMaximized = false
    var close: @MainActor () -> Void = {}
    var toggleMaximized: @MainActor () -> Void = {}
    var moveFocus: @MainActor (PaneFocusDirection) -> Void = { _ in }
    var end: @MainActor () -> Void = {}
    var rename: @MainActor () -> Void = {}
    var togglePinned: @MainActor () -> Void = {}
    var archive: (@MainActor () -> Void)?

    var items: [CommandPaletteItem] {
        let split = split, close = close, toggleMaximized = toggleMaximized, moveFocus = moveFocus
        var items: [CommandPaletteItem] = []
        for direction in [SplitDirection.right, .down] where canSplit(direction) {
            items.append(CommandPaletteItem(
                id: "split-\(direction.rawValue)",
                title: L10n.string(direction == .right ? "Split pane right" : "Split pane down"),
                subtitle: L10n.string("Show another task beside the focused pane."),
                systemName: direction == .right ? "rectangle.righthalf.inset.filled" : "rectangle.bottomhalf.inset.filled",
                keys: (direction == .right ? WindowsShortcut.splitRight : .splitDown).keys, action: { split(direction) }))
        }
        guard let active else { return items }
        items.append(CommandPaletteItem(
            id: "close-pane", title: L10n.string("Close pane"),
            subtitle: L10n.string("Take the task out of the split view; it keeps its own row."),
            systemName: "rectangle.badge.xmark", keys: WindowsShortcut.closePane.keys, action: { close() }))
        items.append(CommandPaletteItem(
            id: "maximize-pane", title: SplitPaneFrame.maximizeTitle(isMaximized),
            subtitle: L10n.string("Show the focused pane alone for now; the split view keeps its panes."),
            systemName: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            keys: WindowsShortcut.maximizePane.keys, action: { toggleMaximized() }))
        for (direction, title, symbol, shortcut) in Self.focusMoves {
            items.append(CommandPaletteItem(
                id: "focus-pane-\(direction.rawValue)", title: L10n.string(title),
                subtitle: L10n.string("Move the pane focus inside this split view."),
                systemName: symbol, keys: shortcut.keys, action: { moveFocus(direction) }))
        }
        return items + splitItems(active)
    }

    private func splitItems(_ active: SplitGroup) -> [CommandPaletteItem] {
        let end = end, rename = rename, togglePinned = togglePinned
        var items = [
            CommandPaletteItem(id: "end-split", title: L10n.string("End split view"),
                               subtitle: L10n.string("Return each task to its own sidebar row."),
                               systemName: "rectangle.split.2x1", action: { end() }),
            CommandPaletteItem(id: "rename-split", title: L10n.string("Rename split view…"), subtitle: name,
                               systemName: "pencil", action: { rename() }),
            CommandPaletteItem(id: "pin-split", title: L10n.string(active.isPinned ? "Unpin split view" : "Pin split view"),
                               subtitle: name, systemName: active.isPinned ? "pin.slash" : "pin", action: { togglePinned() })
        ]
        if let archive {
            items.append(CommandPaletteItem(id: "archive-split", title: L10n.string("Archive tasks…"), subtitle: name,
                                            systemName: "archivebox", action: { archive() }))
        }
        return items
    }

    private static let focusMoves: [(PaneFocusDirection, String, String, WindowsShortcut)] = [
        (.left, "Focus pane left", "arrow.left", .focusLeft), (.right, "Focus pane right", "arrow.right", .focusRight),
        (.up, "Focus pane above", "arrow.up", .focusUp), (.down, "Focus pane below", "arrow.down", .focusDown)
    ]
}
