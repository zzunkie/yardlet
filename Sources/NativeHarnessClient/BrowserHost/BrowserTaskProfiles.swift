import Foundation

/// Which browser profile each task's tabs use (docs/BROWSER_SESSION_ISOLATION.md). With "Keep cookies" per task, the
/// default, tasks share the default profile, as the Codex app's threads share one browser: the person's sign-ins reach
/// every task as they are made, and a site that keeps several accounts in one set of cookies (Google) keeps them all.
/// A task takes a profile of its own (`<root cache>/Task-<key>`; Chromium opens a profile on disk only in a direct
/// child of its root cache) just before its agent signs in to a site itself or runs a page script where it may (a page
/// with a password or one-time code field), starting as a copy of the default profile's cookies, so its sign-in changes
/// no other task's. A child task of such a task starts with a copy of its parent's. The vault's sign-ins stay shared.
/// With shared storage every tab uses the default profile.
@MainActor
final class BrowserTaskProfiles {
    /// Settings › General "Keep cookies", as the Claude app's (`launchPreviewStorage`: per session or shared).
    enum Storage: String, CaseIterable, Identifiable, Sendable {
        case perTask
        case shared

        var id: Self { self }

        var title: String {
            switch self {
            case .perTask: L10n.string("Per task")
            case .shared: L10n.string("Shared by all tasks")
            }
        }
    }

    static let storageKey = "YardletBrowserCookieStorage"

    /// The browser's root cache, where Chromium keeps the default profile and its own folders too.
    let root: URL
    /// A task profile's folder name is this and its key (the host's `TaskProfiles` names it the same).
    nonisolated static let folderPrefix = "Task-"
    /// The folder in the root cache that removed profiles go to, to be deleted off the main thread (`removeFolders`).
    nonisolated static let removingFolderName = "Removed task profiles"
    private nonisolated static let deleting = DispatchQueue(label: "Yardlet.browser.removed-profiles", qos: .utility)
    private static let savedFile = "TaskProfiles.json"
    private let defaults: UserDefaults
    /// The task a task was started from (`create_task`): a child of a task with a profile of its own starts from it.
    var parentOf: @MainActor (UUID) -> UUID? = { _ in nil }

    /// Saved in the root cache.
    private struct Saved: Codable {
        /// Tasks whose profile has another key than their ID: they took over the new-task screen's tabs before tasks
        /// shared the default profile, or their ID's folder was in use when they took a profile of their own.
        var aliases: [String: String] = [:]
        /// The profiles of their own, by key, each with the key of the profile a new folder starts from (a parent
        /// task's), empty for the default profile.
        var own: [String: String]?
        /// Child tasks whose first tab opened in the default profile, where they stay, though their parent takes a
        /// profile of its own later.
        var sharedChildren: Set<String>?
        /// Whether the task profiles from before tasks shared the default profile were sorted (`shareEarlierProfiles`).
        var sorted: Bool?
        /// Before tasks shared the default profile: the sites each profile had signed in to itself.
        var following: Earlier?
    }

    private struct Earlier: Codable {
        var own: [String: Set<String>]?
    }

    private var saved: Saved

