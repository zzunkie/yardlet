import UWP
import WinUI

@MainActor
final class DiffFileHead {
    let view = Border()
    private let picker: PanelPicker
    private let path = ConversationStyle.text("", size: ConversationStyle.calloutSize, semibold: true)
    private let summary = Border()
    private let preview = Button()
    private let previewFill = Border()
    private let previewMark = ConversationStyle.icon("\u{F000}", size: 13)
    private let tasks: FileTasksRow

    init(tasks: FileTasksRow, files: @escaping @MainActor () -> [PanelPicker.Choice],
         togglePreview: @escaping @MainActor () -> Void) {
        self.tasks = tasks
        picker = PanelPicker(L10n.string("Changed file"), showsPath: true, choices: files)
        picker.button.horizontalAlignment = .stretch
        path.maxLines = 2
        path.textTrimming = .characterEllipsis
        summary.verticalAlignment = .center
        summary.horizontalAlignment = .left
        let name = L10n.string("Rendered preview")
        ComposerParts.styleFlat(preview)
        previewMark.horizontalAlignment = .center
        previewFill.width = 26
        previewFill.height = 24
        previewFill.cornerRadius = ConversationStyle.corners(6)
        previewFill.child = previewMark
        preview.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        preview.verticalAlignment = .top
        preview.margin = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        preview.content = previewFill
        try? AutomationProperties.setName(preview, name)
        try? ToolTipService.setToolTip(preview, name)
        preview.click.addHandler { _, _ in togglePreview() }
        tasks.view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let file = Self.grid(), grid = Self.grid()
        file.columnSpacing = 8
        for part in [picker.button, path, summary] as [FrameworkElement] { file.children.append(part) }
        for part in [file, preview, tasks.view] as [FrameworkElement] { grid.children.append(part) }
        try? Grid.setColumn(preview, 1)
        try? Grid.setRow(tasks.view, 1)
        try? Grid.setColumnSpan(tasks.view, 2)
        view.background = SidebarStyle.clear
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.child = grid
        arrange(besideList: false)
    }

    private static func grid() -> Grid {
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto])
        for _ in 0..<2 {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
        }
        return grid
    }

    func arrange(besideList isBeside: Bool) {
        let edge: Double = isBeside ? 12 : 10
        view.padding = Thickness(left: edge, top: edge, right: edge, bottom: edge)
        picker.button.visibility = isBeside ? .collapsed : .visible
        path.visibility = isBeside ? .visible : .collapsed
        try? Grid.setColumnSpan(path, 2)
        try? Grid.setRow(summary, isBeside ? 1 : 0)
        try? Grid.setColumn(summary, isBeside ? 0 : 1)
        summary.margin = Thickness(left: 0, top: isBeside ? 4 : 0, right: 0, bottom: 0)
        tasks.view.margin = Thickness(left: 0, top: isBeside ? 4 : 10, right: 0, bottom: 0)
    }

    func show(_ file: DiffFile, of count: Int, rendered isRendered: Bool?) {
        picker.show(path: file.path, of: count)
        path.text = file.path
        try? ToolTipService.setToolTip(path, file.path)
        let status = ConversationStyle.text(file.headStatus, size: ConversationStyle.captionSize, tone: .secondary,
                                            selectable: false, wraps: false)
        status.verticalAlignment = .center
        let counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        counts.spacing = 5
        summary.child = ConversationStyle.row([status, counts], spacing: 5)
        preview.visibility = isRendered == nil ? .collapsed : .visible
        previewFill.background = (isRendered == true ? WindowsTheme.selectedFill : ConversationStyle.clear).brush
        previewMark.foreground = (isRendered == true ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        try? AutomationProperties.setItemStatus(preview, isRendered == true ? L10n.string("Selected") : "")
    }
}
