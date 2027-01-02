import Foundation
import YardletRemote

struct WorkspaceFileLocation: Equatable, Sendable {
    let relativePath: String
    var line: Int?
    var column: Int?

    var isOutsideWorkspace: Bool { PathRules.current.isAbsolute(relativePath) }

    static func url(for path: String, in workspace: URL) -> URL {
        PathRules.current.url(for: path, in: workspace)
    }

    static func resolve(_ url: URL, in workspace: URL) throws -> Self {
        let (path, line, column) = try target(of: url, in: workspace)
        let root = workspace.standardizedFileURL.resolvingSymlinksInPath()
        let file = URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard let relative = PathRules.current.relativePath(of: file, in: root), !relative.isEmpty else {
            throw WorkspaceFileError.outsideWorkspace
        }
        return Self(relativePath: relative, line: line, column: column)
    }

    static func opening(_ url: URL, in workspace: URL) throws -> Self {
        let (path, line, column) = try target(of: url, in: workspace)
        let absolute = normalizedPath(of: URL(filePath: path))
        let relative = PathRules.current.relativePath(of: absolute, in: normalizedPath(of: workspace))
        return Self(relativePath: relative.flatMap { $0.isEmpty ? nil : $0 } ?? absolute, line: line, column: column)
    }

    static func normalizedPath(of url: URL) -> String {
        #if os(Windows)
        let file = resolvedWhereItExists(url.standardizedFileURL)
        #else
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        #endif
        #if os(macOS)
        if let path = try? file.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath {
            return PathRules.current.nativePath(of: URL(filePath: path).standardizedFileURL)
        }
        #endif
        return PathRules.current.nativePath(of: file)
    }

    #if os(Windows)
    private static func resolvedWhereItExists(_ file: URL) -> URL {
        guard !PathRules.current.isNetworkOrDevice(PathRules.current.path(of: file)) else { return file.resolvingSymlinksInPath() }
        var found = file, missing: [String] = []
        while !FileManager.default.fileExists(atPath: found.path(percentEncoded: false)) {
            guard found.pathComponents.count > 3 else { return file }
            missing.insert(found.lastPathComponent, at: 0)
            found.deleteLastPathComponent()
        }
        return missing.reduce(found.resolvingSymlinksInPath()) { $0.appending(path: $1) }
    }
    #endif

    static func folder(_ url: URL, in workspace: URL) -> URL? {
        guard let path = try? target(of: url, in: workspace).path else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    }

    static func webPage(_ url: URL, in workspace: URL?) -> URL? {
        guard url.isFileURL || url.scheme == nil, let workspace = workspace ?? (url.scheme == nil ? nil : URL(filePath: "/")),
              let path = try? target(of: url, in: workspace).path,
              webPageExtensions.contains(URL(filePath: path).pathExtension.lowercased()) else { return nil }
        let page = URL(filePath: path).standardizedFileURL
        return DiskLook.isQuick(page) && DiskLook.holdsFolder(page) ? nil : page
    }

    static let webPageExtensions: Set<String> = ["html", "htm", "xhtml"]

    private static func target(of url: URL, in workspace: URL) throws -> (path: String, line: Int?, column: Int?) {
        let directory = URL(filePath: workspace.path(percentEncoded: false), directoryHint: .isDirectory)
        guard let target = url.scheme == nil ? URL(string: url.relativeString, relativeTo: directory)?.absoluteURL : url else {
            throw WorkspaceFileError.outsideWorkspace
        }
        let rules = PathRules.current
        guard target.isFileURL, rules.isWindows || target.host == nil || target.host == "" || target.host == "localhost" else {
            throw WorkspaceFileError.outsideWorkspace
        }
        var path = rules.path(of: target)
        guard names(aFileHere: path, from: workspace) else { throw WorkspaceFileError.outsideWorkspace }
        var line: Int?, column: Int?
        if let fragment = target.fragment,
           let match = fragment.firstMatch(of: /^L?([0-9]+)(?:C([0-9]+))?(?:-L?[0-9]+)?$/) {
            line = Int(match.1)
            column = match.2.flatMap { Int($0) }
        }
        if rules.isWindows || !FileManager.default.fileExists(atPath: path),
           let written = TranscriptFileReference.split(path) {
            line = line ?? written.line
            column = column ?? written.column
            path = written.path
        }
        return (path, line.map { max(1, $0) }, column.map { max(1, $0) })
    }
}

