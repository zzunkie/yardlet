import Foundation
#if canImport(Darwin)
import Darwin
#endif

public struct RemoteFileScope: Equatable, Sendable {
    public var folder: URL
    public var otherFolders: [URL]
    public var outputs: [URL]
    public var named: RemoteNamedFiles

    public init(folder: URL, otherFolders: [URL] = [], outputs: [URL] = [], named: RemoteNamedFiles = RemoteNamedFiles()) {
        self.folder = folder
        self.otherFolders = otherFolders
        self.outputs = outputs
        self.named = named
    }

    var place: String {
        let rules = RemoteFileReader.rules
        return rules.key(rules.names(rules.path(of: folder)).filter { !$0.isEmpty }.joined(separator: "/"))
    }
}

public struct RemoteNamedFiles: Equatable, Sendable {
    private var counts: [[UInt8]: Int] = [:]

    public init() {}

    public init(_ paths: some Sequence<String>) {
        for path in paths { insert(path) }
    }

    public var isEmpty: Bool { counts.isEmpty }
    public var count: Int { counts.count }

    public func contains(_ path: String) -> Bool {
        counts[Array(Self.normalized(path).utf8)] != nil
    }

    public mutating func insert(_ path: String) {
        counts[Array(path.utf8), default: 0] += 1
    }

    public mutating func remove(_ path: String) {
        let key = Array(path.utf8)
        guard let count = counts[key] else { return }
        counts[key] = count > 1 ? count - 1 : nil
    }

    public static func path(_ text: String, folder: String, home: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= RemoteFileReader.maxPathBytes, !trimmed.utf8.contains(0) else {
            return nil
        }
        #if os(Windows)
        return RemoteFileReader.windowsAbsolute(trimmed, folder: folder, home: home).map(normalized)
        #else
        let absolute = trimmed == "~" || trimmed.hasPrefix("~/") ? home + trimmed.dropFirst()
            : trimmed.hasPrefix("/") ? trimmed : folder + "/" + trimmed
        return normalized(absolute)
        #endif
    }

    static func normalized(_ path: String) -> String {
        #if os(Windows)
        PathRules.windows.key(path)
        #else
        key(RemoteFileReader.lexical(path))
        #endif
    }

    static func key(_ path: String) -> String {
        for top in ["/tmp", "/var", "/etc"] where path == top || path.hasPrefix(top + "/") {
            return "/private" + path
        }
        return path
    }
}

public struct RemoteFilePart: Equatable, Sendable {
    public var path: String
    public var name: String
    public var mediaType: String
    public var size: Int
    public var offset: Int
    public var data: Data
    public var modifiedAt: Int64

    public init(path: String, name: String, mediaType: String, size: Int, offset: Int, data: Data, modifiedAt: Int64) {
        self.path = path
        self.name = name
        self.mediaType = mediaType
        self.size = size
        self.offset = offset
        self.data = data
        self.modifiedAt = modifiedAt
    }
}

public struct RemoteFileWriteTarget: Equatable, Sendable {
    public var folder: URL
    public var path: String
}

public enum RemoteFileReader {
    public static var isSupported: Bool {
        #if canImport(Darwin) || os(Windows)
        true
        #else
        false
        #endif
    }

    static let maxPathBytes = 4_096

    static let rules = PathRules.current.comparingBytes

    static func refused() -> RemoteError { RemoteError(.notFound, "No such file, or not one of the task's files") }

    private static let line = RemoteFileLine()

    public static func perform<Value: Sendable>(in scope: RemoteFileScope, _ work: @escaping @Sendable () -> Value) async -> Value {
        await perform(at: scope.place, work)
    }

