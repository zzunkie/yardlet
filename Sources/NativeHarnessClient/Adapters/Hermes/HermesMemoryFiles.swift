import Foundation

struct HermesProfileFolders: Sendable {
    let root: URL

    static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> HermesProfileFolders {
        if let home = environment["HERMES_HOME"], home.hasPrefix("/"), !home.contains("/profiles/") {
            return HermesProfileFolders(root: URL(filePath: home, directoryHint: .isDirectory))
        }
        return HermesProfileFolders(root: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".hermes", directoryHint: .isDirectory))
    }

    static func isProfileName(_ name: String) -> Bool {
        guard (1...64).contains(name.count), let first = name.first, first.isASCII, first.isLowercase || first.isNumber else {
            return false
        }
        return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
            && !name.contains("..")
    }

    var resolvedRoot: URL { root.resolvingSymlinksInPath().standardizedFileURL }

    func isProfileFolder(_ path: String, named profile: String) -> Bool {
        guard path.hasPrefix("/"), Self.isProfileName(profile),
              ScopedFiles(root: resolvedRoot).isDirectory(["profiles", profile]) else { return false }
        let folder = resolvedRoot.appending(path: "profiles/\(profile)", directoryHint: .isDirectory)
        let listed = URL(filePath: path, directoryHint: .isDirectory).resolvingSymlinksInPath().standardizedFileURL
        return listed.path(percentEncoded: false) == folder.path(percentEncoded: false)
    }

    static func kind(of url: URL) throws -> FileAttributeType? {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        do {
            return try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            let value = error as NSError
            if value.domain == NSPOSIXErrorDomain, value.code == Int(POSIXErrorCode.ENOENT.rawValue) { return nil }
            throw error
        }
    }
}

struct HermesMemoryFiles: Sendable {
    static let byteLimit = 256 * 1024
    static let absent = "absent"
    let folders: HermesProfileFolders

    static func characterLimit(_ kind: PersonalAgentMemoryFile.Kind) -> Int? {
        switch kind {
        case .soul: nil
        case .user: 1_375
        case .memory: 2_200
        }
    }

    static func relativePath(_ kind: PersonalAgentMemoryFile.Kind) -> [String] {
        switch kind {
        case .soul: [kind.rawValue]
        case .user, .memory: ["memories", kind.rawValue]
        }
    }

    static func revision(_ data: Data?) -> String { data.map(WorkspaceFileReplacement.digest) ?? absent }

    private func components(_ kind: PersonalAgentMemoryFile.Kind, profile: String) throws -> [String] {
        guard HermesProfileFolders.isProfileName(profile) else { throw PersonalAgentFailure.memoryRefused }
        return ["profiles", profile] + Self.relativePath(kind)
    }

    private func isAbsent(_ path: [String], in root: URL) throws -> Bool {
        var url = root
        for (index, part) in path.enumerated() {
            let last = index == path.count - 1
            url = url.appending(path: part, directoryHint: last ? .notDirectory : .isDirectory)
            switch try HermesProfileFolders.kind(of: url) {
            case nil: return index >= 2
            case .typeDirectory? where !last: continue
            default: return false
            }
        }
        return false
    }

    func read(_ kind: PersonalAgentMemoryFile.Kind, profile: String) throws -> PersonalAgentMemoryFile {
        let path = try components(kind, profile: profile)
        let root = folders.resolvedRoot
        let files = ScopedFiles(root: root)
        guard files.isDirectory(["profiles", profile]) else { throw PersonalAgentFailure.memoryRefused }
        guard let file = files.openRegularFile(path) else {
            guard try isAbsent(path, in: root) else { throw PersonalAgentFailure.memoryRefused }
            return PersonalAgentMemoryFile(kind: kind, text: "", revision: Self.absent, characterLimit: Self.characterLimit(kind))
        }
        guard file.size <= Int64(Self.byteLimit) else { throw PersonalAgentFailure.fileTooLarge }
        let data = try file.read(Self.byteLimit + 1, at: 0)
        guard data.count <= Self.byteLimit else { throw PersonalAgentFailure.fileTooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw PersonalAgentFailure.memoryUnreadable }
        return PersonalAgentMemoryFile(kind: kind, text: text, revision: Self.revision(data),
                                       characterLimit: Self.characterLimit(kind))
    }

    func readAll(profile: String) throws -> [PersonalAgentMemoryFile] {
        guard HermesProfileFolders.isProfileName(profile),
              ScopedFiles(root: folders.resolvedRoot).isDirectory(["profiles", profile]) else {
            throw PersonalAgentFailure.memoryRefused
        }
        return PersonalAgentMemoryFile.Kind.allCases.map { kind in
            do { return try read(kind, profile: profile) } catch {
                var file = PersonalAgentMemoryFile(kind: kind, text: "", revision: "", characterLimit: Self.characterLimit(kind))
                file.failure = error as? PersonalAgentFailure ?? .memoryRefused
                return file
            }
        }
    }

    func write(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
               profile: String) throws -> PersonalAgentMemoryFile {
        let data = Data(text.utf8)
        guard data.count <= Self.byteLimit else { throw PersonalAgentFailure.fileTooLarge }
        let path = try components(kind, profile: profile)
        let current = try read(kind, profile: profile)
        guard current.revision == revision else { throw PersonalAgentFailure.memoryChanged }
        let root = folders.resolvedRoot
        let files = ScopedFiles(root: root)
        if current.revision == Self.absent {
            let folder = Array(path.dropLast())
            let folderURL = folder.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
            if try HermesProfileFolders.kind(of: folderURL) == nil {
                try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
            guard files.isDirectory(folder) else { throw PersonalAgentFailure.memoryRefused }
            let fileURL = folderURL.appending(path: path[path.count - 1], directoryHint: .notDirectory)
            do { try Data().write(to: fileURL, options: .withoutOverwriting) } catch {
                throw PersonalAgentFailure.memoryChanged
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
            guard files.isRegularFile(path) else { throw PersonalAgentFailure.memoryRefused }
        }
        do {
            try WorkspaceFileReplacement.replace(path: path.joined(separator: "/"), in: root, with: data,
                expectedDigest: current.revision == Self.absent ? Self.revision(Data()) : revision,
                maximumBytes: Self.byteLimit)
        } catch WorkspaceFileError.changedOnDisk {
            throw PersonalAgentFailure.memoryChanged
        } catch {
            throw PersonalAgentFailure.memoryRefused
        }
        return PersonalAgentMemoryFile(kind: kind, text: text, revision: Self.revision(data),
                                       characterLimit: Self.characterLimit(kind))
    }
}