struct WorkspaceFileMedia: Equatable, Sendable {
    enum Kind: Sendable { case image, pdf, movie, audio }
    let url: URL
    let kind: Kind

    init?(_ url: URL) {
        guard let kind = FileTypes.mediaKind(forExtension: url.pathExtension) else { return nil }
        self.kind = kind
        self.url = url
    }

    func isLarger(than bytes: Int) async -> Bool {
        await DiskLook.answer(at: url) { [url] in
            let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            return (size?.intValue ?? 0) > bytes
        }
    }

    func isSame(as other: Self) async -> Bool {
        guard kind == other.kind else { return false }
        return await Task.detached(priority: .utility) { [url, other = other.url] in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let held = try? Data(contentsOf: other, options: .mappedIfSafe) else { return false }
            return data == held
        }.value
    }
}

extension WorkspaceFileDocument {
    func isSame(as other: Self) -> Bool {
        path == other.path && sourceDigest == other.sourceDigest && encoding == other.encoding && isPartial == other.isPartial
            && isLossy == other.isLossy && isEditable == other.isEditable && text.isSameText(as: other.text)
    }
}

enum WorkspaceFileError: LocalizedError {
    case outsideWorkspace, tooLarge, unsupported, notAFile, unreached, changedOnDisk, notWritable
    var errorDescription: String? {
        switch self {
        case .outsideWorkspace: L10n.string("Path is outside the task workspace")
        case .tooLarge: L10n.string("File is too large to preview")
        case .unsupported: L10n.string("Preview unavailable for this file")
        case .notAFile, .unreached: L10n.string("File unavailable")
        case .changedOnDisk: L10n.string("This file changed on disk. Your edits are preserved.")
        case .notWritable: L10n.string("This file cannot be saved.")
        }
    }

    static func words(for error: any Error) -> String {
        #if os(Windows)
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain {
            let isMissing = [CocoaError.fileReadNoSuchFile, .fileNoSuchFile].contains { $0.rawValue == failure.code }
            if isMissing { return L10n.string("This file doesn't exist.") }
            if failure.userInfo[NSUnderlyingErrorKey] == nil {
                return L10n.string("This file can't be read now. Another program may have it open.")
            }
        }
        #endif
        return error.localizedDescription
    }
}

struct WorkspaceFileDocument: Sendable {
    enum Highlight: Sendable {
        case now
        case later(keeping: UUID)
    }

    let id: UUID
    let revision: UUID
    let path: String
    let text: String
    let utf16Length: Int
    let lineStarts: [Int]
    let paragraphStarts: [Int]
    private(set) var tokens: [TranscriptCodeSyntax.Token]
    private(set) var highlightID: UUID
    private(set) var awaitsHighlight: Bool
    let sourceDigest: String?
    let encoding: WorkspaceFileEncoding
    let isPartial: Bool
    let isLossy: Bool
    let hasGaps: Bool
    let isEditable: Bool

