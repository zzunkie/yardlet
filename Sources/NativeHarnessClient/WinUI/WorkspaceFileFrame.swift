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
        } else {
            items += hostPlaces(of: path).map { ($0.title, $0.open) }
            if let file = RemoteFileReference.hostPath(path, in: state.resolvedWorkspace) {
                items.append((L10n.string("Copy path"), { ConversationStyle.copy(file) }))
            }
        }
        items.append((L10n.string("Copy relative path"), { ConversationStyle.copy(path) }))
        let menu = MenuFlyout()
        for (title, action) in items { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    func home(of path: String) -> FilePreviews.Home {
        guard localFile(path) == nil else { return .here(open: { [weak self] in self?.openInItsApp($0) }) }
        let state = state
        return .host(path: { RemoteFileReference.hostPath(path, in: state.resolvedWorkspace) ?? path }, places: hostPlaces(of: path))
    }

    func hostPlaces(of path: String) -> [FilePreviews.Place] {
        guard case let .remote(model, taskID) = source else { return [] }
        return HostFileOpening.places(of: path, runs: WindowsFileExplorer.runs).map { place in
            let open: @MainActor () -> Void = { [weak self] in
                model.files.opening.open(.init(taskID: taskID, path: path), in: place, doors: .thisPC, host: model.name) { words in
                    guard let self, self.shows(path) else { return model.commandError = words }
                    self.tellNotOpened(words)
                }
            }
            return (L10n.string(place == .itsApp ? "Open in its app" : "Show in File Explorer"), open)
        }
    }

    func isGone(_ error: String) -> Bool {
        guard case .remote = source else { return false }
        return error == WorkspaceFileError.notAFile.localizedDescription
    }

    func readingWords() -> String? {
        guard case let .remote(model, taskID) = source, let path = state.preferences.selectedPath,
              model.files.opening.fetching.contains(.init(taskID: taskID, path: path)) else { return nil }
        return L10n.format("Reading %@ from %@…", RemoteFileReference.rules(of: path).names(path).last ?? path, model.name)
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
        } ?? hostPlaces(of: path).map { ($0.title, $0.open) }
    }

    func noPreview(_ title: String, detail: String? = nil, of path: String?) -> UIElement {
        let empty = SidePanelParts.emptyState(title: title, detail: detail, glyph: ComposerParts.Glyph.file)
        guard let path, let buttons = elsewhere(path) else { return empty }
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

    private func elsewhere(_ path: String) -> StackPanel? {
        guard let file = localFile(path) else {
            let places = hostPlaces(of: path)
            return places.isEmpty ? nil : FilePreviews.buttons(places)
        }
        guard !DiskLook.isQuick(file) || FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        return FilePreviews.elsewhere(file, openPage: FilePreviews.isPDF(file) ? openPage : nil) { [weak self] in
            self?.openInItsApp($0)
        }
    }
}