    static func perform<Value: Sendable>(at place: String, _ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            line.add(place) { continuation.resume(returning: work()) }
        }
    }

    public static func read(_ path: String, offset: Int, in scope: RemoteFileScope,
                            home: String = NSHomeDirectory()) -> Result<RemoteFilePart, RemoteError> {
        guard offset >= 0, !path.isEmpty, path.utf8.count <= maxPathBytes, !path.utf8.contains(0) else {
            return .failure(RemoteError(.badRequest, "Unreadable path or offset"))
        }
        #if canImport(Darwin)
        let folder = scope.folder.path(percentEncoded: false)
        guard folder.hasPrefix("/") else { return .failure(refused()) }
        let absolute = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst()
            : path.hasPrefix("/") ? path : folder + "/" + path
        let requested = lexical(absolute)
        let realHome = realPath(home) ?? lexical(home)
        var written: [String] = []
        var roots: [String] = []
        for root in [scope.folder] + scope.otherFolders {
            let raw = lexical(root.path(percentEncoded: false))
            guard let real = realPath(raw), !holdsHome(real, home: realHome) else { continue }
            written.append(raw)
            roots.append(real)
        }
        let (outputs, placedOutputs) = outputNames(scope.outputs)
        let isOutput = outputs.contains(Array(requested.utf8))
        let isUnderRoot = (written + roots).contains { isInside(requested, $0) }
        let isNamed = scope.named.contains(requested)
        guard isOutput || isUnderRoot || isNamed else { return .failure(refused()) }
        var candidates: [(path: String, isNamed: Bool)] = []
        if isOutput, let placed = placed(requested), placedOutputs.contains(Array(placed.utf8)) { candidates.append((placed, false)) }
        if isUnderRoot, let real = realPath(requested), roots.contains(where: { isInside(real, $0) }) { candidates.append((real, false)) }
        if isNamed, let placed = placed(requested), !isWithheld(placed, home: realHome) { candidates.append((placed, true)) }
        guard let target = candidates.first(where: { candidate in
            var info = stat()
            return !isInside(candidate.path, "/dev") && !isInside(candidate.path, "/.vol")
                && lstat(candidate.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }) else { return .failure(refused()) }
        return serve(target.path, from: offset, withheldFrom: target.isNamed ? realHome : nil)
        #elseif os(Windows)
        return windowsRead(path, offset: offset, in: scope, home: home)
        #else
        return .failure(RemoteError(.unavailable))
        #endif
    }

    public static func allowsPage(_ path: String, in scope: RemoteFileScope, home: String = NSHomeDirectory()) -> Bool {
        guard path.utf8.count <= maxPathBytes, !path.utf8.contains(0) else { return false }
        #if canImport(Darwin)
        guard path.hasPrefix("/") else { return false }
        let requested = lexical(path)
        let realHome = realPath(home) ?? lexical(home)
        var written: [String] = []
        var roots: [String] = []
        for root in [scope.folder] + scope.otherFolders {
            let raw = lexical(root.path(percentEncoded: false))
            guard let real = realPath(raw), !holdsHome(real, home: realHome) else { continue }
            written.append(raw)
            roots.append(real)
        }
        if (written + roots).contains(where: { isInside(requested, $0) }),
           let real = realPath(requested), roots.contains(where: { isInside(real, $0) }) { return true }
        guard outputNames(scope.outputs).named.contains(Array(requested.utf8)) || scope.named.contains(requested) else {
            return false
        }
        if case .success = read(requested, offset: max(0, (fileSize(requested) ?? 1) - 1), in: scope, home: home) { return true }
        return false
        #elseif os(Windows)
        return windowsAllowsPage(path, in: scope, home: home)
        #else
        return false
        #endif
    }

    public static func relativePath(_ path: String, in folder: URL, home: String = NSHomeDirectory()) -> String? {
        guard !path.isEmpty, path.utf8.count <= maxPathBytes, !path.utf8.contains(0),
              rules.isAbsolute(path) || rules.isRelative(path), !rules.names(path).contains("..") else { return nil }
        #if canImport(Darwin)
        let written = lexical(folder.path(percentEncoded: false))
        guard let root = realPath(written), !holdsHome(root, home: realPath(home) ?? lexical(home)),
              let resolved = landing(path.hasPrefix("/") ? path : written + "/" + path) else { return nil }
        #else
        func resolving(_ url: URL) -> String { rules.path(of: rules.standardized(rules.resolvingLinks(url))) }
        let root = resolving(folder)
        let resolved = resolving(rules.url(for: path, in: folder))
        guard !rules.isInside(resolving(URL(filePath: home)), folder: root) else { return nil }
        #endif
        guard let relative = rules.relativePath(of: resolved, in: root), !relative.isEmpty else { return nil }
        return relative
    }

    static func writePath(_ path: String, in folder: String, home: String,
                          rules: PathRules = RemoteFileReader.rules) -> String? {
        guard !path.isEmpty, path.utf8.count <= maxPathBytes, !path.utf8.contains(0), rules.isRelative(path),
              !rules.isInside(home, folder: folder) else { return nil }
        let names = rules.names(path)
        guard names.first != "~", !names.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let joined = names.joined(separator: "/")
        guard let relative = rules.relativePath(of: folder + "/" + joined, in: folder), !relative.isEmpty else { return nil }
        return relative
    }

    public static func writeTarget(_ path: String, in scope: RemoteFileScope,
                                   home: String = NSHomeDirectory()) -> Result<RemoteFileWriteTarget, RemoteError> {
        guard !path.isEmpty, path.utf8.count <= maxPathBytes, !path.utf8.contains(0) else {
            return .failure(RemoteError(.badRequest, "Unreadable path"))
        }
        #if canImport(Darwin)
        let refused = RemoteError(.notAllowed, "Not a file of the task's folder that can be written")
        let written = scope.folder.path(percentEncoded: false)
        let realHome = realPath(home) ?? lexical(home)
        guard written.hasPrefix("/"), let folder = realPath(lexical(written)), !holdsHome(folder, home: realHome),
              let relative = writePath(path, in: folder, home: realHome) else { return .failure(refused) }
        let target = (folder == "/" ? "" : folder) + "/" + relative
        var info = stat()
        guard let real = realPath(target), real.utf8.elementsEqual(target.utf8),
              lstat(target, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .failure(refused) }
        guard info.st_size <= RemoteProtocol.maxWriteFileBytes else {
            return .failure(RemoteError(.tooLarge, "A file written is at most 4 MiB"))
        }
        return .success(RemoteFileWriteTarget(folder: URL(filePath: folder, directoryHint: .isDirectory), path: relative))
        #elseif os(Windows)
        return windowsWriteTarget(path, in: scope, home: home)
        #else
        return .failure(RemoteError(.unavailable))
        #endif
    }

    #if canImport(Darwin)
    private static func outputNames(_ outputs: [URL]) -> (named: Set<[UInt8]>, placed: Set<[UInt8]>) {
        var named: Set<[UInt8]> = []
        var placedOutputs: Set<[UInt8]> = []
        for output in outputs {
            let raw = lexical(output.path(percentEncoded: false))
            named.insert(Array(raw.utf8))
            if let placed = placed(raw) {
                named.insert(Array(placed.utf8))
                placedOutputs.insert(Array(placed.utf8))
            }
        }
        return (named, placedOutputs)
    }

    private static func serve(_ target: String, from offset: Int, withheldFrom home: String? = nil) -> Result<RemoteFilePart, RemoteError> {
        let descriptor = open(target, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .failure(refused()) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .failure(refused()) }
        if let home {
            var opened = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            let found = opened.withUnsafeMutableBytes { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
            guard found != -1, !isWithheld(String(decoding: opened.prefix { $0 != 0 }, as: UTF8.self), home: home) else {
                return .failure(refused())
            }
        }
        let size = Int(info.st_size)
        guard size <= RemoteProtocol.maxReadFileBytes else { return .failure(RemoteError(.tooLarge, "A file is at most 100 MiB")) }
        guard offset <= size else { return .failure(RemoteError(.badRequest, "The offset is past the end of the file")) }
        guard let data = read(descriptor, from: offset, count: min(RemoteProtocol.maxReadPartBytes, size - offset)) else {
            return .failure(RemoteError(.internal, "The file could not be read"))
        }
        let name = (target as NSString).lastPathComponent
        let modified = info.st_mtimespec
        return .success(RemoteFilePart(
            path: target, name: name, mediaType: mediaType(name: name, descriptor: descriptor), size: size,
            offset: offset, data: data,
            modifiedAt: Int64(modified.tv_sec) * 1_000 + Int64(modified.tv_nsec) / 1_000_000))
    }
    #endif

    public static func sized(_ outputs: [RemoteOutput]) -> [RemoteOutput] {
        #if canImport(Darwin)
        outputs.map { output in
            var sized = output
            var info = stat()
            sized.size = lstat(output.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG ? Int(info.st_size) : nil
            return sized
        }
        #elseif os(Windows)
        outputs.map { output in
            var sized = output
            sized.size = windowsSize(output.path)
            return sized
        }
        #else
        outputs
        #endif
    }

    static func auditName(_ path: String) -> String {
        let last = rules.names(path).last { !$0.isEmpty } ?? ""
        let cleaned = String(String.UnicodeScalarView(last.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        return String(cleaned.prefix(120))
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        rules.isInside(path, folder: root)
    }

    static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                _ = parts.popLast()
                continue
            }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    static func isWithheld(_ path: String, home: String) -> Bool {
        let dataVolume = "/System/Volumes/Data"
        let path = isInside(path, dataVolume) && path != dataVolume ? String(path.dropFirst(dataVolume.count)) : path
        let home = isInside(home, dataVolume) && home != dataVolume ? String(home.dropFirst(dataVolume.count)) : home
        let names = path.split(separator: "/")
        let depth = home.split(separator: "/").count
        if isInside(path, home), names.count > depth, names[depth].hasPrefix(".") || names[depth] == "Library" { return true }
        if names.starts(with: ["private", "var", "folders"]), names.count > 5 ? names[5] != "T" : true { return true }
        return isInside(path, "/Library/Keychains")
    }

    #if canImport(Darwin)
    static func placed(_ path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let name = path[path.index(after: slash)...]
        guard !name.isEmpty, let folder = realPath(slash == path.startIndex ? "/" : String(path[..<slash])) else { return nil }
        return (folder == "/" ? "" : folder) + "/" + name
    }

    private static func landing(_ path: String) -> String? {
        var existing = lexical(path)
        var missing: [String] = []
        while true {
            var info = stat()
            if lstat(existing, &info) == 0 {
                guard let real = realPath(existing) else { return nil }
                return lexical(([real] + missing.reversed()).joined(separator: "/"))
            }
            guard errno == ENOENT, let slash = existing.lastIndex(of: "/"), existing != "/" else { return nil }
            missing.append(String(existing[existing.index(after: slash)...]))
            existing = slash == existing.startIndex ? "/" : String(existing[..<slash])
        }
    }

    static func holdsHome(_ folder: String, home: String) -> Bool {
        if [home, "/System/Volumes/Data" + home].contains(where: { isInside($0, folder) }) { return true }
        guard let id = FileID(folder) else { return false }
        var path = home
        while true {
            if FileID(path) == id { return true }
            guard path != "/" else { return false }
            path = lexical(path + "/..")
        }
    }

    private struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private static func fileSize(_ path: String) -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int(info.st_size)
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func read(_ descriptor: Int32, from offset: Int, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return -1 }
            var total = 0
            while total < count {
                let got = pread(descriptor, base + total, count - total, off_t(offset + total))
                if got > 0 {
                    total += got
                } else if got == 0 {
                    break
                } else if errno != EINTR {
                    return -1
                }
            }
            return total
        }
        guard read >= 0 else { return nil }
        data.count = read
        return data
    }

    private static func mediaType(name: String, descriptor: Int32) -> String {
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count >= 0 else { return "application/octet-stream" }
        return mediaType(name: name, start: Data(bytes.prefix(count)))
    }
    #endif

    static func mediaType(name: String, start: Data) -> String {
        let suffix = name.split(separator: ".", omittingEmptySubsequences: false)
        if suffix.count > 1, let last = suffix.last, let known = mediaTypes[last.lowercased()] { return known }
        guard !start.contains(0) else { return "application/octet-stream" }
        let isText = (0...min(3, start.count)).contains { String(bytes: start.dropLast($0), encoding: .utf8) != nil }
        return isText ? "text/plain" : "application/octet-stream"
    }

    static let mediaTypes: [String: String] = [
        "pdf": "application/pdf",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "heic": "image/heic", "heif": "image/heif", "svg": "image/svg+xml", "bmp": "image/bmp", "tif": "image/tiff",
        "tiff": "image/tiff",
        "txt": "text/plain", "log": "text/plain", "md": "text/markdown", "markdown": "text/markdown", "csv": "text/csv",
        "tsv": "text/tab-separated-values", "html": "text/html", "htm": "text/html", "json": "application/json",
        "xml": "application/xml", "rtf": "application/rtf",
        "doc": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "key": "application/vnd.apple.keynote", "pages": "application/vnd.apple.pages",
        "numbers": "application/vnd.apple.numbers",
        "mp4": "video/mp4", "m4v": "video/x-m4v", "mov": "video/quicktime", "webm": "video/webm",
        "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4", "aac": "audio/aac",
        "zip": "application/zip"
    ]
}
