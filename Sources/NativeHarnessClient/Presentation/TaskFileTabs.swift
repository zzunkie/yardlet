import Foundation

@MainActor
final class TaskFileTabs {
    private struct Reader {
        let workspace: URL
        let state: WorkspaceFilesState
    }

    let explorer: WorkspaceFilesState
    private var readers: [String: Reader] = [:]

    init(preferences: WorkspaceFilePreferences = .init()) {
        explorer = WorkspaceFilesState(preferences: preferences)
    }

    func reader(for tabPath: String, in workspace: URL) -> WorkspaceFilesState {
        if let cached = readers[tabPath], cached.workspace == workspace { return cached.state }
        let url = WorkspaceFileLocation.url(for: tabPath, in: workspace)
        let path = (try? WorkspaceFileLocation.opening(url, in: workspace))?.relativePath ?? tabPath
        var preferences = WorkspaceFilePreferences(selectedPath: path)
        let saved = explorer.preferences
        preferences.bookmarks[path] = saved.bookmarks[tabPath] ?? saved.bookmarks[path]
        if let draft = saved.drafts?[tabPath] ?? saved.drafts?[path] { preferences.drafts = [path: draft] }
        let state = WorkspaceFilesState(preferences: preferences)
        readers[tabPath] = Reader(workspace: workspace, state: state)
        state.onChange = { [weak self, weak state] in
            guard let self, let state, readers[tabPath]?.state === state else { return }
            var saved = explorer.preferences
            saved.bookmarks.removeValue(forKey: path)
            saved.bookmarks[tabPath] = state.preferences.bookmarks[path]
            var drafts = saved.drafts ?? [:]
            drafts.removeValue(forKey: path)
            drafts[tabPath] = state.preferences.drafts?[path]
            saved.drafts = drafts.isEmpty ? nil : drafts
            explorer.preferences = saved
        }
        return state
    }

    func releaseClosedReaders(in panels: TaskSurfaceNavigationProjection.PanelState) {
        let paths = Set(panels.trailingTabs.compactMap { TaskSurfaceNavigationProjection.filePath(inTab: $0) })
        readers = readers.filter { paths.contains($0.key) || $0.value.state.isSaving }
    }
}

extension TaskWorkspaceState {
    var openFilePaths: [String] {
        panels.trailingTabs.compactMap { TaskSurfaceNavigationProjection.filePath(inTab: $0) }
    }

    @discardableResult
    func openFileTab(_ url: URL, in workspace: URL) -> Bool {
        typealias Navigation = TaskSurfaceNavigationProjection
        guard WorkspaceFileLocation.folder(url, in: workspace) == nil,
              let location = try? WorkspaceFileLocation.opening(url, in: workspace) else { return false }
        let paths = openFilePaths
        let absolute = WorkspaceFileLocation.normalizedPath(of: WorkspaceFileLocation.url(for: location.relativePath, in: workspace))
        let path = paths.contains(location.relativePath) ? location.relativePath : absolute
        guard paths.contains(path) || paths.count < Navigation.maxTabsPerKind else { return false }
        let reader = fileTabs.reader(for: path, in: workspace)
        if location.line != nil || location.column != nil || reader.fileError != nil {
            reader.open(location, in: workspace)
        } else {
            reader.restore(in: workspace)
        }
        setPanels(Navigation.showing(Navigation.fileTabID(path), in: panels))
        keyboardFocus.move(to: .files)
        return true
    }
}
