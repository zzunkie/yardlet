import Foundation

struct HermesProfileFolders: Sendable {
    let root: URL

    static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> HermesProfileFolders {
        let rules = PathRules.current
        if let home = environment["HERMES_HOME"], rules.isAbsolute(home),
           !rules.key(home).contains("/" + rules.key("profiles") + "/") {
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

    var resolvedRoot: URL { Self.resolved(root) }

    func isProfileFolder(_ path: String, named profile: String) -> Bool {
        let rules = PathRules.current
        guard rules.isAbsolute(path), !rules.isNetworkOrDevice(path) || rules.isNetworkOrDevice(rules.path(of: root)),
              Self.isProfileName(profile),
              ScopedFiles(root: resolvedRoot).isDirectory(["profiles", profile]) else { return false }
        let folder = resolvedRoot.appending(path: "profiles/\(profile)", directoryHint: .isDirectory)
        let listed = Self.resolved(URL(filePath: path, directoryHint: .isDirectory))
        return rules.key(rules.path(of: listed)) == rules.key(rules.path(of: folder))
    }

    private static func resolved(_ url: URL) -> URL {
        PathRules.current.standardized(PathRules.current.resolvingLinks(url))
    }

    static func kind(of url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.nativePath)[.type] as? FileAttributeType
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
        try open(kind, profile: profile).file
    }

    private func open(_ kind: PersonalAgentMemoryFile.Kind,
                      profile: String) throws -> (file: PersonalAgentMemoryFile, encoding: WorkspaceFileEncoding) {
        let path = try components(kind, profile: profile)
        let root = folders.resolvedRoot
        let files = ScopedFiles(root: root)
        guard files.isDirectory(["profiles", profile]) else { throw PersonalAgentFailure.memoryRefused }
        guard let file = files.openRegularFile(path) else {
            guard try isAbsent(path, in: root) else { throw PersonalAgentFailure.memoryRefused }
            return (PersonalAgentMemoryFile(kind: kind, text: "", revision: Self.absent,
                                            characterLimit: Self.characterLimit(kind)), .utf8)
        }
        guard file.size <= Int64(Self.byteLimit) else { throw PersonalAgentFailure.fileTooLarge }
        let data = try file.read(Self.byteLimit + 1, at: 0)
        guard data.count <= Self.byteLimit else { throw PersonalAgentFailure.fileTooLarge }
        let mark = WorkspaceFileEncoding.utf8Mark, isMarked = data.starts(with: mark)
        guard let text = String(data: isMarked ? Data(data.dropFirst(mark.count)) : data, encoding: .utf8) else {
            throw PersonalAgentFailure.memoryUnreadable
        }
        return (PersonalAgentMemoryFile(kind: kind, text: text, revision: Self.revision(data),
                                        characterLimit: Self.characterLimit(kind)), isMarked ? .utf8WithMark : .utf8)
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
        let path = try components(kind, profile: profile)
        let (current, encoding) = try open(kind, profile: profile)
        guard let data = encoding.data(text), data.count <= Self.byteLimit else { throw PersonalAgentFailure.fileTooLarge }
        guard current.revision == revision else { throw PersonalAgentFailure.memoryChanged }
        let root = folders.resolvedRoot
        let files = ScopedFiles(root: root)
        if current.revision == Self.absent, !files.createPrivateFile(path) {
            let now = try? read(kind, profile: profile)
            throw now.map { $0.revision != Self.absent } == true ? PersonalAgentFailure.memoryChanged
                : PersonalAgentFailure.memoryRefused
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
