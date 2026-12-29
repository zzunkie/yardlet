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
}

enum NoteLibraryError: LocalizedError, Equatable {
    case notANote, changedOnDisk, missing, tooLarge

    var errorDescription: String? {
        switch self {
        case .notANote: L10n.string("This note is not a Markdown file in the notes folder.")
        case .changedOnDisk: L10n.string("This note changed in another app.")
        case .missing: L10n.string("This note was moved or deleted in another app.")
        case .tooLarge: L10n.string("This note is too large to open here.")
        }
    }
}

struct NoteLibrary: Sendable {
    static let searchLimit = 8_192

    let folder: URL
    var trash: @Sendable (URL) throws -> Void = { try Trash.move($0) }

    func list() -> [NoteSummary] {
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
    }

    func read(_ name: String) throws -> NoteFile {
        let url = try fileURL(name)
        guard let modified = regularFileDate(name) else { throw NoteLibraryError.missing }
        let data = try Data(contentsOf: url)
        guard data.count <= WorkspaceFileService.editableBytes else { throw NoteLibraryError.tooLarge }
        return NoteFile(name: name, text: String(decoding: data, as: UTF8.self),
                        digest: WorkspaceFileReplacement.digest(data), modified: modified)
    }

    func digest(of name: String) -> String? {
        guard let url = try? fileURL(name), regularFileDate(name) != nil, let data = try? Data(contentsOf: url) else { return nil }
        return WorkspaceFileReplacement.digest(data)
    }

    func create(_ text: String, avoiding reserved: Set<String> = []) throws -> NoteFile {
        let fileManager = FileManager.default
        try makeFolder(fileManager)
        let taken = Set((try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).union(reserved)
        let data = Data(text.utf8)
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

    func save(_ name: String, text: String, expectedDigest: String) throws -> NoteFile {
        _ = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        do {
            _ = try WorkspaceFileService.save(path: name, text: text, expectedDigest: expectedDigest, encoding: .utf8,
                                              in: folder)
        } catch WorkspaceFileError.changedOnDisk {
            throw NoteLibraryError.changedOnDisk
        } catch WorkspaceFileError.tooLarge {
            throw NoteLibraryError.tooLarge
        }
        return try read(name)
    }

    func replace(_ name: String, with text: String, avoiding reserved: Set<String> = []) throws -> NoteFile {
        guard let current = digest(of: name) else {
            return try create(text, avoiding: reserved)
        }
        return try save(name, text: text, expectedDigest: current)
    }

    func rename(_ name: String, toTitle title: String, avoiding reserved: Set<String> = []) throws -> String {
        let source = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        let fileManager = FileManager.default
        let taken = Set((try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).union(reserved)
        let next = NoteTitle.fileName(for: title, taken: taken, keeping: name)
        guard next != name else { return name }
        let target = try fileURL(next)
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
        return next
    }

    func moveToTrash(_ name: String) throws {
        let url = try fileURL(name)
        guard regularFileDate(name) != nil else { throw NoteLibraryError.missing }
        try trash(url)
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
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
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
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard isFolderSafe(fileManager) else { throw NoteLibraryError.notANote }
    }

    private func isFolderSafe(_ fileManager: FileManager) -> Bool {
        NoteFolder.itemType(at: folder, fileManager: fileManager) == .typeDirectory
    }

    private func regularFileDate(_ name: String) -> Date? {
        guard let url = try? fileURL(name),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.modificationDate] as? Date ?? .distantPast
    }

    private func head(of name: String) -> String {
        guard let url = try? fileURL(name), let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: Self.searchLimit)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
