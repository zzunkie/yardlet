import Foundation
#if os(Windows)
import WinSDK
#endif

struct FileRepositoryKey: Hashable, Sendable {
    let repository: String?
    let path: String
}

struct FileRepositoryResolver {
    let knownWorktrees: [String: String]
    private let origins: [String: String]
    private var checkouts: [String: Checkout?] = [:]

    private struct Checkout: Equatable {
        let folder: String
        let repository: String
    }

    init(knownWorktrees: [String: String] = [:]) {
        self.knownWorktrees = knownWorktrees
        origins = Dictionary(knownWorktrees.map { (PathRules.current.key(Self.standardized($0)), Self.standardized($1)) },
                             uniquingKeysWith: { first, _ in first })
    }

    mutating func key(for path: String) -> FileRepositoryKey {
        let standardized = Self.standardized(path)
        guard let checkout = checkout(containing: Self.parent(of: standardized)) else {
            return FileRepositoryKey(repository: nil, path: PathRules.current.key(standardized))
        }
        let inside = standardized == checkout.folder ? "" : String(standardized.dropFirst(checkout.folder.count + 1))
        return FileRepositoryKey(repository: PathRules.current.key(checkout.repository), path: PathRules.current.key(inside))
    }

    mutating func repository(of folder: String) -> String {
        let standardized = Self.standardized(folder)
        return PathRules.current.key(checkout(containing: standardized)?.repository ?? standardized)
    }

    private mutating func checkout(containing folder: String) -> Checkout? {
        var visited: [String] = []
        var current = folder
        var found: Checkout?
        while true {
            if let known = checkouts[current] { found = known; break }
            visited.append(current)
            if let checkout = Self.checkout(at: current, origins: origins) { found = checkout; break }
            let parent = Self.parent(of: current)
            if parent == current { break }
            current = parent
        }
        for folder in visited { checkouts[folder] = found }
        return found
    }

    private static func checkout(at folder: String, origins: [String: String]) -> Checkout? {
        if let origin = origins[PathRules.current.key(folder)] { return Checkout(folder: folder, repository: origin) }
        let parts = folder.split(separator: "/")
        if parts.count >= 3, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".claude" {
            return Checkout(folder: folder, repository: parent(of: parent(of: parent(of: folder))))
        }
        let marker = folder == "/" ? "/.git" : folder + "/.git"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: marker, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return Checkout(folder: folder, repository: folder) }
        return Checkout(folder: folder, repository: mainCheckout(gitFile: marker) ?? folder)
    }

    private static func mainCheckout(gitFile: String) -> String? {
        guard let text = try? String(contentsOfFile: gitFile, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else { return nil }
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
        let value = withLongNames(URL(filePath: path).standardizedFileURL.path(percentEncoded: false))
        return value.count > 1 && value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    private static func withLongNames(_ path: String) -> String {
#if os(Windows)
        guard !PathRules.current.isNetworkOrDevice(path) else { return path }
        var end = path.endIndex
        while let tilde = path[..<end].lastIndex(of: "~") {
            let stop = path[tilde..<end].firstIndex(of: "/") ?? end
            if let long = longName(of: String(path[..<stop])) { return long + path[stop...] }
            end = path[..<tilde].lastIndex(of: "/") ?? path.startIndex
        }
#endif
        return path
    }

#if os(Windows)
    private static func longName(of path: String) -> String? {
        let native = PathRules.current.nativePath(path)
        let size = native.withCString(encodedAs: UTF16.self) { GetLongPathNameW($0, nil, 0) }
        guard size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size))
        let count = native.withCString(encodedAs: UTF16.self) { GetLongPathNameW($0, &buffer, size) }
        guard count > 0, count < size else { return nil }
        let long = String(decoding: buffer.prefix(Int(count)), as: UTF16.self).replacingOccurrences(of: "\\", with: "/")
        return path.hasPrefix("/") ? "/" + long : long
    }
#endif

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
