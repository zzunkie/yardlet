import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class BrowserTaskProfiles {
    enum Choice: Hashable, Sendable {
        case shared, temporary, named(UUID)
    }

    struct NamedProfile: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var name: String
        var passkeys: Bool
    }

    let root: URL
    nonisolated static let folderPrefix = "Task-"
    nonisolated static let namedFolderPrefix = "Profile-"
    private static let temporaryChoice = "temporary"
    static let nameLimit = 64
    nonisolated static let removingFolderName = "Removed task profiles"
    private nonisolated static let deleting = DispatchQueue(label: "Yardlet.browser.removed-profiles", qos: .utility)
    private static let savedFile = "TaskProfiles.json"
    var parentOf: @MainActor (UUID) -> UUID? = { _ in nil }

    private struct Saved: Codable {
        var aliases: [String: String] = [:]
        var own: [String: String]?
        var sharedChildren: Set<String>?
        var sorted: Bool?
        var following: Earlier?
        var named: [NamedProfile]?
        var chosen: [String: String]?
    }

    private struct Earlier: Codable {
        var own: [String: Set<String>]?
    }

    private var saved: Saved
    let cannotReadList: Bool

    init(root: URL, profileFolders: (URL) -> [String] = BrowserTaskProfiles.contents) {
        self.root = root
        let list = Result {
            try StateFile.read(root.appending(path: Self.savedFile)) { try JSONDecoder().decode(Saved.self, from: $0) }
        }
        let read = try? list.get()
        cannotReadList = if case .failure = list { true } else { false }
        saved = read ?? Saved(named: Self.recovered(from: profileFolders(root)))
        if saved.sorted == true, saved.own != nil {
            saved.own = nil
            save()
        }
    }

    nonisolated static func contents(of folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }

    private static func recovered(from folders: [String]) -> [NamedProfile]? {
        let ids = folders.sorted().compactMap { name in
            name.lowercased().hasPrefix(namedFolderPrefix.lowercased())
                ? UUID(uuidString: String(name.dropFirst(namedFolderPrefix.count))) : nil
        }
        guard !ids.isEmpty else { return nil }
        return ids.enumerated().map { index, id in
            NamedProfile(id: id, name: "\(L10n.string("Profile")) \(index + 1)", passkeys: true)
        }
    }

    func key(for session: UUID) -> String {
        saved.aliases[session.uuidString] ?? session.uuidString
    }

    func folder(for key: String) -> URL {
        root.appending(path: Self.folderPrefix + key, directoryHint: .isDirectory)
    }

    func folderExists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: key).path(percentEncoded: false))
    }

    private func isOwn(_ key: String) -> Bool {
        saved.own?[key] != nil || (saved.sorted != true && folderExists(key))
    }

    private static let taskless: Set<UUID> = [TaskWorkspaceStore.draftID, TaskWorkspaceStore.mailID]

    static func isTaskless(_ session: UUID) -> Bool { taskless.contains(session) }

    static var alwaysTemporary: Set<UUID> = []

    var namedProfiles: [NamedProfile] { saved.named ?? [] }

    func namedProfile(_ id: UUID) -> NamedProfile? {
        namedProfiles.first { $0.id == id }
    }

    func choice(for session: UUID) -> Choice {
        if Self.alwaysTemporary.contains(session) { return .temporary }
        guard !Self.taskless.contains(session) else { return .shared }
        if let chosen = saved.chosen?[session.uuidString] {
            if chosen == Self.temporaryChoice { return .temporary }
            if let id = UUID(uuidString: chosen), namedProfile(id) != nil { return .named(id) }
        }
        return .shared
    }

    func profile(for session: UUID) -> BrowserTabProfile? {
        switch choice(for: session) {
        case .shared:
            return nil
        case .temporary:
            return BrowserTabProfile(key: session.uuidString, kind: .ephemeral,
                                     publicWebOnly: Self.alwaysTemporary.contains(session) ? true : nil)
        case .named(let id):
            return BrowserTabProfile(key: id.uuidString, kind: .named, passkeys: namedProfile(id)?.passkeys == false ? false : nil)
        }
    }

    func opening(for session: UUID) -> BrowserTabProfile? {
        if Self.alwaysTemporary.contains(session) { return profile(for: session) }
        guard !Self.taskless.contains(session) else { return nil }
        let key = key(for: session)
        if saved.chosen?[session.uuidString] == nil, !(saved.sharedChildren?.contains(key) ?? false) {
            var visited: Set<UUID> = [session]
            var ancestor = parentOf(session)
            while let current = ancestor, !visited.contains(current) {
                let ancestorKey = self.key(for: current)
                if saved.sharedChildren?.contains(ancestorKey) == true, saved.chosen?[current.uuidString] == nil {
                    saved.sharedChildren = (saved.sharedChildren ?? []).union([key])
                    save()
                    break
                }
                if let inherited = saved.chosen?[current.uuidString] {
                    saved.chosen = (saved.chosen ?? [:]).merging([session.uuidString: inherited]) { $1 }
                    saved.sharedChildren = (saved.sharedChildren ?? []).union([key])
                    save()
                    break
                }
                visited.insert(current)
                ancestor = parentOf(current)
            }
        }
        return profile(for: session)
    }

    func effectiveChoice(for session: UUID) -> Choice {
        if Self.alwaysTemporary.contains(session) { return .temporary }
        guard !Self.taskless.contains(session) else { return .shared }
        if let chosen = saved.chosen?[session.uuidString] {
            if chosen == Self.temporaryChoice { return .temporary }
            if let id = UUID(uuidString: chosen), namedProfile(id) != nil { return .named(id) }
        }
        if saved.sharedChildren?.contains(key(for: session)) == true { return .shared }
        var visited: Set<UUID> = [session]
        var ancestor = parentOf(session)
        while let current = ancestor, !visited.contains(current) {
            let ancestorKey = key(for: current)
            if saved.sharedChildren?.contains(ancestorKey) == true, saved.chosen?[current.uuidString] == nil {
                return .shared
            }
            if let chosen = saved.chosen?[current.uuidString] {
                if chosen == Self.temporaryChoice { return .temporary }
                if let id = UUID(uuidString: chosen), namedProfile(id) != nil { return .named(id) }
            }
            visited.insert(current)
            ancestor = parentOf(current)
        }
        return .shared
    }

    @discardableResult
    func choose(_ choice: Choice, for session: UUID) -> Bool {
        guard !Self.taskless.contains(session), !Self.alwaysTemporary.contains(session) else { return false }
        let key = key(for: session)
        let current = self.choice(for: session)
        if choice == .shared, current == .shared {
            let alreadyMarked = saved.sharedChildren?.contains(key) == true
            if !alreadyMarked {
                saved.sharedChildren = (saved.sharedChildren ?? []).union([key])
                save()
                return true
            }
            return false
        }
        guard choice != current else { return false }
        switch choice {
        case .named(let id):
            guard namedProfile(id) != nil else { return false }
        case .shared, .temporary:
            break
        }
        saved.own?[key] = nil
        saved.sharedChildren = (saved.sharedChildren ?? []).union([key])
        switch choice {
        case .shared: saved.chosen?[session.uuidString] = nil
        case .temporary: saved.chosen = (saved.chosen ?? [:]).merging([session.uuidString: Self.temporaryChoice]) { $1 }
        case .named(let id): saved.chosen = (saved.chosen ?? [:]).merging([session.uuidString: id.uuidString]) { $1 }
        }
        save()
        return true
    }

    static func cleanName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }.prefix(nameLimit))
    }

    @discardableResult
    func addNamedProfile(name: String, passkeys: Bool = true) -> NamedProfile? {
        let name = Self.cleanName(name)
        guard !name.isEmpty else { return nil }
        let profile = NamedProfile(id: UUID(), name: name, passkeys: passkeys)
        saved.named = namedProfiles + [profile]
        save()
        return profile
    }

    func renameNamedProfile(_ id: UUID, to name: String) {
        let name = Self.cleanName(name)
        guard !name.isEmpty, let index = saved.named?.firstIndex(where: { $0.id == id }) else { return }
        saved.named?[index].name = name
        save()
    }

    func sessions(using id: UUID) -> [UUID] {
        (saved.chosen ?? [:]).filter { $0.value == id.uuidString }.keys.compactMap(UUID.init(uuidString:))
    }

    @discardableResult
    func removeNamedProfile(_ id: UUID) -> [UUID] {
        guard namedProfile(id) != nil else { return [] }
        let users = sessions(using: id)
        saved.named = namedProfiles.filter { $0.id != id }
        saved.chosen = saved.chosen?.filter { $0.value != id.uuidString }
        saved.sharedChildren = (saved.sharedChildren ?? []).union(users.map(key(for:)))
        save()
        return users
    }

    func forgetChoice(of session: UUID) {
        let sessionKey = key(for: session)
        let hadChosen = saved.chosen?.removeValue(forKey: session.uuidString) != nil
        let hadShared = saved.sharedChildren?.remove(sessionKey) != nil
        guard hadChosen || hadShared else { return }
        save()
    }

    func folderName(of profile: BrowserTabProfile?) -> String? {
        guard let profile else { return Self.defaultFolderName }
        switch profile.kind {
        case nil: return Self.folderPrefix + profile.key
        case .named: return Self.namedFolderPrefix + profile.key
        case .ephemeral: return nil
        }
    }

    func summary(for session: UUID) -> BrowserProfileSummary {
        switch choice(for: session) {
        case .shared: BrowserProfileSummary(kind: .shared)
        case .temporary: BrowserProfileSummary(kind: .ephemeral)
        case .named(let id): BrowserProfileSummary(kind: .named, name: namedProfile(id)?.name)
        }
    }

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
    func simulateLegacyOwnProfile(for session: UUID) {
        let key = key(for: session)
        if saved.own == nil { saved.own = [:] }
        saved.own?[key] = ""
        save()
    }

    func restoreEarlierProfiles(emptying: Set<String>) {
        let own = Set((saved.own ?? [:]).keys).subtracting(emptying)
        saved.following = Earlier(own: Dictionary(uniqueKeysWithValues: own.map { ($0, ["qa.test"]) }))
        saved.own = nil
        saved.sorted = nil
        save()
    }
