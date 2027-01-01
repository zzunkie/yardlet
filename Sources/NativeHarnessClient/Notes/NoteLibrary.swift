import Foundation

struct NoteSummary: Identifiable, Equatable, Sendable {
    let name: String
    let title: String
    let excerpt: String
    let modified: Date
    let searchText: String

    var id: String { name }
}

struct NoteFile: Equatable, Sendable {
    let name: String
    let text: String
    let digest: String
    let modified: Date
    var letters = NoteLetters()
}

enum NoteLibraryError: LocalizedError, Equatable {
    case notANote, changedOnDisk, missing, tooLarge, unknownLetters

    var errorDescription: String? {
        switch self {
        case .notANote: L10n.string("This note is not a Markdown file in the notes folder.")
        case .changedOnDisk: L10n.string("This note changed in another app.")
        case .missing: L10n.string("This note was moved or deleted in another app.")
        case .tooLarge: L10n.string("This note is too large to open here.")
        case .unknownLetters: L10n.string("This file is not UTF-8 text, so Yardlet does not open it.")
        }
    }
}

struct NoteLibrary: Sendable {
    enum Look: Equatable, Sendable { case missing, unreadable, digest(String) }

    static let searchLimit = 8_192

    let folder: URL
    var trash: @Sendable (URL) throws -> Void = { try Trash.move($0) }

