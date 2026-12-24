import Foundation
import UWP
import WinUI

extension WorkspaceFilesPane {
    private func page(_ path: String) -> URL? {
        guard let file = localFile(path) else { return nil }
        return WorkspaceFileLocation.webPage(file, in: workspace) ?? (FilePreviews.isPDF(file) ? file : nil)
    }

    func fileMenu(_ path: String) -> MenuFlyout {
        var items: [(String, @MainActor () -> Void)] = []
        if let file = localFile(path) {
            if let openPage, let page = page(path) {
                items.append((L10n.string("Open in the browser panel"), { openPage(page) }))
            }
            if !WindowsFileExplorer.runs(file) {
                items.append((L10n.string("Open in its app"), { WindowsFileExplorer.open(file) }))
            }
            items.append((L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }))
            items.append((L10n.string("Copy path"), { ConversationStyle.copy(ConversationLinkMenu.copiedPath(file)) }))
        } else if let file = RemoteFileReference.hostPath(path, in: state.resolvedWorkspace) {
            items.append((L10n.string("Copy path"), { ConversationStyle.copy(file) }))
        }
        items.append((L10n.string("Copy relative path"), { ConversationStyle.copy(path) }))
        let menu = MenuFlyout()
        for (title, action) in items { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    func fileFrame(path: String, notice: String?, offersElsewhere: Bool = false, body: UIElement) -> Grid {
        let grid = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            grid.rowDefinitions.append(row)
        }
        grid.children.append(header(path))
        if let notice {
            let line = noticeRow(notice, file: offersElsewhere ? localFile(path) : nil)
            try? Grid.setRow(line, 1)
            grid.children.append(line)
        }
        fileTasksPlace?.child = nil
        let tasks = Border()
        tasks.child = fileTasks.view
        fileTasksPlace = tasks
        try? Grid.setRow(tasks, 2)
        grid.children.append(tasks)
        let content = Border()
        content.child = body
        try? Grid.setRow(content, 3)
        grid.children.append(content)
        return grid
    }

    private func header(_ path: String) -> Grid {
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        header.columnSpacing = 4
        header.margin = Thickness(left: 6, top: 0, right: 10, bottom: 4)
        let list: Button
        if case let .file(_, _, _, show) = source {
            list = SidePanelParts.headerButton("\u{E8B7}", "Files")
            list.click.addHandler { _, _ in show() }
        } else {
            list = SidePanelParts.headerButton(ConversationStyle.Glyph.chevronLeft, "Back")
            list.click.addHandler { [weak self] _, _ in self?.state.showPicker() }
        }
        header.children.append(list)
        let name = SidePanelParts.path(path)
        try? Grid.setColumn(name, 1)
        SidePanelParts.offerMenu(on: name) { [weak self] in self?.fileMenu(path) }
        header.children.append(name)
        if let document = state.document, document.path == path, state.previewKind != nil {
            let views: [(WorkspaceFileView, String)] = [(.preview, L10n.string("Preview")),
                                                        (.source, L10n.string("File source", fallback: "Source"))]
            let choice = ConversationStyle.row(views.map { view, title in
                SidePanelParts.segment(title, isOn: state.fileView == view) { [weak self] in self?.state.selectFileView(view) }
            }, spacing: 2)
            try? Grid.setColumn(choice, 2)
            header.children.append(choice)
        }
        if let openPage, let page = page(path) {
            let show = ComposerParts.iconButton("\u{E774}", name: L10n.string("Open in the browser panel"), size: 12,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            show.click.addHandler { _, _ in openPage(page) }
            try? Grid.setColumn(show, 3)
            header.children.append(show)
        }
        return header
    }

    private func noticeRow(_ notice: String, file: URL?) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        line.margin = Thickness(left: 12, top: 0, right: 12, bottom: 6)
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        let words = SidePanelParts.notice(notice)
        words.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        words.verticalAlignment = .center
        line.children.append(words)
        guard let file else { return line }
        let buttons = ConversationStyle.row(FilePreviews.places(of: file).map { title, open in
            let label = ConversationStyle.text(title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
            label.foreground = WindowsTheme.accentText.brush
            return ConversationStyle.plainButton(label, name: title, action: open)
        }, spacing: 10)
        buttons.verticalAlignment = .center
        try? Grid.setColumn(buttons, 1)
        line.children.append(buttons)
        return line
    }
}
