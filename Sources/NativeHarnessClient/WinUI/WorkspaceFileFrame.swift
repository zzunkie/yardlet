import Foundation
import UWP
import WinUI

extension WorkspaceFilesPane {
    func page(_ path: String) -> URL? {
        if case let .remote(model, _) = source {
            return model.offersPages ? RemoteFileReference.page(path, in: state.resolvedWorkspace) : nil
        }
        guard let file = localFile(path) else { return nil }
        return WorkspaceFileLocation.webPage(file, in: workspace) ?? (FilePreviews.isPDF(file) ? file : nil)
    }

    func fileMenu(_ path: String) -> MenuFlyout {
        var items: [(String, @MainActor () -> Void)] = []
        if let openPage, let page = page(path) {
            items.append((L10n.string("Open in the browser panel"), { openPage(page) }))
        }
        if let file = localFile(path) {
            if !WindowsFileExplorer.runs(file) {
                items.append((L10n.string("Open in its app"), { [weak self] in self?.openInItsApp(file) }))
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

    func home(of path: String) -> FilePreviews.Home {
        guard localFile(path) == nil else { return .here(open: { [weak self] in self?.openInItsApp($0) }) }
        let state = state
        return .host(path: { RemoteFileReference.hostPath(path, in: state.resolvedWorkspace) ?? path })
    }

    func fileFrame(_ body: UIElement, band: Grid? = nil) -> Grid {
        let grid = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            grid.rowDefinitions.append(row)
        }
        if let band { grid.children.append(band) }
        fileTasksPlace?.child = nil
        let tasks = Border()
        tasks.child = fileTasks.view
        fileTasksPlace = tasks
        try? Grid.setRow(tasks, 1)
        grid.children.append(tasks)
        let content = Border()
        content.child = body
        try? Grid.setRow(content, 2)
        grid.children.append(content)
        return grid
    }

    func places(of path: String) -> [PanelBand.Action] {
        localFile(path).map { file in
            FilePreviews.places(of: file) { [weak self] in self?.openInItsApp($0) }.map { ($0.title, $0.open) }
        } ?? []
    }

    func noPreview(_ title: String, detail: String? = nil, of path: String?) -> UIElement {
        let empty = SidePanelParts.emptyState(title: title, detail: detail, glyph: ComposerParts.Glyph.file)
        guard let file = path.flatMap(localFile),
              !DiskLook.isQuick(file) || FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return empty
        }
        let buttons = FilePreviews.elsewhere(file, openPage: FilePreviews.isPDF(file) ? openPage : nil) { [weak self] in
            self?.openInItsApp($0)
        }
        let place = Grid()
        empty.children.append(buttons)
        place.children.append(empty)
        place.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            let widths = (0..<buttons.children.size).map { Double(buttons.children.getAt($0)?.desiredSize.width ?? 0) }
            let room = min(empty.maxWidth, Double(change.newSize.width) - 60)
            let isOneRow = widths.reduce(Double(widths.count - 1) * buttons.spacing, +) <= room
            buttons.orientation = isOneRow ? .horizontal : .vertical
        }
        return place
    }
}
