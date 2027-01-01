import Crypto
import Foundation
import YardletRemote
#if os(Linux)
import Glibc
#endif

struct RewindFileSystem: Sendable {
    enum Kind: Equatable, Sendable {
        case missing
        case file(RewindFileStamp)
        case symbolicLink
        case other
        case unreadable(RewindFileStamp?)
    }

    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    static func isSafeRelativePath(_ path: String, rules: PathRules = .current) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\"), !path.contains("\0"),
              !(rules.isWindows && path.contains(":")) else {
            return false
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.allSatisfy { part in
            guard !part.isEmpty, part != ".", part != "..", part.lowercased() != ".git", !part.contains("\\") else { return false }
            guard rules.isWindows else { return true }
            return !PathRules.isReadAsAnotherNameOnWindows(part) && !part.lowercased().hasPrefix("git~")
        }
    }

    func url(of path: String) -> URL {
        root.appending(path: path, directoryHint: .notDirectory)
    }

    func kind(of path: String) -> Kind {
        Self.kind(at: url(of: path))
    }

    static func kind(at url: URL) -> Kind {
        #if os(Windows)
        return WindowsRewindFiles.kind(at: url)
        #else
        var info = stat()
        guard lstat(url.nativePath, &info) == 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .missing : .unreadable(nil) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .symbolicLink
        case S_IFREG:
            #if os(Linux)
            let time = info.st_mtim
            #else
            let time = info.st_mtimespec
            #endif
            let modified = Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
            return .file(RewindFileStamp(size: Int64(info.st_size), modified: modified, executable: info.st_mode & 0o100 != 0))
        default: return .other
        }
        #endif
    }

    func sameFiles(as paths: some Sequence<String>, among others: some Collection<String>) -> [String: String] {
        guard !others.isEmpty else { return [:] }
        let known = Dictionary(others.map { (PathRules.windows.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let lengths = Set(others.map(\.utf16.count))
        var same: [String: String] = [:]
        for path in paths where lengths.contains(path.utf16.count) {
            guard let other = known[PathRules.windows.key(path)], other != path,
                  case let .file(volume, number) = FileLinks.identity(at: url(of: path).nativePath),
                  FileLinks.identity(at: url(of: other).nativePath) == .file(volume: volume, number: number) else { continue }
            same[path] = other
        }
        return same
    }

    func folderProblem(of path: String, known folders: inout [String: RewindSkipReason?]) -> RewindSkipReason? {
        guard Self.isSafeRelativePath(path) else { return .outsideWorkspace }
        guard let slash = path.lastIndex(of: "/") else { return nil }
        if let known = folders[String(path[..<slash])] { return known }
        var current = root
        var prefix = ""
        for part in path.split(separator: "/").dropLast() {
            prefix += prefix.isEmpty ? String(part) : "/" + part
            current = current.appending(path: String(part), directoryHint: .isDirectory)
            let problem: RewindSkipReason?
            if let known = folders[prefix] {
                problem = known
            } else {
                switch Self.kind(at: current) {
                case .symbolicLink: problem = .symbolicLink
                case .file: problem = .outsideWorkspace
                case .unreadable: problem = .unreadable
                case .missing, .other: problem = nil
                }
                folders[prefix] = problem
            }
            if let problem { return problem }
        }
        return nil
    }

    func containmentProblem(of path: String) -> RewindSkipReason? {
        var folders: [String: RewindSkipReason?] = [:]
        if let problem = folderProblem(of: path, known: &folders) { return problem }
        if case .symbolicLink = kind(of: path) { return .symbolicLink }
        let rules = PathRules.current
        var existing = url(of: path).deletingLastPathComponent()
        while case .missing = Self.kind(at: existing), rules.isStrictlyInside(existing, folder: root) {
            existing = existing.deletingLastPathComponent()
        }
        switch Self.kind(at: existing) {
        case .symbolicLink: return .symbolicLink
        case .unreadable: return .unreadable
        case .missing, .file, .other: break
        }
        return rules.isInside(rules.resolvingLinks(existing), folder: rules.resolvingLinks(root)) ? nil : .outsideWorkspace
    }

    func nearestFolderChanged(above path: String, after start: Date) -> Bool {
        var folder = url(of: path).deletingLastPathComponent()
        while case .missing = Self.kind(at: folder), PathRules.current.isStrictlyInside(folder, folder: root) {
            folder = folder.deletingLastPathComponent()
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: folder.nativePath))?[.modificationDate] as? Date
        return (modified ?? .distantFuture) > start
    }

    func removeEmptyFolders(above path: String) {
        let rules = PathRules.current
        var folder = url(of: path).deletingLastPathComponent()
        while rules.isStrictlyInside(folder, folder: root), case .other = Self.kind(at: folder),
              (try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath))?.isEmpty == true {
            guard FileLinks.removeEmptyFolder(at: folder.nativePath) else { return }
            folder = folder.deletingLastPathComponent()
        }
    }

    func wasMade(_ path: String, after start: Date) -> Bool {
        #if os(Windows)
        WindowsRewindFiles.wasMade(url(of: path), after: start)
        #else
        false
        #endif
    }

    func checkMayChange(_ path: String) throws {
        #if os(Windows)
        try KeptFile.patiently { try WindowsRewindFiles.checkMayChange(url(of: path)) }
        #endif
    }

    func replace(_ path: String, with data: Data) throws {
        #if os(Windows)
        try WindowsRewindFiles.replace(url(of: path), with: data)
        #else
        try KeptFile.replace(url(of: path), with: data)
        #endif
    }

    func fingerprint(of path: String) -> RewindFingerprint {
        switch kind(of: path) {
        case .missing: return .missing
        case .symbolicLink:
            return RewindFingerprint(exists: true, isSymbolicLink: true, isRegularFile: false, size: 0, digest: nil, executable: false)
        case .other:
            return RewindFingerprint(exists: true, isSymbolicLink: false, isRegularFile: false, size: 0, digest: nil, executable: false)
        case let .unreadable(stamp):
            return RewindFingerprint(exists: true, isSymbolicLink: false, isRegularFile: true, size: stamp?.size ?? 0, digest: nil,
                                     executable: stamp?.executable ?? false)
        case let .file(stamp):
            let digest = try? Self.digest(of: url(of: path))
            return RewindFingerprint(exists: true, isSymbolicLink: false, isRegularFile: true, size: stamp.size, digest: digest,
                                     executable: stamp.executable)
        }
    }

    static func digest(of url: URL) throws -> String {
        let handle = try FileHandle.reading(url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    static func digest(of text: String) -> String {
        digest(of: Data(text.utf8))
    }

    static func digest(of data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let letters = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in bytes {
            out.append(letters[Int(byte >> 4)])
            out.append(letters[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
