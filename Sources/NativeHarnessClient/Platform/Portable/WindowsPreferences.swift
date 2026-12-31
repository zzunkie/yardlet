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
    private var willWrite = false
    private var known: [String: Any] = [:]
    private var changes: [String: (value: Any?, turn: Int)] = [:]
    private var turn = 0
    private var copy: PreferencesCopy?
    private var isUnread = false
    private var isFromCopy = false
    private var last: Data?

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
            preferences.isFromCopy = saved == nil
        } else {
            preferences.isUnread = true
            StateFile.reportUnreadable(plist)
        }
        if isNew {
            for (key, value) in earlier.dictionaryRepresentation() { preferences.set(value, forKey: key) }
        }
        if preferences.isFromCopy { preferences.writeSoon() }
        return preferences
    }

    override func object(forKey defaultName: String) -> Any? { lock.withLock { known[defaultName] } }

    override func dictionaryRepresentation() -> [String: Any] { lock.withLock { known } }

    override func set(_ value: Any?, forKey defaultName: String) {
        guard let value else { return removeObject(forKey: defaultName) }
        guard let plain = Self.plain((value as? URL)?.absoluteURL.path ?? value) else {
            return assertionFailure("Not a property list: \(defaultName)")
        }
        change(defaultName, to: plain)
    }

    override func set(_ url: URL?, forKey defaultName: String) { change(defaultName, to: url?.absoluteURL.path) }

    override func removeObject(forKey defaultName: String) { change(defaultName, to: nil) }

    static func plain(_ value: Any) -> Any? {
        if type(of: value) == Bool.self { return value }
        if let text = value as? String { return text }
        if let data = value as? Data { return data.startIndex == 0 ? data : Data(data) }
        if let date = value as? Date { return date }
        if let number = value as? NSNumber {
            if let bool = [true, false].first(where: { number === NSNumber(value: $0) }) { return bool }
            return ["d", "f"].contains(String(cString: number.objCType)) ? number.doubleValue : number as? Int ?? number
        }
        if let list = value as? [Any] {
            let items = list.compactMap(plain)
            return items.count == list.count ? items : nil
        }
        if let number = value as? CGFloat { return Double(number) }
        guard let values = value as? [String: Any] else { return nil }
        let items = values.compactMapValues(plain)
        return items.count == values.count ? items : nil
    }

    private func change(_ name: String, to value: Any?) {
        lock.withLock {
            turn += 1
            changes[name] = (value, turn)
            known[name] = value
        }
        changed()
    }

    override func synchronize() -> Bool {
        let (isSaved, tookNewer) = saving.withLock { () -> (Bool, Bool) in
            guard !isUnread, let copy else { return (false, false) }
            let (due, all) = lock.withLock { (changes, known) }
            guard !due.isEmpty || isFromCopy else { return (true, false) }
            do { return (true, try write(due, of: all, to: copy)) } catch { return (false, false) }
        }
        if tookNewer { NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self) }
        return isSaved
    }

    private func write(_ due: [String: (value: Any?, turn: Int)], of all: [String: Any],
                       to copy: PreferencesCopy) throws -> Bool {
        let saved = try copy.saved(knowing: isFromCopy ? nil : last)
        var values = saved ?? all
        for (name, change) in due { values[name] = change.value }
        if saved == nil || !due.isEmpty {
            let file = try PreferencesFile.data(of: values)
            try StateFile.write(file, to: copy.file)
            last = file
            try? StateFile.write(file, to: copy.copy)
        }
        lock.withLock {
            for (name, change) in due where changes[name]?.turn == change.turn { changes[name] = nil }
            guard saved != nil else { return }
            for (name, change) in changes { values[name] = change.value }
            known = values
        }
        isFromCopy = false
        return saved != nil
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
        let isWritten = synchronize()
        if let copy { StateFile.report(copy.file, saved: isWritten) }
        return isWritten
    }
}

enum PreferencesFile {
    static let large = 4_000

    static func data(of values: [String: Any]) throws -> Data {
        var small = values, marks: [(mark: Data, name: String)] = []
        for (name, value) in values where (value as? Data).map({ $0.count > large }) == true {
            let mark = withUnsafeBytes(of: UUID().uuid) { Data($0) }
            small[name] = mark
            marks.append((mark.base64EncodedData(), name))
        }
        let file = try PropertyListSerialization.data(fromPropertyList: small, format: .xml, options: 0)
        let places = marks.compactMap { mark, name in file.range(of: mark).map { ($0, name) } }
        guard places.count == marks.count else {
            return try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        }
        var whole = Data(), end = file.startIndex
        for (place, name) in places.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            whole.append(file[end..<place.lowerBound])
            if let data = values[name] as? Data { whole.append(data.base64EncodedData()) }
            end = place.upperBound
        }
        whole.append(file[end...])
        return whole
    }
}

struct PreferencesCopy {
    let file: URL
    let copy: URL

    func keep() {
        guard let saved = try? StateFile.data(file) else {
            if !StateFile.exists(file) { try? StateFile.remove(copy) }
            return
        }
        guard saved != (try? StateFile.data(copy)), Self.isWhole(saved) else { return }
        try? StateFile.write(saved, to: copy)
    }

    func saved(knowing last: Data?) throws -> [String: Any]? {
        guard let saved = try StateFile.data(file), saved != last else { return nil }
        if let values = Self.values(saved) { return values }
        guard saved.isEmpty || KeptFile.keepAside(file) else { throw CocoaError(.fileReadCorruptFile) }
        return nil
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
        (try? PropertyListSerialization.propertyList(from: data, format: nil))
            .flatMap(WindowsPreferences.plain) as? [String: Any]
    }
}
#endif
