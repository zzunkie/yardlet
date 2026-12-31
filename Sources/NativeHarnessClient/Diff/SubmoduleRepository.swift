import Foundation

struct SubmoduleRepository: Equatable, Sendable {
    let name: String
    let folder: URL

    static func stored(in modules: URL, named prefix: String = "") throws -> [SubmoduleRepository] {
        guard isFolder(modules) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: modules.nativePath).sorted().flatMap { name -> [SubmoduleRepository] in
            let folder = modules.appending(path: name, directoryHint: .isDirectory)
            guard isFolder(folder) else { return [] }
            guard FileManager.default.fileExists(atPath: folder.appending(path: "HEAD").nativePath) else {
                return try stored(in: folder, named: prefix + name + "/")
            }
            return try whole(named: prefix + name, in: folder)
        }
    }

    static func whole(named name: String, in folder: URL) throws -> [SubmoduleRepository] {
        try [SubmoduleRepository(name: name, folder: folder)]
            + stored(in: folder.appending(path: "modules", directoryHint: .isDirectory), named: name + "/")
    }

    static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.nativePath, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func holdsFiles(_ folder: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? []
        return names.contains { $0 != ".DS_Store" }
    }

    static func commitsMade(headSteps: String, isShallow: Bool) -> [String]? {
        let steps = headSteps.split(whereSeparator: \.isNewline).compactMap { line -> (commit: String, words: Substring)? in
            let parts = line.split(separator: " ", maxSplits: 1)
            return parts.first.map { (String($0), parts.count > 1 ? parts[1] : "") }
        }
        guard let first = steps.last else { return nil }
        var made: Set<String> = []
        var isReplaced = false
        for step in steps {
            let isMovedTo = step.words.hasPrefix("clone: from ") || step.words.hasPrefix("checkout: moving from ")
            if !isMovedTo, !isReplaced { made.insert(step.commit) }
            isReplaced = step.words.hasPrefix("commit (amend): ")
        }
        if !isShallow || !first.words.hasPrefix("clone: from ") { made.insert("HEAD") }
        return made.sorted()
    }
}