    init(id: UUID = UUID(), path: String, text: String, sourceDigest: String? = nil, encoding: WorkspaceFileEncoding = .utf8,
         isPartial: Bool = false, isLossy: Bool = false, isEditable: Bool = true, highlight: Highlight = .now) {
        self.id = id
        revision = UUID()
        self.path = path
        self.text = text
        self.sourceDigest = sourceDigest
        self.encoding = encoding
        self.isPartial = isPartial
        self.isLossy = isLossy
        hasGaps = isLossy && text.unicodeScalars.contains("\u{FFFD}")
        self.isEditable = isEditable && !isPartial && !isLossy
        (utf16Length, lineStarts, paragraphStarts) = Self.lines(in: text)
        switch highlight {
        case .now:
            tokens = Self.tokens(in: text, path: path, utf16Length: utf16Length, isPartial: isPartial)
            highlightID = UUID()
            awaitsHighlight = false
        case let .later(keeping):
            tokens = []
            highlightID = keeping
            awaitsHighlight = true
        }
    }

    func highlighted(_ tokens: [TranscriptCodeSyntax.Token]) -> Self {
        var document = self
        document.tokens = tokens
        document.highlightID = UUID()
        document.awaitsHighlight = false
        return document
    }

    static func tokens(in text: String, path: String, utf16Length: Int? = nil, isPartial: Bool = false) -> [TranscriptCodeSyntax.Token] {
        guard !isPartial, (utf16Length ?? text.utf16.count) <= WorkspaceFileService.highlightedBytes,
              text.utf8.count <= WorkspaceFileService.highlightedBytes else { return [] }
        return TranscriptCodeSyntax.tokens(in: text, language: URL(filePath: path).pathExtension)
    }

    private static func lines(in text: String) -> (length: Int, starts: [Int], paragraphs: [Int]) {
#if canImport(ObjectiveC)
        let string = text as NSString
        let length = string.length
        var starts = [0]
        var paragraphs: [Int]?
        var previous: unichar = 0
        let block = 1 << 16
        var buffer = [unichar](repeating: 0, count: block)
        var location = 0
        while location < length {
            let count = min(block, length - location)
            buffer.withUnsafeMutableBufferPointer { units in
                string.getCharacters(units.baseAddress!, range: NSRange(location: location, length: count))
                for index in 0..<count {
                    let unit = units[index]
                    if previous == 13, unit != 10 {
                        if paragraphs == nil { paragraphs = starts }
                        paragraphs?.append(location + index)
                    }
                    if unit == 10 {
                        starts.append(location + index + 1)
                        paragraphs?.append(location + index + 1)
                    } else if unit == 0x2029 {
                        if paragraphs == nil { paragraphs = starts }
                        paragraphs?.append(location + index + 1)
                    }
                    previous = unit
                }
            }
            location += count
        }
        if previous == 13 { paragraphs = (paragraphs ?? starts) + [length] }
        return (length, starts, paragraphs ?? starts)
#else
        var text = text
        return text.withUTF8 { bytes in
            var starts = [0], paragraphs: [Int]?, length = 0, previous: UInt8 = 0
            func addParagraph(at place: Int) {
                if paragraphs == nil { paragraphs = starts }
                paragraphs?.append(place)
            }
            for (index, byte) in bytes.enumerated() {
                if previous == 13, byte != 10 { addParagraph(at: length) }
                if byte & 0xC0 != 0x80 { length += byte < 0xF0 ? 1 : 2 }
                if byte == 10 {
                    starts.append(length)
                    paragraphs?.append(length)
                } else if byte == 0xA9, index > 1, previous == 0x80, bytes[index - 2] == 0xE2 {
                    addParagraph(at: length)
                }
                previous = byte
            }
            if previous == 13 { addParagraph(at: length) }
            return (length, starts, paragraphs ?? starts)
        }
#endif
    }

    func range(line: Int, column: Int? = nil) -> NSRange {
        let index = min(max(1, line) - 1, lineStarts.count - 1)
        let start = lineStarts[index]
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] : utf16Length
        if let column { return NSRange(location: min(end, start + min(max(1, column) - 1, end - start)), length: 0) }
        return NSRange(location: start, length: end - start)
    }

    func line(atUTF16Offset offset: Int) -> Int {
        var lower = 0, upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if lineStarts[middle] <= offset { lower = middle + 1 } else { upper = middle }
        }
        return max(1, lower)
    }
}

