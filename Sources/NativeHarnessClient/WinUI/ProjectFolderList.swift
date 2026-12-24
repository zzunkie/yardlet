import Foundation
import UWP
import WinUI

@MainActor
final class ProjectFolderList {
    struct Row {
        let folder: URL
        var isPrimary = false
        var canMakePrimary = false
        var canRemove = false
    }

    enum Change {
        case add
        case makePrimary(URL)
        case remove(URL)
    }

    static let width: Double = 460
    static let spacing: Double = 16
    private static let rowHeight: Double = 32
    private static let longestName: Double = 200

    let view = ConnectorSetupParts.column(spacing: 6)
    var onChange: @MainActor (Change) -> Void = { _ in }
    private let lines = StackPanel()

    init() {
        let title = SettingsGroup.text(L10n.string("Root folders"))
        title.verticalAlignment = .center
        view.children.append(ConnectorSetupParts.ending(title, [
            SettingsGroup.button(L10n.string("Add folder…")) { [weak self] in self?.onChange(.add) }
        ]))
        let card = Border()
        card.background = WindowsTheme.subtleFill.brush
        card.cornerRadius = ConversationStyle.corners(8)
        card.child = lines
        view.children.append(card)
        view.children.append(SettingsGroup.text(
            L10n.string("A task runs in the primary folder. The other folders are passed to the harness.")))
    }

    func show(_ rows: [Row]) {
        lines.children.clear()
        for (index, row) in rows.enumerated() { lines.children.append(line(row, isFirst: index == 0)) }
    }

    private func line(_ row: Row, isFirst: Bool) -> Grid {
        let folder = row.folder, line = Grid()
        SidebarStyle.least(Self.rowHeight, of: line)
        line.columnSpacing = 8
        line.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        line.borderBrush = WindowsTheme.separator.brush
        line.borderThickness = Thickness(left: 0, top: isFirst ? 0 : 1, right: 0, bottom: 0)
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        var controls: [FrameworkElement] = []
        if row.isPrimary { controls.append(Self.primaryMark()) }
        if row.canMakePrimary {
            controls.append(ConnectorSetupParts.wordButton(L10n.string("Make primary")) { [weak self] in
                self?.onChange(.makePrimary(folder))
            })
        }
        if row.canRemove {
            let remove = ComposerParts.iconButton("\u{ECC9}", name: L10n.string("Remove folder"),
                                                  foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            remove.width = 24
            remove.height = 24
            remove.click.addHandler { [weak self] _, _ in self?.onChange(.remove(folder)) }
            controls.append(remove)
        }
        let parts = [ComposerParts.glyph(ComposerParts.Glyph.folder, size: 12), Self.path(folder.nativePath),
                     ConnectorSetupParts.line(spacing: 4, controls)] as [FrameworkElement]
        for (column, part) in parts.enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        return line
    }

    private static func path(_ path: String) -> Grid {
        let parts = split(path)
        let start = ComposerParts.label(parts.start, size: 12, color: WindowsTheme.text, weight: 400)
        let name = ComposerParts.label(parts.name, size: 12, color: WindowsTheme.text, weight: 400)
        name.maxWidth = longestName
        try? AutomationProperties.setName(start, path)
        try? AutomationProperties.setAccessibilityView(name, .raw)
        let line = Grid()
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.children.append(start)
        try? Grid.setColumn(name, 1)
        line.children.append(name)
        try? ToolTipService.setToolTip(line, path)
        return line
    }

    nonisolated static func split(_ path: String) -> (start: String, name: String) {
        guard let cut = path.dropLast().lastIndex(where: { $0 == "\\" || $0 == "/" }), cut > path.startIndex
        else { return (path, "") }
        return (String(path[..<cut]), String(path[cut...]))
    }

    private static func primaryMark() -> Border {
        let mark = Border()
        mark.background = WindowsTheme.selectedFill.brush
        mark.cornerRadius = ConversationStyle.corners(9)
        mark.padding = Thickness(left: 7, top: 1, right: 7, bottom: 2)
        mark.child = ComposerParts.label(L10n.string("Primary folder"), size: 11, color: WindowsTheme.text)
        return mark
    }
}
