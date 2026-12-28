import Foundation
import YardletRemote

struct RemoteMarkdownDocument: Equatable, Sendable {
    let path: String
    let workspace: URL?

    func link(_ link: URL) -> URL? {
        guard let place = RemoteFileReference.location(link) else { return link }
        guard let file = RemoteFileReference.path(place.relativePath, beside: path, in: workspace) else { return nil }
        return RemoteFileReference.link(to: WorkspaceFileLocation(relativePath: file, line: place.line, column: place.column))
    }
}

enum RemoteFileReference {
    static func location(_ link: URL) -> WorkspaceFileLocation? {
        if let path = RemoteConversationFileLink.path(link) { return WorkspaceFileLocation(relativePath: path) }
        guard let file = file(link) else { return nil }
        var path = file.path(percentEncoded: false)
        var line: Int?, column: Int?
        if let match = file.fragment?.wholeMatch(of: /L?([0-9]+)(?:C([0-9]+))?(?:-L?[0-9]+)?/) {
            (line, column) = (Int(match.1), match.2.flatMap { Int($0) })
        } else if let written = TranscriptFileReference.split(path) {
            (path, line, column) = (written.path, written.line, written.column)
        }
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty else { return nil }
        return WorkspaceFileLocation(relativePath: written(path), line: line, column: column)
    }

    static func link(to place: WorkspaceFileLocation) -> URL? {
        var link = URLComponents()
        if isOnADrive(place.relativePath) {
            link.scheme = "file"
            link.host = ""
            link.path = "/" + place.relativePath.replacingOccurrences(of: "\\", with: "/")
        } else {
            link.path = place.relativePath
        }
        link.fragment = place.line.map { "L\($0)" + (place.column.map { "C\($0)" } ?? "") }
        return link.url
    }

    static func pagePath(_ link: URL) -> String? {
        guard let place = location(link), place.line == nil, isPage(place.relativePath) else { return nil }
        return place.relativePath
    }

    static func isPage(_ path: String) -> Bool {
        !path.hasPrefix("~") && WorkspaceFileLocation.webPageExtensions.contains(URL(filePath: path).pathExtension.lowercased())
    }

    static func page(_ path: String, in folder: URL?) -> URL? {
        guard isPage(path), let path = hostPath(path, in: folder) else { return nil }
        var page = URLComponents()
        page.scheme = "file"
        page.host = ""
        page.path = isOnADrive(path) ? "/" + path.replacingOccurrences(of: "\\", with: "/") : path
        return page.url
    }

    static func links(in text: AttributedString, of document: RemoteMarkdownDocument? = nil) -> AttributedString {
        var result = text
        for run in text.runs {
            let named = run.link.flatMap { TranscriptFileReference.named($0, in: nil) }
            if let document, let link = named ?? run.link {
                result[run.range].link = document.link(link)
                continue
            }
            if let named {
                result[run.range].link = named
                continue
            }
            guard let link = run.link, isOnADrive(link), let file = file(link) else { continue }
            result[run.range].link = file
        }
        return result
    }

    static func path(_ path: String, in folder: URL?) -> String {
        let rules = isOnADrive(path) ? PathRules.windows : .posix
        guard let folder, let relative = rules.relativePath(of: path, in: written(folder.path(percentEncoded: false))),
              !relative.isEmpty else { return path }
        return relative
    }

    static func path(_ path: String, beside document: String, in folder: URL?) -> String? {
        guard !isAbsolute(path), !path.hasPrefix("~") else { return self.path(path, in: folder) }
        let near = Array(names(document).dropLast())
        if let found = joined(path, to: near) { return self.path(found, in: folder) }
        guard !isAbsolute(document) else { return nil }
        return hostPath((near + [path]).joined(separator: "/"), in: folder).map { self.path($0, in: folder) }
    }

    static func isAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") || isOnADrive(path) || PathRules.current.isAbsolute(path)
    }

    static func hostPath(_ path: String, in folder: URL?) -> String? {
        if isAbsolute(path) || path.hasPrefix("~") { return path }
        guard let folder else { return nil }
        return joined(path, to: names(written(folder.path(percentEncoded: false))))
    }

    static func listedFolder(_ path: String, in index: WorkspaceFileIndex, of workspace: URL?) -> String? {
        let place = names(self.path(hostPath(path, in: workspace) ?? path, in: workspace)).filter { $0 != "." }
        if let workspace, place == names(written(workspace.path(percentEncoded: false))) { return index.paths.isEmpty ? nil : "" }
        guard let start = place.isEmpty ? nil : place.joined(separator: "/") + "/",
              let listed = index.paths.first(where: { $0.hasPrefix(start) }) else { return nil }
        return listed.split(separator: "/", omittingEmptySubsequences: false).prefix(place.count).joined(separator: "/") + "/"
    }

    private static func names(_ path: String) -> [String] {
        var names = (isOnADrive(path) ? PathRules.windows : .posix).names(path)
        while names.count > 1, names.last == "" { names.removeLast() }
        return names
    }

    private static func joined(_ path: String, to folder: [String]) -> String? {
        let isWindows = folder.first?.wholeMatch(of: /[A-Za-z]:/) != nil
        var names = folder
        for name in (isWindows ? PathRules.windows : .posix).names(path) where !name.isEmpty && name != "." {
            if name != ".." {
                names.append(name)
            } else if names.isEmpty || names == [""] || isWindows && names.count == 1 {
                return nil
            } else {
                names.removeLast()
            }
        }
        return names.joined(separator: isWindows ? "\\" : "/")
    }

    static func rules(of path: String) -> PathRules {
        isOnADrive(path.hasPrefix("/") ? String(path.dropFirst()) : path) ? .windows : .posix
    }

    static func folder(_ path: String) -> URL {
        URL(filePath: isOnADrive(path) && !PathRules.current.isWindows ? "/" + path : path)
    }

    static func file(_ link: URL) -> URL? {
        if isOnADrive(link) { return URL(string: "file:///" + link.absoluteString) }
        guard link.scheme == nil || link.isFileURL, ["", "localhost"].contains(link.host() ?? "") else { return nil }
        return link
    }

    private static func written(_ path: String) -> String {
        path.hasPrefix("/") && isOnADrive(String(path.dropFirst())) ? PathRules.windows.nativePath(path) : path
    }

    private static func isOnADrive(_ link: URL) -> Bool {
        link.scheme?.count == 1 && link.absoluteString.removingPercentEncoding.map(isOnADrive) == true
    }

    static func isOnADrive(_ path: String) -> Bool {
        path.wholeMatch(of: /[A-Za-z]:[\/\\].*/) != nil
    }
}