enum WorkspaceFileEncoding: String, Codable, Sendable {
    case utf8, utf8WithMark, utf16LittleEndian, utf16BigEndian

    static let utf8Mark = Data([0xef, 0xbb, 0xbf])

    var isUTF8: Bool { self == .utf8 || self == .utf8WithMark }

    func data(_ text: String) -> Data? {
        switch self {
        case .utf8: text.data(using: .utf8)
        case .utf8WithMark: text.data(using: .utf8).map { Self.utf8Mark + $0 }
        case .utf16LittleEndian: text.data(using: .utf16LittleEndian).map { Data([0xff, 0xfe]) + $0 }
        case .utf16BigEndian: text.data(using: .utf16BigEndian).map { Data([0xfe, 0xff]) + $0 }
        }
    }
}

struct WorkspaceFileIndex: Sendable {
    var paths: [String]
    var isLimited: Bool
    var workspaceURL: URL? = nil
}

enum WorkspaceFileService {
    static let wholeTextBytes = 20 * 1024 * 1024
    static let partialBytes = 2 * 1024 * 1024
    static let highlightedBytes = 2 * 1024 * 1024
    static let editableBytes = 2 * 1024 * 1024
    static let driveDirectories: Set<String> = ["$RECYCLE.BIN", "$Recycle.Bin", "System Volume Information"]
    private static let skippedDirectories = driveDirectories.union([
        ".git", ".build", "node_modules", ".next", ".venv", "__pycache__", ".swiftpm"
    ])

    static func index(in workspace: URL, limit: Int = 20_000, last: FoldersReadLast? = nil) throws -> WorkspaceFileIndex {
        let root = workspace.standardizedFileURL.resolvingSymlinksInPath(), last = last ?? FoldersReadLast(in: root)
        let bound = min(max(1, limit), 20_000)
        guard (try? root.fileValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              var walk = Self.walk(root) else { throw UnreachableFolder(folder: workspace) }
        var paths: [String] = []
        var visited = 0
        var limited = false
        var later: [URL] = [], isLater = false
        while true {
            guard let item = walk.next() else {
                guard let folder = later.popLast() else { break }
                isLater = true
                if let next = Self.walk(folder) { walk = next }
                continue
            }
            try Task.checkCancellation()
            visited += 1
            guard visited <= bound * 5 else { limited = true; break }
            if item.isFolder {
                if skippedDirectories.contains(item.url.lastPathComponent) || item.isLink {
                    walk.skipDescendants()
                } else if !isLater, last.contains(item.url) || holdsBuildOutput(item.url) {
                    later.append(item.url)
                    walk.skipDescendants()
                }
            } else if item.isFile || item.isLink {
                guard let path = walk.path(of: item, in: root) ?? fileInside(root, at: item.url) else { continue }
                paths.append(path)
                if paths.count >= bound { limited = true; break }
            }
        }
        return WorkspaceFileIndex(paths: Array(Set(paths)).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                                  isLimited: limited)
    }

    private static func walk(_ folder: URL) -> FolderWalk? {
        FolderWalk(folder, reading: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsPackageDescendants])
    }

    private static func holdsBuildOutput(_ folder: URL) -> Bool {
        BuildOutputFolder.isOne(folder.lastPathComponent) {
            (try? FileManager.default.contentsOfDirectory(atPath: folder.deletingLastPathComponent().nativePath)) ?? []
        }
    }

