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
        guard (1...64).contains(name.count), let first = name.first, first.isASCII, first.isLetter || first.isNumber else {
            return false
        }
        return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
            && !name.contains("..")
    }

    func folder(of profile: String) throws -> URL {
        guard Self.isProfileName(profile) else { throw PersonalAgentFailure.memoryRefused }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let profiles = resolvedRoot.appending(path: "profiles", directoryHint: .isDirectory)
        let folder = profiles.appending(path: profile, directoryHint: .isDirectory)
        for step in [profiles, folder] {
            guard try Self.kind(of: step) == .typeDirectory else { throw PersonalAgentFailure.memoryRefused }
        }
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            == folder.standardizedFileURL.path(percentEncoded: false) else { throw PersonalAgentFailure.memoryRefused }
        return folder
    }

    func isProfileFolder(_ path: String, named profile: String) -> Bool {
        guard path.hasPrefix("/"), let folder = try? folder(of: profile) else { return false }
        let listed = URL(filePath: path, directoryHint: .isDirectory).resolvingSymlinksInPath().standardizedFileURL
        return listed.path(percentEncoded: false) == folder.path(percentEncoded: false)
    }

    static func kind(of url: URL) throws -> FileAttributeType? {
        do {
            var path = url.path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            return attributes[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            if (error as NSError).domain == NSPOSIXErrorDomain, (error as NSError).code == Int(ENOENT) { return nil }
            throw error
        }
    }
}

struct HermesMemoryFiles: Sendable {
    static let byteLimit = 256 * 1024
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

    func location(of kind: PersonalAgentMemoryFile.Kind, profile: String) throws -> URL {
        var url = try folders.folder(of: profile)
        let parts = Self.relativePath(kind)
        for part in parts.dropLast() {
            url = url.appending(path: part, directoryHint: .isDirectory)
            switch try HermesProfileFolders.kind(of: url) {
            case .typeDirectory?, nil: continue
            default: throw PersonalAgentFailure.memoryRefused
            }
        }
        url = url.appending(path: parts[parts.count - 1], directoryHint: .notDirectory)
        switch try HermesProfileFolders.kind(of: url) {
        case .typeRegular?, nil: return url
        default: throw PersonalAgentFailure.memoryRefused
        }
    }

    func read(_ kind: PersonalAgentMemoryFile.Kind, profile: String) throws -> PersonalAgentMemoryFile {
        let url = try location(of: kind, profile: profile)
        guard try HermesProfileFolders.kind(of: url) != nil else {
            return PersonalAgentMemoryFile(kind: kind, text: "", revision: Self.revision(nil),
                                           characterLimit: Self.characterLimit(kind))
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.byteLimit, let text = String(data: data, encoding: .utf8) else {
            throw PersonalAgentFailure.fileTooLarge
        }
        return PersonalAgentMemoryFile(kind: kind, text: text, revision: Self.revision(data),
                                       characterLimit: Self.characterLimit(kind))
    }

    func readAll(profile: String) throws -> [PersonalAgentMemoryFile] {
        try PersonalAgentMemoryFile.Kind.allCases.map { try read($0, profile: profile) }
    }

    func write(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
               profile: String) throws -> PersonalAgentMemoryFile {
        let data = Data(text.utf8)
        guard data.count <= Self.byteLimit else { throw PersonalAgentFailure.fileTooLarge }
        guard try read(kind, profile: profile).revision == revision else { throw PersonalAgentFailure.memoryChanged }
        let url = try location(of: kind, profile: profile)
        let folder = url.deletingLastPathComponent()
        if try HermesProfileFolders.kind(of: folder) == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        guard try HermesProfileFolders.kind(of: folder) == .typeDirectory,
              try location(of: kind, profile: profile) == url else { throw PersonalAgentFailure.memoryRefused }
        try data.write(to: url, options: [.atomic])
        return PersonalAgentMemoryFile(kind: kind, text: text, revision: Self.revision(data),
                                       characterLimit: Self.characterLimit(kind))
    }

    static func revision(_ data: Data?) -> String {
        guard let data else { return "absent" }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "\(data.count)-" + String(hash, radix: 16)
    }
}