#endif

    func folder(named name: String) -> URL {
        root.appending(path: name, directoryHint: .isDirectory)
    }

    func profileFolderExists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(named: name).path(percentEncoded: false))
    }

    nonisolated static func isProfileFolder(_ name: String) -> Bool {
        for prefix in [folderPrefix, namedFolderPrefix] where name.hasPrefix(prefix) {
            return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
        return false
    }

    @discardableResult
    func removeFolders(keeping tasks: Set<UUID>) -> [String] {
        let removed = removeFolders(unusedFolders(keeping: tasks))
        forgetMissingProfiles()
        return removed
    }

    func unusedFolders(keeping tasks: Set<UUID>) -> [String] {
        guard !cannotReadList else { return [] }
        let keys = Set(tasks.map(key(for:)))
        let kept = keys.filter(isOwn)
        func count() -> Int {
            saved.aliases.count + (saved.own?.count ?? 0) + (saved.sharedChildren?.count ?? 0) + (saved.chosen?.count ?? 0)
        }
        let before = count()
        saved.aliases = saved.aliases.filter { tasks.contains(UUID(uuidString: $0.key) ?? UUID()) }
        saved.own = saved.own?.filter { keys.contains($0.key) }
        saved.sharedChildren = saved.sharedChildren?.intersection(keys)
        saved.chosen = saved.chosen?.filter { tasks.contains(UUID(uuidString: $0.key) ?? UUID()) }
        if count() != before { save() }
        let seeds = Set((saved.own ?? [:]).filter { !$0.value.isEmpty && !folderExists($0.key) }.values)
        let named = Set(namedProfiles.map(\.id.uuidString))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.filter { name in
            guard Self.isProfileFolder(name) else { return false }
            if name.hasPrefix(Self.namedFolderPrefix) { return !named.contains(String(name.dropFirst(Self.namedFolderPrefix.count))) }
            let key = String(name.dropFirst(Self.folderPrefix.count))
            return !kept.contains(key) && !seeds.contains(key)
        }
    }

    @discardableResult
    func removeFolders(_ names: [String]) -> [String] {
        let removing = root.appending(path: Self.removingFolderName, directoryHint: .isDirectory)
        var removed: [String] = []
        for name in names where Self.isProfileFolder(name) {
            try? FileManager.default.createDirectory(at: removing, withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(at: folder(named: name), to: removing.appending(path: UUID().uuidString))) != nil {
                removed.append(name)
            }
        }
        deleteRemovedFolders()
        return removed
    }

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
            if (try? manager.contentsOfDirectory(atPath: path))?.isEmpty == true { try? manager.removeItem(atPath: path) }
        }
    }

    nonisolated static let rebuildableCaches = [
        "Cache", "Code Cache", "GPUCache", "GrShaderCache", "ShaderCache", "DawnWebGPUCache", "DawnGraphiteCache",
        "Shared Dictionary", "Service Worker"
    ]
    nonisolated static let defaultFolderName = "Default"

    struct CacheUse: Equatable, Sendable {
        var folder: String
        var lastUsed: Date
        var bytes: Int64
    }

    func profileFolderNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.filter { $0 == Self.defaultFolderName || Self.isProfileFolder($0) }.sorted()
    }

    nonisolated static let activityFolders = ["Network", "Local Storage/leveldb", "Session Storage"]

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

    private nonisolated static func newestChange(in folder: URL) -> Date? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let own = try? folder.resourceValues(forKeys: Set(keys)).contentModificationDate else { return nil }
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return items.compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }.reduce(own, max)
    }

    private nonisolated static func walk(_ url: URL) -> (bytes: Int64, newest: Date?) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return (0, nil) }
        var total: Int64 = 0
        var newest: Date?
        for case let item as URL in items {
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if let changed = values.contentModificationDate { newest = max(newest ?? changed, changed) }
            if values.isRegularFile == true { total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0) }
        }
        return (total, newest)
    }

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

    @discardableResult
    func pruneCaches(of folders: [String]) -> Int { Self.pruneCaches(of: folders, in: root) }

    @discardableResult
    nonisolated static func pruneCaches(of folders: [String], in root: URL) -> Int {
        let removing = root.appending(path: Self.removingFolderName, directoryHint: .isDirectory)
        var moved = 0
        for name in folders {
            let profile = root.appending(path: name, directoryHint: .isDirectory)
            for cache in rebuildableCaches {
                let folder = profile.appending(path: cache)
                guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { continue }
                try? FileManager.default.createDirectory(at: removing, withIntermediateDirectories: true)
                if (try? FileManager.default.moveItem(at: folder, to: removing.appending(path: UUID().uuidString))) != nil {
                    moved += 1
                }
            }
        }
        if moved > 0 { deleteRemovedFolders(in: removing) }
        return moved
    }

    private func forgetMissingProfiles() {
        let file = root.appending(path: "Local State")
        guard let data = try? Data(contentsOf: file),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var changed = false
        func missing(_ name: String) -> Bool {
            Self.isProfileFolder(name) && !FileManager.default.fileExists(atPath: root.appending(path: name).path(percentEncoded: false))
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
        try? KeptFile.replace(file, with: output)
    }

    private func save() {
        let saved = saved, file = root.appending(path: Self.savedFile)
        StateFileWriter.shared.write(file) { try StateFile.write(JSONEncoder().encode(saved), to: file) }
    }
}
