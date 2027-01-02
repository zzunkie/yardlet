import Foundation

@MainActor
final class TaskFileTabs {
    private struct Reader {
        let workspace: URL
        let state: WorkspaceFilesState
    }

    let explorer: WorkspaceFilesState
    private var readers: [String: Reader] = [:]
    private var closingPaths: Set<String> = []

    init(preferences: WorkspaceFilePreferences = .init(), provider: any WorkspaceFiles = LocalWorkspaceFiles(),
         isAutoSaveEnabled: (@MainActor () -> Bool)? = nil) {
        explorer = WorkspaceFilesState(preferences: preferences, provider: provider, isAutoSaveEnabled: isAutoSaveEnabled)
    }

    func hasReader(for tabPath: String, in workspace: URL) -> Bool { readers[tabPath]?.workspace == workspace }

    func reader(for tabPath: String, in workspace: URL) -> WorkspaceFilesState {
        if let cached = readers[tabPath], cached.workspace == workspace {
            closingPaths.remove(tabPath)
            return cached.state
        }
        let url = WorkspaceFileLocation.url(for: tabPath, in: workspace)
        return reader(for: tabPath, at: WorkspaceFilePlace(url, in: workspace), in: workspace)
    }

    func reader(for tabPath: String, at place: WorkspaceFilePlace, in workspace: URL) -> WorkspaceFilesState {
        if let cached = readers[tabPath], cached.workspace == workspace {
            closingPaths.remove(tabPath)
            return cached.state
        }
        closingPaths.remove(tabPath)
        let path = if case let .file(location, _) = place { location.relativePath } else { tabPath }
        var preferences = WorkspaceFilePreferences(selectedPath: path)
        let saved = explorer.preferences
        preferences.bookmarks[path] = saved.bookmarks[tabPath] ?? saved.bookmarks[path]
        if let draft = saved.drafts?[tabPath] ?? saved.drafts?[path] { preferences.drafts = [path: draft] }
        let state = WorkspaceFilesState(preferences: preferences, provider: explorer.provider,
                                        isAutoSaveEnabled: explorer.isAutoSaveEnabled)
        state.autoSaveDelay = explorer.autoSaveDelay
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
        let openPaths = Set(panels.trailingTabs.compactMap { TaskSurfaceNavigationProjection.filePath(inTab: $0) })
        closingPaths.subtract(openPaths)
        for (tabPath, entry) in readers where !openPaths.contains(tabPath) {
            let state = entry.state
            if state.hasSaves {
                closingPaths.insert(tabPath)
                Task { [weak self, weak state] in
                    guard let self, let state else { return }
                    await state.waitForSaves()
                    self.pruneReleasedReader(for: tabPath, matching: state)
                }
            } else if state.hasUnsavedDrafts, state.conflict == nil, state.isAutoSaveEnabled() {
                closingPaths.insert(tabPath)
                let workspace = entry.workspace
                Task { [weak self, weak state] in
                    guard let self, let state else { return }
                    await state.flushAutoSaveIfEnabled(in: workspace)
                    self.pruneReleasedReader(for: tabPath, matching: state)
                }
            } else {
                readers.removeValue(forKey: tabPath)
                closingPaths.remove(tabPath)
            }
        }
    }

    private func pruneReleasedReader(for tabPath: String, matching state: WorkspaceFilesState) {
        guard closingPaths.contains(tabPath), readers[tabPath]?.state === state, !state.hasSaves else { return }
        if state.conflict == nil {
            readers.removeValue(forKey: tabPath)
            closingPaths.remove(tabPath)
        }
    }

    var dirtyFilePaths: [String] {
        var found: [String] = []
        var seen = Set<String>()
        for (path, reader) in readers where reader.state.hasUnsavedDrafts || reader.state.conflict != nil || reader.state.hasSaves {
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
        await saveDirtyFiles(in: workspace, onlyWhenAutoSaveEnabled: true)
    }

    @discardableResult
    func saveAllDirty(in workspace: URL) async -> Bool {
        await saveDirtyFiles(in: workspace, onlyWhenAutoSaveEnabled: false)
    }

    private func saveDirtyFiles(in workspace: URL, onlyWhenAutoSaveEnabled: Bool) async -> Bool {
        var allClean = true
        let targetPaths = dirtyFilePaths
        for path in targetPaths {
            if let existing = readers[path]?.state {
                if onlyWhenAutoSaveEnabled {
                    await existing.flushAutoSaveIfEnabled(in: workspace)
                } else {
                    await existing.saveIfDirty(in: workspace)
                }
                if existing.hasUnsavedDrafts || existing.conflict != nil || existing.saveError != nil {
                    allClean = false
                }
            } else {
                if onlyWhenAutoSaveEnabled && !explorer.isAutoSaveEnabled() {
                    allClean = false
                    continue
                }
                let state = reader(for: path, in: workspace)
                if onlyWhenAutoSaveEnabled {
                    await state.flushAutoSaveIfEnabled(in: workspace)
                } else {
                    await state.saveIfDirty(in: workspace)
                }
                if state.hasUnsavedDrafts || state.conflict != nil || state.saveError != nil {
                    allClean = false
                } else {
                    readers.removeValue(forKey: path)
                    closingPaths.remove(path)
                }
            }
        }
        return allClean && dirtyFilePaths.isEmpty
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
