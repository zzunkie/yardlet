import Foundation
import YardletAgentTools

struct BrowserAgentDialogOpened: Error {}

@MainActor
final class BrowserAgentOnce {
    private var isClaimed = false

    func claim() -> Bool {
        guard !isClaimed else { return false }
        isClaimed = true
        return true
    }
}

enum BrowserAgentWorkspaceFile {
    private static func outsideFolders(retry: AgentToolFailure.Retry) -> AgentToolFailure {
        AgentToolFailure(.refused, retry: retry)
    }

    static func resolve(_ path: String, roots: [URL], mode: BrowserFileDialog.Mode) throws -> String {
        guard let primary = roots.first else {
            throw BrowserAgentToolError("This task has no project folder, so no file can be uploaded.", outsideFolders(retry: .no))
        }
        let requested = PathRules.current.url(for: path, in: primary)
        guard WorkspaceFileLocation.isHere(requested, from: roots) else {
            throw BrowserAgentToolError("\(path) is outside this task's project folders.", outsideFolders(retry: .withChanges))
        }
        let standardized = requested.standardizedFileURL
        let resolved = mode == .save
            ? standardized.deletingLastPathComponent().resolvingSymlinksInPath()
                .appending(path: standardized.lastPathComponent)
            : standardized.resolvingSymlinksInPath()
        let resolvedRoots = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard resolvedRoots.contains(where: { contains($0, resolved) }) else {
            throw BrowserAgentToolError("\(path) is outside this task's project folders.", outsideFolders(retry: .withChanges))
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolved.path(percentEncoded: false), isDirectory: &isDirectory)
        switch mode {
        case .open, .openMultiple:
            guard exists, !isDirectory.boolValue else { throw BrowserAgentToolError("\(path) is not a file.") }
        case .openFolder:
            guard exists, isDirectory.boolValue else { throw BrowserAgentToolError("\(path) is not a folder.") }
        case .save:
            var parentIsDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: resolved.deletingLastPathComponent().path(percentEncoded: false), isDirectory: &parentIsDirectory
            ), parentIsDirectory.boolValue, !isDirectory.boolValue else {
                throw BrowserAgentToolError("\(path) cannot be saved there.")
            }
        }
        return resolved.path(percentEncoded: false)
    }

    static func privateCopy(of path: String, roots: [URL], in folder: URL) throws -> String {
        let (input, name) = try openToRead(path, roots: roots)
        let place = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let copy = place.appending(path: name)
        do { try StateFile.write(Data(), to: copy, isPrivate: true) } catch {
            throw BrowserAgentToolError("Yardlet could not prepare \(name) for the upload.")
        }
        let output = try FileHandle(forWritingTo: copy)
        defer { try? output.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        return copy.path(percentEncoded: false)
    }

    private static func openToRead(_ path: String, roots: [URL]) throws -> (input: FileHandle, name: String) {
        #if os(Windows)
        for root in roots.map({ $0.standardizedFileURL.resolvingSymlinksInPath() }) {
            guard let relative = PathRules.current.relativePath(of: URL(filePath: path), in: root) else { continue }
            let parts = relative.split(separator: "/").map(String.init)
            guard let name = parts.last else { throw BrowserAgentToolError("\(path) is not a file.") }
            guard let file = ScopedFiles(root: root).openRegularFile(parts) else {
                throw BrowserAgentToolError("\(path) changed while it was being read; try again.")
            }
            return (file.handle, name)
        }
        throw BrowserAgentToolError("\(path) is outside this task's project folders.", outsideFolders(retry: .withChanges))
        #else
        guard let real = canonicalPath(path),
              roots.compactMap({ canonicalPath($0.path(percentEncoded: false)) })
                .contains(where: { contains(URL(filePath: $0), URL(filePath: real)) }) else {
            throw BrowserAgentToolError("\(path) is outside this task's project folders.", outsideFolders(retry: .withChanges))
        }
        let parts = real.split(separator: "/").map(String.init)
        guard let name = parts.last else { throw BrowserAgentToolError("\(path) is not a file.") }
        var directory = open("/", O_RDONLY | O_DIRECTORY)
        for part in parts.dropLast() where directory >= 0 {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            close(directory)
            directory = next
        }
        let source = directory >= 0 ? openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) : -1
        if directory >= 0 { close(directory) }
        guard source >= 0 else {
            throw BrowserAgentToolError("\(path) changed while it was being read; try again.")
        }
        let input = FileHandle(fileDescriptor: source, closeOnDealloc: true)
        var status = stat()
        guard fstat(source, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw BrowserAgentToolError("\(path) is not a file.")
        }
        return (input, name)
        #endif
    }

    static func checkFolder(_ path: String, roots: [URL]) throws {
        let canonicalRoots = roots.compactMap { canonicalPath($0.path(percentEncoded: false)) }.map { URL(filePath: $0) }
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw BrowserAgentToolError("\(path) could not be read.")
        }
        for case let entry as URL in entries {
            guard (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true,
                  let target = canonicalPath(entry.path(percentEncoded: false)),
                  !canonicalRoots.contains(where: { contains($0, URL(filePath: target)) }) else { continue }
            throw BrowserAgentToolError("\(path) holds a link that leads outside this task's project folders "
                + "(\(entry.lastPathComponent)), which an upload of the folder would follow. Remove the link, or "
                + "upload the folder's files themselves.", outsideFolders(retry: .withChanges))
        }
    }

    static func canonicalPath(_ path: String) -> String? {
        CanonicalPath.resolve(path)
    }

    static func realPath(ofFileAddress address: String, lookingIn folders: [URL] = []) -> String? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines).filter { !"\t\n\r".contains($0) }
        guard BrowserURLPolicy.scheme(of: value) == "file" else { return nil }
        var rest = Substring(value.dropFirst("file:".count).replacingOccurrences(of: "\\", with: "/"))
        var host = ""
        if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
            host = String(rest.prefix { $0 != "/" })
            rest = rest.dropFirst(host.count)
        }
        let encoded = String(rest.prefix { $0 != "?" && $0 != "#" })
        let path = named(encoded.removingPercentEncoding ?? encoded, on: host.removingPercentEncoding ?? host)
        guard WorkspaceFileLocation.names(aFileHere: path, from: folders) else { return path }
        let url = URL(filePath: path.hasPrefix("/") ? path : "/" + path).standardizedFileURL
        var existing = url, missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path(percentEncoded: false)), existing.pathComponents.count > 1 {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return missing.reduce(existing.resolvingSymlinksInPath()) { $0.appending(path: $1) }.path(percentEncoded: false)
    }

    private static func named(_ path: String, on host: String) -> String {
        guard PathRules.current.isWindows, !host.isEmpty, host.lowercased() != "localhost" else { return path }
        let isDrive = host.count == 2 && (host.hasSuffix(":") || host.hasSuffix("|"))
        return (isDrive ? "/" : "//") + host.replacingOccurrences(of: "|", with: ":") + path
    }

    static func isInside(_ path: String, roots: [URL]) -> Bool {
        let candidate = URL(filePath: path)
        return roots.contains { contains($0.standardizedFileURL.resolvingSymlinksInPath(), candidate) }
    }

    static func contains(_ root: URL, _ candidate: URL) -> Bool {
        PathRules.current.isInside(candidate, folder: root)
    }
}