    init(root: URL, defaults: UserDefaults = .yardlet) {
        self.root = root
        self.defaults = defaults
        StateFileWriter.shared.flush()
        saved = (try? Data(contentsOf: root.appending(path: Self.savedFile)))
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    var storage: Storage {
        get { defaults.string(forKey: Self.storageKey).flatMap(Storage.init(rawValue:)) ?? .perTask }
        set { defaults.set(newValue.rawValue, forKey: Self.storageKey) }
    }

    /// The folder key of a task's profile.
    func key(for session: UUID) -> String {
        saved.aliases[session.uuidString] ?? session.uuidString
    }

    func folder(for key: String) -> URL {
        root.appending(path: Self.folderPrefix + key, directoryHint: .isDirectory)
    }

    func folderExists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: key).path(percentEncoded: false))
    }

    /// Whether the profile with this key is one of its own. Until the earlier profiles are sorted, a task keeps the
    /// folder it has.
    private func isOwn(_ key: String) -> Bool {
        saved.own?[key] != nil || (saved.sorted != true && folderExists(key))
    }

    /// The panels that are no task's and keep the default profile: the new-task screen's, whose tabs the task it starts
    /// takes over, and the mailbox's, which opens mail's links with the person's own sign-ins (docs/MAILBOX.md, "Links").
    private static let taskless: Set<UUID> = [TaskWorkspaceStore.draftID, TaskWorkspaceStore.mailID]

    /// Whether the task's tabs use a profile of their own.
    func hasOwnProfile(_ session: UUID) -> Bool {
        !Self.taskless.contains(session) && isOwn(key(for: session))
    }

    /// The profile a task's tabs use; nil for the default profile.
    func profile(for session: UUID) -> BrowserTabProfile? {
        guard storage == .perTask, hasOwnProfile(session) else { return nil }
        let key = key(for: session)
        // A new folder starts from its parent's, while that is there.
        let seed = saved.own?[key].flatMap { $0.isEmpty || folderExists(key) || !folderExists($0) ? nil : $0 }
        return BrowserTabProfile(key: key, seedFrom: seed)
    }

    /// What a tab of the task opens in: a child task's first tab decides whether it takes a copy of its parent's
    /// profile of its own (when its parent has one then) or stays in the default profile.
    func opening(for session: UUID) -> BrowserTabProfile? {
        guard storage == .perTask, !Self.taskless.contains(session) else { return nil }
        let key = key(for: session)
        if !isOwn(key), !(saved.sharedChildren?.contains(key) ?? false), let parent = parentOf(session) {
            let parentKey = self.key(for: parent)
            if isOwn(parentKey) {
                saved.own = (saved.own ?? [:]).merging([key: parentKey]) { $1 }
            } else {
                saved.sharedChildren = (saved.sharedChildren ?? []).union([key])
            }
            save()
        }
        return profile(for: session)
    }

    /// The task's agent is about to sign in to a site itself (a fill from the password manager, typing into a password
    /// or one-time code field) or to run a page script on a page with such a field: the task takes a profile of its own,
    /// which starts as a copy of the default profile's cookies, so that sign-in changes no other task's. False when the
    /// task has one already, or every task shares the default profile (the setting).
    func takeOwnProfile(for session: UUID) -> Bool {
        guard storage == .perTask, !Self.taskless.contains(session) else { return false }
        var key = key(for: session)
        guard !isOwn(key) else { return false }
        // A folder left from before tasks shared the default profile, not yet removed, is no copy of it.
        if folderExists(key) {
            key = UUID().uuidString
            saved.aliases[session.uuidString] = key
        }
        saved.own = (saved.own ?? [:]).merging([key: ""]) { $1 }
        save()
        return true
    }

    /// Sorts the task profiles from before tasks shared the default profile, once, before the browser host first
    /// starts. A profile that had signed in to a site itself (`following.own`) stays its task's; every other one holds
    /// copies of the person's sign-ins, so its task moves to the default profile, which first takes the sites such a
    /// profile has cookies of and it has none of (`fill`: the keys to empty, answering the keys whose sites it could
    /// not take, which stay their tasks' own, or nil to try again at the next start). Their folders go to `setAside`
    /// (a folder in the Trash), so the person can take one back; a folder that does not move is tried again at the
    /// next start. Nil when nothing was sorted.
    @discardableResult
    func shareEarlierProfiles(setAside: URL, fill: ([String]) -> Set<String>?) -> (kept: Int, moved: Int)? {
        guard saved.sorted != true else { return nil }
        let earlierOwn = Set((saved.following?.own ?? [:]).filter { !$0.value.isEmpty }.keys)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        let keys = names.filter { $0.hasPrefix(Self.folderPrefix) }.map { String($0.dropFirst(Self.folderPrefix.count)) }
            .filter { UUID(uuidString: $0) != nil }
        let emptied = keys.filter { !earlierOwn.contains($0) && saved.own?[$0] == nil }.sorted()
        guard let unreadable = emptied.isEmpty ? [] : fill(emptied) else { return nil }
        let moving = emptied.filter { !unreadable.contains($0) }
        if !moving.isEmpty {
            try? FileManager.default.createDirectory(at: setAside, withIntermediateDirectories: true)
            // A move within the home is one rename, however much the profile holds.
            let unmoved = moving.filter { key in
                (try? FileManager.default.moveItem(at: folder(for: key), to: setAside.appending(path: Self.folderPrefix + key))) == nil
            }
            guard unmoved.isEmpty else { return nil }
        }
        var own = saved.own ?? [:]
        for key in earlierOwn.union(unreadable) where folderExists(key) { own[key] = own[key] ?? "" }
        saved.own = own
        saved.following = nil
        saved.sorted = true
        save()
        return (keys.count - moving.count, moving.count)
    }

