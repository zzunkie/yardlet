import Foundation
import WinSDK
import YardletRemote

struct FolderChangeBatch {
    static let pathLimit = 10_000

    let latency: TimeInterval
    let recheck: TimeInterval
    private var paths: Set<String> = []
    private var needsRescan = false
    private var sendsAt: Date?
    private var checksAt: Date

    init(latency: TimeInterval, recheck: TimeInterval, now: Date) {
        self.latency = latency
        self.recheck = recheck
        checksAt = now.addingTimeInterval(recheck)
    }

    mutating func wait(at now: Date) -> TimeInterval {
        checksAt = min(checksAt, now.addingTimeInterval(recheck))
        sendsAt = sendsAt.map { min($0, now.addingTimeInterval(latency)) }
        return max(0, min(sendsAt ?? checksAt, checksAt).timeIntervalSince(now))
    }

    mutating func takesCheck(at now: Date) -> Bool {
        guard now >= checksAt else { return false }
        checksAt = now.addingTimeInterval(recheck)
        return true
    }

    mutating func addGrown(_ grown: [String], at now: Date) {
        guard !grown.isEmpty else { return }
        hold(grown)
        if sendsAt == nil { sendsAt = now }
    }

    mutating func add(_ changed: [String], isComplete: Bool, at now: Date) {
        if !isComplete { needsRescan = true }
        hold(changed)
        if sendsAt == nil { sendsAt = now.addingTimeInterval(latency) }
    }

    mutating func take(at now: Date) -> (paths: [String], needsRescan: Bool)? {
        guard let due = sendsAt, now >= due else { return nil }
        defer { (paths, needsRescan, sendsAt) = ([], false, nil) }
        return (Array(paths), needsRescan)
    }

    private mutating func hold(_ changed: [String]) {
        guard !needsRescan else { return paths = [] }
        paths.formUnion(changed)
        guard paths.count > Self.pathLimit else { return }
        (paths, needsRescan) = ([], true)
    }
}

final class WindowsFolderWatcher: TokenUsageWatching, @unchecked Sendable {
    typealias Change = @Sendable (_ paths: [String], _ rescan: Bool) -> Void
    typealias Need = @Sendable () -> Bool

    private static let bufferSize = 64 * 1024
    private static let changes = DWORD(FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME
        | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE)
    private static let handleLimit = Int(MAXIMUM_WAIT_OBJECTS)
    private let stopEvent: HANDLE
    private var folders: [Folder]
    private var missing: [URL] = []
    private let latency: TimeInterval
    private let recheck: TimeInterval
    private let rewalk: TimeInterval
    private let isNeeded: Need
    private let onChange: Change
    private var lookedAt: Date?
    private var walkedAt: Date?
    private var held: [String: (size: UInt64, changed: Date)] = [:]
    private static let heldFor: TimeInterval = 2 * 86_400

    private final class Folder {
        let url: URL
        let path: String
        let handle: HANDLE
        private let identity: [DWORD]?
        let event: HANDLE
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: WindowsFolderWatcher.bufferSize,
                                                      alignment: MemoryLayout<DWORD>.alignment)
        let request = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        var isReading = false

