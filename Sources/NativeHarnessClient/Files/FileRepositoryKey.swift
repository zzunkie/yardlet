import Foundation

struct FileRepositoryKey: Hashable, Sendable {
    let repository: String?
    let path: String
}

struct FileRepositoryResolver {
    let knownWorktrees: [String: String]
    private var checkouts: [String: Checkout?] = [:]

    private struct Checkout: Equatable {
        let folder: String
        let repository: String
    }

    init(knownWorktrees: [String: String] = [:]) {
        self.knownWorktrees = knownWorktrees
    }

    mutating func key(for path: String) -> FileRepositoryKey {
        let standardized = Self.standardized(path)
        guard let checkout = checkout(containing: Self.parent(of: standardized)) else {
            return FileRepositoryKey(repository: nil, path: standardized)
        }
        let inside = standardized == checkout.folder ? "" : String(standardized.dropFirst(checkout.folder.count + 1))
        return FileRepositoryKey(repository: checkout.repository, path: inside)
    }

    mutating func repository(of folder: String) -> String {
        let standardized = Self.standardized(folder)
        return checkout(containing: standardized)?.repository ?? standardized
    }

    private mutating func checkout(containing folder: String) -> Checkout? {
        var visited: [String] = []
        var current = folder
        var found: Checkout?
        while true {
            if let known = checkouts[current] { found = known; break }
            visited.append(current)
            if let checkout = Self.checkout(at: current, knownWorktrees: knownWorktrees) { found = checkout; break }
            let parent = Self.parent(of: current)
            if parent == current { break }
            current = parent
        }
        for folder in visited { checkouts[folder] = found }
        return found
    }

    private static func checkout(at folder: String, knownWorktrees: [String: String]) -> Checkout? {
        if let origin = knownWorktrees[folder] { return Checkout(folder: folder, repository: origin) }
        let parts = folder.split(separator: "/")
        if parts.count >= 3, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".claude" {
            return Checkout(folder: folder, repository: "/" + parts.dropLast(3).joined(separator: "/"))
        }
        let marker = folder == "/" ? "/.git" : folder + "/.git"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: marker, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return Checkout(folder: folder, repository: folder) }
        return Checkout(folder: folder, repository: mainCheckout(gitFile: marker) ?? folder)
    }

    private static func mainCheckout(gitFile: String) -> String? {
        guard let text = try? String(contentsOfFile: gitFile, encoding: .utf8),
              let line = text.split(separator: "\n").first, line.hasPrefix("gitdir:") else { return nil }
        let gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let gitURL = URL(filePath: gitdir, directoryHint: .isDirectory,
                         relativeTo: URL(filePath: parent(of: gitFile), directoryHint: .isDirectory))
        guard let common = try? String(contentsOf: gitURL.appending(path: "commondir"), encoding: .utf8) else { return nil }
        let commonURL = URL(filePath: common.trimmingCharacters(in: .whitespacesAndNewlines),
                            directoryHint: .isDirectory, relativeTo: gitURL).standardizedFileURL
        guard commonURL.lastPathComponent == ".git" else { return nil }
        return standardized(commonURL.deletingLastPathComponent().path(percentEncoded: false))
    }

    static func standardized(_ path: String) -> String {
        let value = URL(filePath: path).standardizedFileURL.path(percentEncoded: false)
        return value.count > 1 && value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