    private static func fileInside(_ root: URL, at url: URL) -> String? {
        guard let path = try? WorkspaceFileLocation.resolve(url, in: root).relativePath,
              (try? root.appending(path: path).fileValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return path
    }

    static func read(_ location: WorkspaceFileLocation, in workspace: URL) throws -> WorkspaceFileDocument {
        let url: URL
        if location.isOutsideWorkspace {
            url = URL(filePath: location.relativePath).resolvingSymlinksInPath()
        } else {
            let root = workspace.standardizedFileURL.resolvingSymlinksInPath()
            url = root.appending(path: location.relativePath)
            let verified = try WorkspaceFileLocation.resolve(url, in: root)
            guard verified.relativePath == location.relativePath else { throw WorkspaceFileError.outsideWorkspace }
        }
        #if os(Windows)
        let folder = location.isOutsideWorkspace ? nil : workspace
        let content = try WindowsFileOpening.read(url, inside: folder) { $0 > wholeTextBytes ? partialBytes : wholeTextBytes + 1 }
        let size = content.size
        var data = content.data
        #else
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw WorkspaceFileError.notAFile }
        let handle = try FileHandle(forReadingFrom: url), size = values.fileSize ?? 0
        defer { try? handle.close() }
        var data = try handle.read(upToCount: size > wholeTextBytes ? partialBytes : wholeTextBytes + 1) ?? Data()
        #endif
        try Task.checkCancellation()
        let isPartial = size > wholeTextBytes || data.count > wholeTextBytes
        let encoding: WorkspaceFileEncoding = data.starts(with: [0xff, 0xfe]) ? .utf16LittleEndian
            : data.starts(with: [0xfe, 0xff]) ? .utf16BigEndian
            : data.starts(with: WorkspaceFileEncoding.utf8Mark) ? .utf8WithMark : .utf8
        let isBinary = encoding.isUTF8 && data.withUnsafeBytes { bytes in
            bytes.baseAddress.map { memchr($0, 0, bytes.count) != nil } ?? false
        }
        if isPartial { data = beginning(of: data.prefix(partialBytes), encoding: encoding) }
        let decoded: String?
        var isLossy = false
        let words = encoding == .utf8WithMark ? data.dropFirst(WorkspaceFileEncoding.utf8Mark.count) : data
        if !encoding.isUTF8 {
            decoded = String(data: data, encoding: .utf16)
        } else if isBinary {
            decoded = nil
        } else if let text = String(data: words, encoding: .utf8) {
            decoded = text
        } else {
            #if os(Windows)
            let older = encoding == .utf8 ? WindowsLetters.olderText(words) : nil
            #else
            let older: String? = nil
            #endif
            decoded = older ?? String(decoding: words, as: UTF8.self)
            isLossy = true
        }
        guard let decoded else { throw WorkspaceFileError.unsupported }
        try Task.checkCancellation()
        let text = decoded.utf8.count > 65_536 ? NSString(string: decoded) as String : decoded
        let outsideEditable = location.isOutsideWorkspace && WorkspaceFileEditPolicy.allowsOutsideEditing(of: url)
        return WorkspaceFileDocument(path: location.relativePath, text: text, sourceDigest: isPartial ? nil : digest(data),
                                     encoding: encoding, isPartial: isPartial, isLossy: isLossy,
                                     isEditable: (!location.isOutsideWorkspace || outsideEditable) && data.count <= editableBytes)
    }

    private static func beginning(of data: Data, encoding: WorkspaceFileEncoding) -> Data {
        let bytes = [UInt8](data)
        if encoding.isUTF8 {
            if let newline = bytes.lastIndex(of: 10) { return Data(bytes[...newline]) }
            var end = bytes.count
            var start = end - 1
            while start > 0, end - start < 4, bytes[start] & 0xC0 == 0x80 { start -= 1 }
            if start >= 0, start < end {
                let lead = bytes[start]
                let length = lead < 0x80 ? 1 : lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
                if start + length > end { end = start }
            }
            return Data(bytes[..<end])
        }
        let units = (bytes.count - 2) / 2
        func unit(_ index: Int) -> UInt16 {
            let first = UInt16(bytes[2 + 2 * index]), second = UInt16(bytes[3 + 2 * index])
            return encoding == .utf16LittleEndian ? first | second << 8 : first << 8 | second
        }
        var end = units
        if let newline = (0..<units).last(where: { unit($0) == 10 }) { end = newline + 1 }
        else if end > 0, (0xD800...0xDBFF).contains(unit(end - 1)) { end -= 1 }
        return Data(bytes[..<(2 + 2 * end)])
    }