        var isStillInPlace: Bool {
            guard let there = Self.open(path) else {
                return path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) != INVALID_FILE_ATTRIBUTES }
            }
            defer { CloseHandle(there) }
            guard let identity, let now = Self.identity(of: there) else { return true }
            return now == identity
        }

        private static func open(_ path: String) -> HANDLE? {
            let opened = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OVERLAPPED), nil)
            }
            return opened == INVALID_HANDLE_VALUE ? nil : opened
        }

        private static func identity(of handle: HANDLE) -> [DWORD]? {
            var facts = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &facts) else { return nil }
            return [facts.dwVolumeSerialNumber, facts.nFileIndexHigh, facts.nFileIndexLow]
        }

        init?(_ url: URL) {
            self.url = url
            path = ExecutableLookup.current.nativePath(url)
            guard let opened = Self.open(path) else { return nil }
            guard let event = CreateEventW(nil, true, false, nil) else {
                CloseHandle(opened)
                return nil
            }
            handle = opened
            identity = Self.identity(of: opened)
            self.event = event
            request.initialize(to: OVERLAPPED())
        }

        func read() {
            request.pointee = OVERLAPPED()
            request.pointee.hEvent = event
            ResetEvent(event)
            isReading = ReadDirectoryChangesW(handle, buffer, DWORD(WindowsFolderWatcher.bufferSize), true,
                                              WindowsFolderWatcher.changes, nil, request, nil)
        }

        func finishReading() -> (changes: [(path: String, isNew: Bool)], isComplete: Bool) {
            isReading = false
            var count: DWORD = 0
            guard GetOverlappedResult(handle, request, &count, false), count > 0 else { return ([], false) }
            var changes: [(path: String, isNew: Bool)] = []
            var offset = 0
            let header = 3 * MemoryLayout<DWORD>.size
            while offset + header <= Int(count) {
                let entry = buffer + offset
                let next = Int(entry.load(as: DWORD.self)), action = entry.load(fromByteOffset: 4, as: DWORD.self)
                let length = Int(entry.load(fromByteOffset: 8, as: DWORD.self))
                guard offset + header + length <= Int(count) else { return (changes, false) }
                let name = String(decoding: UnsafeRawBufferPointer(start: entry + header, count: length)
                    .bindMemory(to: UInt16.self), as: UTF16.self)
                changes.append((path + "\\" + name, action == DWORD(FILE_ACTION_ADDED) || action == DWORD(FILE_ACTION_RENAMED_NEW_NAME)))
                guard next > 0 else { break }
                offset += next
            }
            return (changes, true)
        }

        deinit {
            if isReading {
                CancelIoEx(handle, request)
                var count: DWORD = 0
                GetOverlappedResult(handle, request, &count, true)
            }
            CloseHandle(handle)
            CloseHandle(event)
            request.deallocate()
            buffer.deallocate()
        }
    }

    init?(roots: [URL], latency: TimeInterval = 2, recheck: TimeInterval = 60, rewalk: TimeInterval = 600,
          isNeeded: @escaping Need = { true }, onChange: @escaping Change) {
        guard !roots.isEmpty, let stopEvent = CreateEventW(nil, true, false, nil) else { return nil }
        folders = []
        self.stopEvent = stopEvent
        self.latency = latency
        self.recheck = recheck
        self.rewalk = rewalk
        self.isNeeded = isNeeded
        self.onChange = onChange
        missing = Array(roots.prefix(Self.handleLimit - 1))
        _ = openMissing()
        let thread = Thread { [self] in run() }
        thread.name = "Yardlet.WindowsFolderWatcher"
        thread.qualityOfService = .utility
        thread.start()
    }

    static func watch(while isNeeded: @escaping Need) -> TokenUsageWatch {
        { WindowsFolderWatcher(roots: $0, isNeeded: isNeeded, onChange: $1) }
    }

    func stop() {
        SetEvent(stopEvent)
    }

    private func run() {
        var order = folders
        _ = grownFiles()
        var batch = FolderChangeBatch(latency: latency, recheck: recheck, now: Date())
        while true {
            let now = Date()
            if batch.takesCheck(at: now) {
                let moved = folders.filter { !$0.isStillInPlace }
                for folder in moved { giveUp(folder, in: &order) }
                if isNeeded() { batch.addGrown(grownFiles(), at: now) }
                let made = openMissing()
                order += made
                if !made.isEmpty {
                    walkedAt = nil
                    batch.add([], isComplete: false, at: now)
                }
            }
            if let (paths, needsRescan) = batch.take(at: now) { onChange(paths, needsRescan) }
            let watched = order.filter(\.isReading)
            let handles: [HANDLE?] = [stopEvent] + watched.map(\.event)
            let wait = DWORD((batch.wait(at: Date()) * 1000).rounded(.up))
            let answer = handles.withUnsafeBufferPointer {
                WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, wait)
            }
            if answer == DWORD(WAIT_TIMEOUT) { continue }
            let index = Int(answer) - Int(WAIT_OBJECT_0)
            guard index > 0, index < handles.count else { return }
            let folder = watched[index - 1]
            let (changes, isComplete) = folder.finishReading()
            folder.read()
            if isComplete { hold(changes) } else { walkedAt = nil }
            batch.add(changes.map(\.path), isComplete: isComplete, at: Date())
            guard folder.isReading else {
                giveUp(folder, in: &order)
                continue
            }
            order.removeAll { $0 === folder }
            order.append(folder)
        }
    }

    private func giveUp(_ folder: Folder, in order: inout [Folder]) {
        order.removeAll { $0 === folder }
        folders.removeAll { $0 === folder }
        missing.append(folder.url)
    }

    private func openMissing() -> [Folder] {
        var made: [Folder] = []
        missing.removeAll { url in
            guard let folder = Folder(url) else { return false }
            folder.read()
            made.append(folder)
            return true
        }
        folders += made
        return made
    }

    private func grownFiles() -> [String] {
        let now = Date(), lastLook = lookedAt ?? now
        lookedAt = now
        if let walkedAt, (0..<rewalk).contains(now.timeIntervalSince(walkedAt)), folders.allSatisfy(\.isReading) {
            return Array(held.keys).filter { hasGrown($0, written: now, at: now) }
        }
        walkedAt = now
        var grown: [String] = []
        var found: Set<String> = []
        for folder in folders {
            Self.eachFile(in: folder.path) { path, written in
                guard Self.mayStayOpen(path) else { return }
                guard lastLook.timeIntervalSince(max(written, held[path]?.changed ?? written)) < Self.heldFor else {
                    held[path] = nil
                    return
                }
                found.insert(path)
                if hasGrown(path, written: written, at: now) { grown.append(path) }
            }
        }
        for path in held.keys where !found.contains(path) && Self.size(of: path).isGone { held[path] = nil }
        return grown
    }

    private func hasGrown(_ path: String, written: Date, at now: Date) -> Bool {
        let before = held[path]
        let (found, isGone) = Self.size(of: path)
        guard let size = found else {
            if isGone { held[path] = nil }
            return false
        }
        guard size != before?.size else { return false }
        held[path] = (size, before == nil ? written : now)
        return before != nil
    }

    private func hold(_ changes: [(path: String, isNew: Bool)]) {
        let now = Date()
        for change in changes {
            if Self.mayStayOpen(change.path) {
                if held[change.path] == nil { _ = hasGrown(change.path, written: now, at: now) }
            } else if change.isNew, Self.isPlainFolder(change.path) {
                Self.eachFile(in: change.path) { path, written in
                    guard Self.mayStayOpen(path), held[path] == nil, now.timeIntervalSince(written) < Self.heldFor else { return }
                    _ = hasGrown(path, written: written, at: now)
                }
            }
        }
    }

    private static func mayStayOpen(_ path: String) -> Bool { path.hasSuffix(".jsonl") || path.hasSuffix("-wal") }

    private static func isPlainFolder(_ path: String) -> Bool {
        let attributes = WindowsFileOpening.extended(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        return attributes != INVALID_FILE_ATTRIBUTES && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            && attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0
    }

    private static func eachFile(in folder: String, _ visit: (_ path: String, _ written: Date) -> Void) {
        var found = WIN32_FIND_DATAW()
        let search = (WindowsFileOpening.extended(folder) + "\\*").withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &found, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
        }
        guard let search, search != INVALID_HANDLE_VALUE else { return }
        defer { FindClose(search) }
        repeat {
            let name = withUnsafeBytes(of: found.cFileName) {
                String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self)
            }
            guard name != ".", name != ".." else { continue }
            let path = folder + "\\" + name
            if found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 {
                visit(path, date(found.ftLastWriteTime))
            } else if !WindowsScopedFolder.isLink(found.dwFileAttributes, tag: found.dwReserved0) {
                eachFile(in: path, visit)
            }
        } while FindNextFileW(search, &found)
    }

    private static func date(_ time: FILETIME) -> Date {
        let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
        return Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
    }

    private static func size(of path: String) -> (size: UInt64?, isGone: Bool) {
        var data = WIN32_FILE_ATTRIBUTE_DATA()
        let refusal = WindowsFileOpening.extended(path).withCString(encodedAs: UTF16.self) {
            GetFileAttributesExW($0, GetFileExInfoStandard, &data) ? DWORD(ERROR_SUCCESS) : GetLastError()
        }
        guard refusal == DWORD(ERROR_SUCCESS) else {
            return (nil, refusal == DWORD(ERROR_FILE_NOT_FOUND) || refusal == DWORD(ERROR_PATH_NOT_FOUND))
        }
        return (UInt64(data.nFileSizeHigh) << 32 | UInt64(data.nFileSizeLow), false)
    }

    deinit {
        CloseHandle(stopEvent)
    }
}