#if DEBUG
    /// QA: the state before tasks shared the default profile, with the profiles of their own now as earlier profiles
    /// that had signed in to a site themselves, except `emptying`, which held copies of the person's sign-ins only.
    func restoreEarlierProfiles(emptying: Set<String>) {
        let own = Set((saved.own ?? [:]).keys).subtracting(emptying)
        saved.following = Earlier(own: Dictionary(uniqueKeysWithValues: own.map { ($0, ["qa.test"]) }))
        saved.own = nil
        saved.sorted = nil
        save()
    }
#endif

    /// Removes the profile folders no kept task uses (archived and deleted tasks, a task that uses the default
    /// profile), and Chromium's records of them in `Local State`. Only while the host is not running, which holds
    /// the folders and `Local State` open; while it runs, `unusedFolders` and `removeFolders(_:)` remove those it has
    /// let go of.
    @discardableResult
    func removeFolders(keeping tasks: Set<UUID>) -> [String] {
        let removed = removeFolders(unusedFolders(keeping: tasks))
        forgetMissingProfiles()
        return removed
    }

    /// The keys of the profile folders no kept task uses, once the profiles of tasks not kept are forgotten. The
    /// default profile and Chromium's own folders are none of them, nor the folder a kept task's new profile is about
    /// to start from (its parent's, `profile(for:)`), which the host opens as that task's first tab opens.
    func unusedFolders(keeping tasks: Set<UUID>) -> [String] {
        let keys = Set(tasks.map(key(for:)))
        let kept = keys.filter(isOwn)
        let before = saved.aliases.count + (saved.own?.count ?? 0) + (saved.sharedChildren?.count ?? 0)
        saved.aliases = saved.aliases.filter { tasks.contains(UUID(uuidString: $0.key) ?? UUID()) }
        saved.own = saved.own?.filter { keys.contains($0.key) }
        saved.sharedChildren = saved.sharedChildren?.intersection(keys)
        if saved.aliases.count + (saved.own?.count ?? 0) + (saved.sharedChildren?.count ?? 0) != before { save() }
        let seeds = Set((saved.own ?? [:]).filter { !$0.value.isEmpty && !folderExists($0.key) }.values)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.compactMap { name in
            guard name.hasPrefix(Self.folderPrefix) else { return nil }
            let key = String(name.dropFirst(Self.folderPrefix.count))
            return UUID(uuidString: key) != nil && !kept.contains(key) && !seeds.contains(key) ? key : nil
        }
    }

    /// Moves the folders of these profiles out of the profiles at once and deletes them off the main thread, as the
    /// rest of what was removed: deleting a profile with a large cache took seconds, and the host ends, which removes
    /// them, as the app quits. Returns the keys of the folders moved.
    @discardableResult
    func removeFolders(_ keys: [String]) -> [String] {
        let removing = root.appending(path: Self.removingFolderName, directoryHint: .isDirectory)
        var removed: [String] = []
        for key in keys {
            try? FileManager.default.createDirectory(at: removing, withIntermediateDirectories: true)
            // A move within the root cache is one rename, however much the profile holds.
            if (try? FileManager.default.moveItem(at: folder(for: key), to: removing.appending(path: UUID().uuidString))) != nil {
                removed.append(key)
            }
        }
        deleteRemovedFolders()
        return removed
    }

    /// Deletes what was removed, off the main thread: also what a quit cut short, which the app does at launch. The
    /// host never opens these folders.
    func deleteRemovedFolders() {
        Self.deleteRemovedFolders(in: root.appending(path: Self.removingFolderName, directoryHint: .isDirectory))
    }

    private nonisolated static func deleteRemovedFolders(in removing: URL) {
        deleting.async {
            let manager = FileManager.default
            let path = removing.path(percentEncoded: false)
            for name in (try? manager.contentsOfDirectory(atPath: path)) ?? [] {
                try? manager.removeItem(at: removing.appending(path: name))
            }
            // A folder moved in meanwhile waits for its own deletion, which comes next.
            if (try? manager.contentsOfDirectory(atPath: path))?.isEmpty == true { try? manager.removeItem(atPath: path) }
        }
    }

    // MARK: Idle profiles' caches

    /// The folders in a profile that Chromium rebuilds as sites are visited again (docs/BROWSER_SESSION_ISOLATION.md,
    /// "Costs and limits"): its HTTP, code, GPU shader and compression dictionary caches, and its service workers with
    /// their scripts and Cache Storage, which go together so no registration is left without its script. Cookies,
    /// history, localStorage, IndexedDB, session storage, saved passwords and preferences are none of them.
    nonisolated static let rebuildableCaches = [
        "Cache", "Code Cache", "GPUCache", "GrShaderCache", "ShaderCache", "DawnWebGPUCache", "DawnGraphiteCache",
        "Shared Dictionary", "Service Worker"
    ]
    /// The default profile's folder name in the root cache.
    nonisolated static let defaultFolderName = "Default"

    /// A profile's rebuildable caches: its folder's name in the root cache, when it was last used (the newest change of
    /// what its folder holds), and the bytes its caches take on disk.
    struct CacheUse: Equatable, Sendable {
        var folder: String
        var lastUsed: Date
        var bytes: Int64
    }

    /// The names of the default profile's and the task profiles' folders.
    func profileFolderNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.filter {
            $0 == Self.defaultFolderName
                || ($0.hasPrefix(Self.folderPrefix) && UUID(uuidString: String($0.dropFirst(Self.folderPrefix.count))) != nil)
        }.sorted()
    }

    /// Folders in a profile whose files Chromium changes as its pages run, without changing what is directly in the
    /// profile's folder: the cookies, and localStorage and session storage's logs.
    nonisolated static let activityFolders = ["Network", "Local Storage/leveldb", "Session Storage"]

    /// What each of these profile folders' caches take, read from the disk: off the main thread, since a cache holds
    /// thousands of files.
    nonisolated static func cacheUse(in root: URL, folders: [String]) -> [CacheUse] {
        folders.compactMap { name in
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard var lastUsed = newestChange(in: folder) else { return nil }
            for activity in activityFolders {
                if let changed = newestChange(in: folder.appending(path: activity)) { lastUsed = max(lastUsed, changed) }
            }
            var bytes: Int64 = 0
            for cache in rebuildableCaches {
                let (size, changed) = walk(folder.appending(path: cache))
                bytes += size
                if let changed { lastUsed = max(lastUsed, changed) }
            }
            return CacheUse(folder: name, lastUsed: lastUsed, bytes: bytes)
        }
    }

    /// The newest change of a folder or of what is directly in it: Chromium writes a profile's preferences, network
    /// state and logs directly in its folder whenever the profile is open.
    private nonisolated static func newestChange(in folder: URL) -> Date? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let own = try? folder.resourceValues(forKeys: Set(keys)).contentModificationDate else { return nil }
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return items.compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }.reduce(own, max)
    }

    /// The bytes the files under `url` take on disk, and the newest change among them.
    private nonisolated static func walk(_ url: URL) -> (bytes: Int64, newest: Date?) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey, .contentModificationDateKey]
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return (0, nil) }
        var total: Int64 = 0
        var newest: Date?
        for case let item as URL in items {
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if let changed = values.contentModificationDate { newest = max(newest ?? changed, changed) }
            if values.isRegularFile == true { total += Int64(values.totalFileAllocatedSize ?? 0) }
        }
        return (total, newest)
    }

    /// Which profiles' caches go: every one unused for `idleAfter`, and then, while all caches together take more than
    /// `budget`, the least recently used of those unused for `budgetIdleAfter`. A profile used more recently keeps its
    /// caches whatever they take.
    nonisolated static func cachesToPrune(_ uses: [CacheUse], now: Date, idleAfter: TimeInterval = 7 * 86_400,
                                          budget: Int64 = 2 << 30, budgetIdleAfter: TimeInterval = 86_400) -> [String] {
        let holding = uses.filter { $0.bytes > 0 }
        var chosen = holding.filter { now.timeIntervalSince($0.lastUsed) >= idleAfter }
        var left = holding.reduce(Int64(0)) { $0 + $1.bytes } - chosen.reduce(Int64(0)) { $0 + $1.bytes }
        let names = Set(chosen.map(\.folder))
        let older = holding.filter { !names.contains($0.folder) && now.timeIntervalSince($0.lastUsed) >= budgetIdleAfter }
            .sorted { $0.lastUsed < $1.lastUsed }
        for use in older where left > budget {
            chosen.append(use)
            left -= use.bytes
        }
        return chosen.map(\.folder).sorted()
    }

    /// Moves these profile folders' rebuildable caches out at once and deletes them off the main thread, as removed
    /// profiles are (`removeFolders`); only for profiles the host does not have open. Returns how many cache folders
    /// went.
    @discardableResult
    func pruneCaches(of folders: [String]) -> Int {
        let removing = root.appending(path: Self.removingFolderName, directoryHint: .isDirectory)
        var moved = 0
        for name in folders {
            let profile = root.appending(path: name, directoryHint: .isDirectory)
            for cache in Self.rebuildableCaches {
                let folder = profile.appending(path: cache)
                guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { continue }
                try? FileManager.default.createDirectory(at: removing, withIntermediateDirectories: true)
                if (try? FileManager.default.moveItem(at: folder, to: removing.appending(path: UUID().uuidString))) != nil {
                    moved += 1
                }
            }
        }
        if moved > 0 { deleteRemovedFolders() }
        return moved
    }

    /// Chromium lists every profile it opened in the root cache's `Local State` (`profile.info_cache`,
    /// `profile.profiles_order`, `variations_google_groups`) and keeps a profile there after its folder is
    /// gone; task profiles without a folder leave it too, so removed tasks leave nothing behind.
    private func forgetMissingProfiles() {
        let file = root.appending(path: "Local State")
        guard let data = try? Data(contentsOf: file),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var changed = false
        func missing(_ name: String) -> Bool {
            guard name.hasPrefix(Self.folderPrefix), UUID(uuidString: String(name.dropFirst(Self.folderPrefix.count))) != nil
            else { return false }
            return !FileManager.default.fileExists(atPath: root.appending(path: name).path(percentEncoded: false))
        }
        func prune(_ value: Any) -> Any {
            if let dictionary = value as? [String: Any] {
                let kept = dictionary.filter { !missing($0.key) }
                if kept.count != dictionary.count { changed = true }
                return kept.mapValues(prune)
            }
            if let array = value as? [Any] {
                let kept = array.filter { !(($0 as? String).map(missing) ?? false) }
                if kept.count != array.count { changed = true }
                return kept.map(prune)
            }
            return value
        }
        let pruned = prune(state)
        guard changed, let output = try? JSONSerialization.data(withJSONObject: pruned) else { return }
        try? output.write(to: file, options: .atomic)
    }

    /// Encoded and written on `StateFileWriter`'s queue: a child task's first tab saves, and an agent opens tabs
    /// while the main thread must not wait for the disk.
    private func save() {
        let saved = saved, file = root.appending(path: Self.savedFile)
        StateFileWriter.shared.write(file) { try StateFile.write(JSONEncoder().encode(saved), to: file) }
    }
}
