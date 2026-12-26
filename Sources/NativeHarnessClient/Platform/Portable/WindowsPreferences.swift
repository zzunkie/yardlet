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
    private var willWrite = false
    private var copy: PreferencesCopy?

    static func live() -> UserDefaults {
        (try? WindowsDataFolder.url()).flatMap { open(in: $0, movingFrom: .standard) } ?? .standard
    }

    static func open(in folder: URL, movingFrom earlier: UserDefaults) -> UserDefaults? {
        let file = folder.appending(path: fileName)
        let plist = file.appendingPathExtension("plist")
        let isNew = !StateFile.exists(plist)
        let copy = PreferencesCopy(file: plist,
                                   copy: folder.appending(path: copyName).appendingPathExtension("plist"))
        copy.restore()
        copy.keep()
        guard let preferences = WindowsPreferences(suiteName: file.nativePath) else { return nil }
        preferences.copy = copy
        if isNew {
            for (key, value) in earlier.dictionaryRepresentation() { preferences.set(value, forKey: key) }
        }
        return preferences
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        guard let value else { return removeObject(forKey: defaultName) }
        super.set(value, forKey: defaultName)
        changed()
    }

    override func set(_ url: URL?, forKey defaultName: String) {
        guard let url else { return removeObject(forKey: defaultName) }
        super.set(url, forKey: defaultName)
        changed()
    }

    override func removeObject(forKey defaultName: String) {
        super.removeObject(forKey: defaultName)
        if object(forKey: defaultName) != nil { _ = synchronize() }
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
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
        let isWritten = (try? StateFile.patiently { () throws -> Void in
            let earlier = copy?.saved
            guard synchronize() || copy?.saved != earlier else { throw CocoaError(.fileWriteNoPermission) }
        }) != nil
        copy?.keep()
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

    func restore() {
        guard let saved = try? StateFile.data(file), !Self.isWhole(saved) else { return }
        if !saved.isEmpty { KeptFile.keepAside(file) }
        guard let kept = try? StateFile.data(copy), Self.isWhole(kept) else { return }
        try? StateFile.write(kept, to: file)
    }

    private static func isWhole(_ data: Data) -> Bool {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any]
    }
}
#endif
