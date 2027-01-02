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

    func hasReader(for tabPath: String, in workspace: URL) -> Bool { readers[tabPath]?.workspace == workspace }

    func reader(for tabPath: String, in workspace: URL) -> WorkspaceFilesState {
        if let cached = readers[tabPath], cached.workspace == workspace { return cached.state }
        let url = WorkspaceFileLocation.url(for: tabPath, in: workspace)
        return reader(for: tabPath, at: WorkspaceFilePlace(url, in: workspace), in: workspace)
    }

    func reader(for tabPath: String, at place: WorkspaceFilePlace, in workspace: URL) -> WorkspaceFilesState {
        if let cached = readers[tabPath], cached.workspace == workspace { return cached.state }
        let path = if case let .file(location, _) = place { location.relativePath } else { tabPath }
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
        readers = readers.filter { paths.contains($0.key) || $0.value.state.hasSaves }
    }

    var dirtyFilePaths: [String] {
        var found: [String] = []
        var seen = Set<String>()
        for (path, reader) in readers where reader.state.isDirty || reader.state.conflict != nil {
            if seen.insert(path).inserted { found.append(path) }
        }
        if let drafts = explorer.preferences.drafts {
            for path in drafts.keys.sorted() where seen.insert(path).inserted {
                found.append(path)
            }
        }
        return found
    }

    func flushActiveTab(in workspace: URL, tabID: String?) {
        guard let tabPath = TaskSurfaceNavigationProjection.filePath(inTab: tabID),
              let reader = readers[tabPath]?.state else { return }
        Task { await reader.flushAutoSaveIfEnabled(in: workspace) }
    }

    @discardableResult
    func flushAutoSaveIfEnabled(in workspace: URL) async -> Bool {
        var allClean = true
        for reader in readers.values where reader.state.isDirty {
            await reader.state.flushAutoSaveIfEnabled(in: workspace)
            if reader.state.isDirty || reader.state.conflict != nil || reader.state.saveError != nil {
                allClean = false
            }
        }
        return allClean
    }

    @discardableResult
    func saveAllDirty(in workspace: URL) async -> Bool {
        var allClean = true
        for reader in readers.values where reader.state.isDirty {
            await reader.state.saveIfDirty(in: workspace)
            if reader.state.isDirty || reader.state.conflict != nil || reader.state.saveError != nil {
                allClean = false
            }
        }
        return allClean
    }
}

extension TaskWorkspaceState {
    var openFilePaths: [String] {
        panels.trailingTabs.compactMap { TaskSurfaceNavigationProjection.filePath(inTab: $0) }
    }

    @discardableResult
    func openFileTab(_ url: URL, in workspace: URL) -> Bool {
        openFileTab(WorkspaceFilePlace(url, in: workspace), in: workspace)
    }

    @discardableResult
    func openFileTab(_ place: WorkspaceFilePlace, in workspace: URL) -> Bool {
        typealias Navigation = TaskSurfaceNavigationProjection
        guard case let .file(location, absolute) = place else { return false }
        let paths = openFilePaths
        let path = paths.contains(location.relativePath) ? location.relativePath : absolute
        guard paths.contains(path) || paths.count < Navigation.maxTabsPerKind else { return false }
        let reader = fileTabs.reader(for: path, at: place, in: workspace)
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
