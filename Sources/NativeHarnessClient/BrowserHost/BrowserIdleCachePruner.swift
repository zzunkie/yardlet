import Foundation

/// Deletes idle browser profiles' rebuildable caches (`BrowserTaskProfiles.rebuildableCaches`,
/// docs/BROWSER_SESSION_ISOLATION.md, "Costs and limits") without touching a profile the host has open. Sizes are
/// read off the main thread, and the caches move only if the host neither started, ended nor opened a profile
/// meanwhile; otherwise the next look decides. One look runs at a time.
@MainActor
final class BrowserIdleCachePruner {
    struct HostState: Equatable {
        var running: Bool
        /// The running host's process, whose open files `foldersInUse` reads.
        var process: Int32?
        /// `BrowserHostClient.profileOpenings`.
        var openings: Int
    }

    let profiles: BrowserTaskProfiles
    let hostState: @MainActor () -> HostState
    /// While the host runs, the profile folders it has open as far as the app knows: the default profile, those a
    /// tab is open in and the folders their new profiles start from.
    let openFolders: @MainActor () -> Set<String>
    /// The folders of these, by name, that the running host's processes have a file open in.
    let foldersInUse: @Sendable ([String: URL], Int32) async -> Set<String>
    var now: @Sendable () -> Date = { Date() }
    private var looking: Task<Void, Never>?

    init(profiles: BrowserTaskProfiles, hostState: @escaping @MainActor () -> HostState,
         openFolders: @escaping @MainActor () -> Set<String>,
         foldersInUse: @escaping @Sendable ([String: URL], Int32) async -> Set<String>) {
        self.profiles = profiles
        self.hostState = hostState
        self.openFolders = openFolders
        self.foldersInUse = foldersInUse
    }

    /// Looks at the profiles' caches and deletes those of idle ones; while a look runs, that one. The task finishes
    /// when the caches are moved.
    @discardableResult
    func prune() -> Task<Void, Never>? {
        if let looking { return looking }
        let start = hostState()
        // A host that is ending still has its process object while the app hears of its end.
        let process = start.running ? start.process : nil
        guard !start.running || process != nil else { return nil }
        // An open profile's caches neither go nor count toward the budget.
        let open = start.running ? openFolders() : []
        let folders = profiles.profileFolderNames().filter { !open.contains($0) }
        guard !folders.isEmpty else { return nil }
        let root = profiles.root, now = now, foldersInUse = foldersInUse
        let task = Task { [weak self] in
            let chosen = await Task.detached(priority: .utility) {
                BrowserTaskProfiles.cachesToPrune(BrowserTaskProfiles.cacheUse(in: root, folders: folders), now: now())
            }.value
            var inUse: Set<String> = []
            if let process, !chosen.isEmpty {
                let candidates = Dictionary(uniqueKeysWithValues: chosen.map {
                    ($0, root.appending(path: $0, directoryHint: .isDirectory))
                })
                inUse = await foldersInUse(candidates, process)
            }
            guard let self else { return }
            self.looking = nil
            let state = self.hostState()
            guard !chosen.isEmpty, state.running == start.running, state.openings == start.openings,
                  !start.running || state.process == process else { return }
            if start.running { inUse.formUnion(self.openFolders()) }
            self.profiles.pruneCaches(of: chosen.filter { !inUse.contains($0) })
        }
        looking = task
        return task
    }
}