    var mark: NoteFolderMark {
#if os(Windows)
        NoteFolderMark(files: (WindowsNoteFiles.entries(in: folder) ?? []).filter { NoteTitle.isNoteName($0.name) })
#else
        guard isFolderSafe(.default) else { return NoteFolderMark() }
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder.path(percentEncoded: false))
        return NoteFolderMark(date: attributes?[.modificationDate] as? Date)
#endif
    }

    func list() -> [NoteSummary] {
#if os(Windows)
        guard isFolderSafe(.default) else { return [] }
        return (WindowsNoteFiles.entries(in: folder) ?? []).filter { $0.type == .typeRegular && NoteTitle.isNoteName($0.name) }
            .map(Self.summary(in: folder))
            .sorted { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
#else
        let fileManager = FileManager.default
        guard isFolderSafe(fileManager),
              let names = try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return [] }
        return names.compactMap { name in
            guard NoteTitle.isNoteName(name), let modified = regularFileDate(name) else { return nil }
            let text = head(of: name)
            return NoteSummary(name: name, title: NoteTitle.shownTitle(of: text), excerpt: NoteTitle.excerpt(of: text),
                               modified: modified, searchText: text)
        }
        .sorted { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
#endif
    }

#if os(Windows)
    private static func summary(in folder: URL) -> (WindowsNoteFiles.Entry) -> NoteSummary {
        { entry in
            let url = folder.appending(path: entry.name, directoryHint: .notDirectory)
            guard !entry.isInCloud, let read = try? WindowsFileOpening.read(url, inside: nil, atMost: { _ in searchLimit }) else {
                let title = NoteTitle.ofFile(entry.name)
                return NoteSummary(name: entry.name, title: title, excerpt: "", modified: entry.modified, searchText: title)
            }
            let text = NoteLetters.beginning(read.data, isCut: read.size > read.data.count)
            return NoteSummary(name: entry.name, title: NoteTitle.shownTitle(of: text), excerpt: NoteTitle.excerpt(of: text),
                               modified: entry.modified, searchText: text)
        }
    }
#endif

    func read(_ name: String) throws -> NoteFile {
        let url = try fileURL(name)
        guard let modified = regularFileDate(name) else { throw NoteLibraryError.missing }
        let data = try StateFile.patiently { try Self.contents(of: url) }
        guard data.count <= WorkspaceFileService.editableBytes else { throw NoteLibraryError.tooLarge }
        guard let (text, letters) = NoteLetters.read(data) else { throw NoteLibraryError.unknownLetters }
        return NoteFile(name: name, text: text, digest: WorkspaceFileReplacement.digest(data), modified: modified,
                        letters: letters)
    }

    private static func contents(of url: URL) throws -> Data {
#if os(Windows)
        try WindowsFileOpening.read(url, inside: nil) { _ in WorkspaceFileService.editableBytes + 1 }.data
#else
        try Data(contentsOf: url)
#endif
    }

    func look(at name: String) -> Look {
        guard let url = try? fileURL(name), regularFileDate(name) != nil else { return .missing }
        guard let data = try? Self.contents(of: url) else { return PathRules.current.isWindows ? .unreadable : .missing }
        return .digest(WorkspaceFileReplacement.digest(data))
    }

    func digest(of name: String) -> String? {
        if case let .digest(digest) = look(at: name) { digest } else { nil }
    }

    func create(_ text: String, avoiding reserved: Set<String> = [], letters: NoteLetters = NoteLetters()) throws -> NoteFile {
        let fileManager = FileManager.default
        try makeFolder(fileManager)
        let taken = Set((try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).union(reserved)
        guard let data = letters.data(text) else { throw NoteLibraryError.unknownLetters }
        var name = NoteTitle.fileName(for: NoteTitle.title(of: text), taken: taken)
        var attempt = taken
        while true {
            let url = try fileURL(name)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                break
            } catch where fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
                attempt.insert(name)
                name = NoteTitle.fileName(for: NoteTitle.title(of: text), taken: attempt)
            }
        }
        return try read(name)
    }

    func save(_ name: String, text: String, expectedDigest: String,
              letters: NoteLetters = NoteLetters()) throws -> NoteFile {
        _ = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        do {
            _ = try WorkspaceFileService.save(path: name, text: letters.written(text), expectedDigest: expectedDigest,
                                              encoding: letters.encoding, in: folder)
        } catch WorkspaceFileError.changedOnDisk {
            throw NoteLibraryError.changedOnDisk
        } catch WorkspaceFileError.tooLarge {
            throw NoteLibraryError.tooLarge
        }
        return try read(name)
    }

    func replace(_ name: String, with text: String, avoiding reserved: Set<String> = [],
                 letters: NoteLetters = NoteLetters()) throws -> NoteFile {
        switch look(at: name) {
        case .missing: try create(text, avoiding: reserved, letters: letters)
        case .unreadable: try save(name, text: text, expectedDigest: read(name).digest, letters: letters)
        case let .digest(current): try save(name, text: text, expectedDigest: current, letters: letters)
        }
    }

    func rename(_ name: String, toTitle title: String, avoiding reserved: Set<String> = []) throws -> String {
        let source = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        let fileManager = FileManager.default
        let taken = Set((try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).union(reserved)
        let next = NoteTitle.fileName(for: title, taken: taken, keeping: name)
        guard next != name else { return name }
        let target = try fileURL(next)
#if os(Windows)
        try WindowsNoteFiles.move(source, to: target)
#else
        if NoteTitle.folded(next) == NoteTitle.folded(name) {
            let step = try fileURL(".yardlet-rename-\(UUID().uuidString).md", allowsHidden: true)
            try fileManager.moveItem(at: source, to: step)
            do {
                try fileManager.moveItem(at: step, to: target)
            } catch {
                try? fileManager.moveItem(at: step, to: source)
                throw error
            }
        } else {
            try fileManager.moveItem(at: source, to: target)
        }
#endif
        return next
    }

    func moveToTrash(_ name: String) throws {
        let url = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        try StateFile.patiently { try trash(url) }
    }

    static let imageFolder = "Images"
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp"]

    func addImage(from source: URL) throws -> String {
        let fileExtension = source.pathExtension.lowercased()
        guard Self.imageExtensions.contains(fileExtension) else { throw NoteLibraryError.notANote }
        let fileManager = FileManager.default
        try makeFolder(fileManager)
        let images = folder.appending(path: Self.imageFolder, directoryHint: .isDirectory)
        if NoteFolder.itemType(at: images, fileManager: fileManager) == nil {
            try fileManager.createDirectory(at: images, withIntermediateDirectories: false)
        }
        guard NoteFolder.itemType(at: images, fileManager: fileManager) == .typeDirectory else { throw NoteLibraryError.notANote }
        let taken = Set(((try? fileManager.contentsOfDirectory(atPath: images.path(percentEncoded: false))) ?? []).map(NoteTitle.folded))
        let stem = NoteTitle.fileStem(for: source.deletingPathExtension().lastPathComponent)
        var number = 1
        while true {
            let name = (number == 1 ? stem : "\(stem) \(number)") + "." + fileExtension
            if !taken.contains(NoteTitle.folded(name)) {
                try fileManager.copyItem(at: source, to: images.appending(path: name, directoryHint: .notDirectory))
                return Self.imageFolder + "/" + name
            }
            number += 1
        }
    }

    func imageURL(_ reference: String) -> URL? {
        guard isFolderSafe(.default), let decoded = reference.removingPercentEncoding, !decoded.contains("\\") else { return nil }
        let parts = decoded.split(separator: "/").map(String.init)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && NoteTitle.isPlain($0) }),
              parts.count == 1 || parts[0] == Self.imageFolder,
              Self.imageExtensions.contains((parts.last! as NSString).pathExtension.lowercased()) else { return nil }
        let url = parts.reduce(folder) { $0.appending(path: $1) }.standardizedFileURL
        let resolved = url.resolvingSymlinksInPath()
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard NoteFolder.components(of: resolved).starts(with: NoteFolder.components(of: root)),
              parts.count == 1 || NoteFolder.itemType(at: folder.appending(path: Self.imageFolder)) == .typeDirectory,
              NoteFolder.itemType(at: url) == .typeRegular else { return nil }
        return url
    }

    func fileURL(_ name: String, allowsHidden: Bool = false) throws -> URL {
        guard allowsHidden ? !name.contains("/") && !name.contains("\\") && name != ".." : NoteTitle.isNoteName(name) else {
            throw NoteLibraryError.notANote
        }
        switch NoteFolder.itemType(at: folder) {
        case .typeDirectory?: break
        case nil: throw NoteLibraryError.missing
        default: throw NoteLibraryError.notANote
        }
        let url = folder.appending(path: name, directoryHint: .notDirectory).standardizedFileURL
        guard url.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
                == folder.standardizedFileURL.path(percentEncoded: false) else { throw NoteLibraryError.notANote }
        return url
    }

    private func makeFolder(_ fileManager: FileManager) throws {
        if NoteFolder.itemType(at: folder, fileManager: fileManager) == nil {
            do { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
                let root = folder.deletingLastPathComponent()
                throw Project.isSamePath(root, ChatWorkspaces.yardletRoot())
                    ? ChatWorkspaces.refusal(error, in: root, fileManager: fileManager) : error
            }
        }
        guard isFolderSafe(fileManager) else { throw NoteLibraryError.notANote }
    }

    private func isFolderSafe(_ fileManager: FileManager) -> Bool {
        NoteFolder.itemType(at: folder, fileManager: fileManager) == .typeDirectory
    }

    private func regularFileDate(_ name: String) -> Date? {
#if os(Windows)
        guard let url = try? fileURL(name), let entry = WindowsNoteFiles.entry(at: url), entry.type == .typeRegular else { return nil }
        return entry.modified
#else
        guard let url = try? fileURL(name),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.modificationDate] as? Date ?? .distantPast
#endif
    }

#if !os(Windows)
    private func head(of name: String) -> String {
        guard let url = try? fileURL(name), let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: Self.searchLimit)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
#endif
}
