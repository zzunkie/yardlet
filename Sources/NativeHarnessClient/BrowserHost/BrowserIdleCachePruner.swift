import Foundation

@MainActor
final class BrowserIdleCachePruner {
    struct HostState: Equatable {
        var running: Bool
        var process: Int32?
        var openings: Int
    }

    let profiles: BrowserTaskProfiles
    let hostState: @MainActor () -> HostState
    let openFolders: @MainActor () -> Set<String>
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

    @discardableResult
    func prune() -> Task<Void, Never>? {
        if let looking { return looking }
        let start = hostState()
        let process = start.running ? start.process : nil
        guard !start.running || process != nil else { return nil }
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