    static func digest(_ data: Data) -> String { WorkspaceFileReplacement.digest(data) }

    static func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
        in workspace: URL) throws -> WorkspaceFileDocument {
        let isOutside = WorkspaceFileLocation(relativePath: path).isOutsideWorkspace
        let root: URL
        let file: URL
        let relativeName: String
        if isOutside {
            let raw = URL(filePath: path).standardizedFileURL
            guard let permitted = WorkspaceFileEditPolicy.permittedOutsideLocation(of: raw) else {
                throw WorkspaceFileError.outsideWorkspace
            }
            root = permitted.root
            relativeName = permitted.relativePath
            file = root.appending(path: relativeName).standardizedFileURL
            guard file.resolvingSymlinksInPath() == file else { throw WorkspaceFileError.outsideWorkspace }
        } else {
            root = workspace.standardizedFileURL.resolvingSymlinksInPath()
            file = root.appending(path: path).standardizedFileURL
            let verified = try WorkspaceFileLocation.resolve(file, in: root)
            guard verified.relativePath == path, file.resolvingSymlinksInPath() == file else { throw WorkspaceFileError.outsideWorkspace }
            relativeName = path
        }
        #if os(Windows)
        try WindowsFileOpening.checkIsFile(file)
        guard FileManager.default.isWritableFile(atPath: file.path) else { throw WindowsFileOpening.refusal(toChange: file) }
        #else
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw WorkspaceFileError.notAFile }
        #endif
        guard FileManager.default.isWritableFile(atPath: file.path), let data = encoding.data(text) else { throw WorkspaceFileError.notWritable }
        guard data.count <= editableBytes else { throw WorkspaceFileError.tooLarge }
        try WorkspaceFileReplacement.replace(path: relativeName, in: root, with: data, expectedDigest: expectedDigest,
            maximumBytes: editableBytes)
        let saved = try read(.init(relativePath: path), in: workspace)
        guard saved.sourceDigest == digest(data) else { throw WorkspaceFileError.changedOnDisk }
        return saved
    }

    static func saveAllowingCreation(path: String, text: String, encoding: WorkspaceFileEncoding,
        in workspace: URL) throws -> WorkspaceFileDocument {
        let isOutside = WorkspaceFileLocation(relativePath: path).isOutsideWorkspace
        let root: URL
        let relativeName: String
        if isOutside {
            let raw = URL(filePath: path).standardizedFileURL
            guard let permitted = WorkspaceFileEditPolicy.permittedOutsideLocation(of: raw) else {
                throw WorkspaceFileError.outsideWorkspace
            }
            root = permitted.root
            relativeName = permitted.relativePath
        } else {
            root = workspace.standardizedFileURL.resolvingSymlinksInPath()
            let parts = path.split(separator: "/").map(String.init)
            guard !parts.isEmpty,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") }) else {
                throw WorkspaceFileError.outsideWorkspace
            }
            let target = root.appending(path: parts.joined(separator: "/")).standardizedFileURL
            let resolved = WorkspaceFileEditPolicy.resolveDeepestExisting(target)
            guard let verified = PathRules.current.relativePath(of: resolved, in: root), !verified.isEmpty else {
                throw WorkspaceFileError.outsideWorkspace
            }
            relativeName = parts.joined(separator: "/")
        }
        guard let data = encoding.data(text) else { throw WorkspaceFileError.notWritable }
        guard data.count <= editableBytes else { throw WorkspaceFileError.tooLarge }
        try WorkspaceFileReplacement.create(path: relativeName, in: root, with: data, maximumBytes: editableBytes)
        let saved = try read(.init(relativePath: path), in: workspace)
        guard saved.sourceDigest == digest(data) else { throw WorkspaceFileError.changedOnDisk }
        return saved
    }
}
