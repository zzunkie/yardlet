#if os(Windows)
import Foundation
import YardletRemote

enum WindowsDataFolder {
    static func url() throws -> URL {
        let base = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = base.appending(path: YardletProduct.applicationSupportDirectoryName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

final class WindowsPreferences: UserDefaults {
    static let fileName = "preferences"
    static let copyName = "preferences-copy"
    static let writeDelay: TimeInterval = 1
    static let retryDelay: TimeInterval = 5
    private static let writes = DispatchQueue(label: "yardlet.preferences", qos: .utility)
    private let lock = NSLock()
    private let saving = NSLock()
    private let changing = NSRecursiveLock()
    private var willWrite = false
    private var known: [String: Any] = [:]
    private var removed: Set<String> = []
    private var unsaved: [String: (data: Data, turn: Int)] = [:]
    private var turn = 0
    private var copy: PreferencesCopy?
    private var isUnread = false

    static func live() -> UserDefaults {
        (try? WindowsDataFolder.url()).flatMap { open(in: $0, movingFrom: .standard) } ?? .standard
    }

    static func open(in folder: URL, movingFrom earlier: UserDefaults) -> UserDefaults? {
        let file = folder.appending(path: fileName)
        let plist = file.appendingPathExtension("plist")
        let isNew = !StateFile.exists(plist)
        let copy = PreferencesCopy(file: plist,
                                   copy: folder.appending(path: copyName).appendingPathExtension("plist"))
        let saved = try? copy.restore()
        if saved != nil { copy.keep() }
        guard let preferences = WindowsPreferences(suiteName: file.nativePath) else { return nil }
        preferences.copy = copy
        if let values = saved ?? copy.kept() {
            preferences.known = values
        } else {
            preferences.isUnread = true
            StateFile.reportUnreadable(plist)
        }
        if isNew {
            for (key, value) in earlier.dictionaryRepresentation() { preferences.set(value, forKey: key) }
        }
        return preferences
    }

    override func object(forKey defaultName: String) -> Any? {
        let (kept, isRemoved) = lock.withLock { (known[defaultName], removed.contains(defaultName)) }
        guard !isRemoved else { return nil }
        if let data = kept as? Data { return data }
        let value = super.object(forKey: defaultName)
        return value is Data ? kept ?? value : value ?? kept
    }

    override func dictionaryRepresentation() -> [String: Any] {
        let (known, removed) = lock.withLock { (known, removed) }
        return known.merging(super.dictionaryRepresentation()) { kept, current in kept is Data ? kept : current }
            .filter { !removed.contains($0.key) }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        guard let value else { return removeObject(forKey: defaultName) }
        if let data = value as? Data { return hold(data, forKey: defaultName) }
        changing.withLock {
            super.set(value, forKey: defaultName)
            remember(defaultName)
        }
        changed()
    }

    override func set(_ url: URL?, forKey defaultName: String) {
        guard let url else { return removeObject(forKey: defaultName) }
        super.set(url, forKey: defaultName)
        remember(defaultName)
        changed()
    }

    override func removeObject(forKey defaultName: String) {
        changing.withLock {
            lock.withLock {
                known[defaultName] = nil
                unsaved[defaultName] = nil
                removed.insert(defaultName)
            }
            super.removeObject(forKey: defaultName)
        }
        changed()
    }

    override func synchronize() -> Bool {
        saving.withLock {
            guard !isUnread, copy?.isReadable != false else { return false }
            passOnData()
            let isWritten = super.synchronize()
            let hadLeft = changing.withLock {
                let left = lock.withLock { removed }.filter { super.object(forKey: $0) != nil }
                for name in left { super.removeObject(forKey: name) }
                return !left.isEmpty
            }
            return hadLeft ? super.synchronize() : isWritten
        }
    }

    private func hold(_ data: Data, forKey defaultName: String) {
        lock.withLock {
            turn += 1
            unsaved[defaultName] = (data, turn)
            known[defaultName] = data
            removed.remove(defaultName)
        }
        changed()
    }

    private func passOnData() {
        for (name, value) in lock.withLock({ unsaved }) {
            super.set(value.data, forKey: name)
            changing.withLock {
                let later: Any? = lock.withLock {
                    guard let waiting = unsaved[name] else { return removed.contains(name) ? nil : known[name] }
                    if waiting.turn == value.turn { unsaved[name] = nil }
                    return nil
                }
                if let later { super.set(later, forKey: name) }
            }
        }
    }

    private func remember(_ defaultName: String) {
        let value = super.object(forKey: defaultName)
        lock.withLock {
            known[defaultName] = value
            unsaved[defaultName] = nil
            removed.remove(defaultName)
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
        if isUnread {
            if let copy { StateFile.report(copy.file, saved: false) }
            return
        }
        writeSoon()
    }

    private func writeSoon(after delay: TimeInterval = writeDelay) {
        let isFirst = lock.withLock {
            defer { willWrite = true }
            return !willWrite
        }
        guard isFirst else { return }
        nonisolated(unsafe) let preferences = self
        Self.writes.asyncAfter(deadline: .now() + delay) {
            preferences.lock.withLock { preferences.willWrite = false }
            if !preferences.writeNow() { preferences.writeSoon(after: Self.retryDelay) }
        }
    }

    @discardableResult
    func writeNow() -> Bool {
        guard !isUnread else { return false }
        let isWritten = (try? StateFile.patiently { () throws -> Void in
            let earlier = copy?.saved
            guard synchronize() || copy?.saved != earlier else { throw CocoaError(.fileWriteNoPermission) }
        }) != nil
        if let copy { StateFile.report(copy.file, saved: isWritten) }
        if isWritten { copy?.keep() }
        return isWritten
    }
}

struct PreferencesCopy {
    let file: URL
    let copy: URL

    var saved: Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.nativePath))?[.modificationDate] as? Date
    }

    func keep() {
        guard let saved = try? StateFile.data(file) else {
            if !StateFile.exists(file) { try? StateFile.remove(copy) }
            return
        }
        guard Self.isWhole(saved), saved != (try? StateFile.data(copy)) else { return }
        try? StateFile.write(saved, to: copy)
    }

    var isReadable: Bool {
        guard StateFile.exists(file) else { return true }
        guard let saved = try? Data(contentsOf: file) else { return false }
        return Self.isWhole(saved) || (try? restore()) != nil
    }

    func kept() -> [String: Any]? {
        (try? StateFile.data(copy)).flatMap(Self.values)
    }

    @discardableResult
    func restore() throws -> [String: Any] {
        guard let saved = try StateFile.data(file) else { return [:] }
        if let values = Self.values(saved) { return values }
        let isKept = saved.isEmpty || KeptFile.keepAside(file)
        guard let kept = try StateFile.data(copy), let values = Self.values(kept) else {
            guard isKept else { throw CocoaError(.fileReadCorruptFile) }
            if !saved.isEmpty { StateFile.reportUnreadable(file) }
            return [:]
        }
        try StateFile.write(kept, to: file)
        return values
    }

    private static func isWhole(_ data: Data) -> Bool { values(data) != nil }

    private static func values(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
#endif
