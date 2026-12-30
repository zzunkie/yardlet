import Foundation

public struct PathRules: Equatable, Sendable {
    public let isWindows: Bool
    public let comparesBytes: Bool

    init(isWindows: Bool, comparesBytes: Bool = false) {
        self.isWindows = isWindows
        self.comparesBytes = comparesBytes
    }

    public static let posix = PathRules(isWindows: false)
    public static let windows = PathRules(isWindows: true)

    public static let current: PathRules = {
        #if os(Windows)
        return .windows
        #else
        return .posix
        #endif
    }()

    public var comparingBytes: PathRules { PathRules(isWindows: isWindows, comparesBytes: true) }

    public func isAbsolute(_ path: String) -> Bool {
        parsed(path) != nil
    }

    public func isNetworkOrDevice(_ path: String) -> Bool {
        guard isWindows, let first = path.unicodeScalars.first, isSeparator(first) else { return false }
        let names = names(path)
        return names.count > 2 && (names[1].isEmpty || names[1] == "??")
    }

    public func isRelative(_ path: String) -> Bool {
        var scalars = path.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return true }
        guard !isSeparator(first) else { return false }
        return !(isWindows && first.isASCII && first.properties.isAlphabetic && scalars.next() == ":")
    }

    public func names(_ path: String) -> [String] {
        path.unicodeScalars.split(omittingEmptySubsequences: false, whereSeparator: isSeparator)
            .map { String(Substring($0)) }
    }

    public func relativePath(of path: String, in folder: String) -> String? {
        guard !(isWindows && names(path).contains(where: Self.isReadAsAnotherNameOnWindows)) else { return nil }
        guard let path = parsed(path), let folder = parsed(folder),
              path.root.count == folder.root.count, zip(path.root, folder.root).allSatisfy(same),
              path.names.count >= folder.names.count, zip(path.names, folder.names).allSatisfy(same) else { return nil }
        return path.names.dropFirst(folder.names.count).joined(separator: "/")
    }

    public func key(_ path: String) -> String {
        guard isWindows else { return path }
        guard let parsed = parsed(path) else {
            return names(path).map(Self.foldedName).joined(separator: "/")
        }
        return (parsed.root + parsed.names).map(Self.foldedName).joined(separator: "/")
    }

    public func isInside(_ path: String, folder: String) -> Bool {
        relativePath(of: path, in: folder) != nil
    }

    public func isStrictlyInside(_ path: String, folder: String) -> Bool {
        relativePath(of: path, in: folder).map { !$0.isEmpty } ?? false
    }

    public func relativePath(of url: URL, in folder: URL) -> String? {
        relativePath(of: path(of: url), in: path(of: folder))
    }

    public func isInside(_ url: URL, folder: URL) -> Bool {
        relativePath(of: url, in: folder) != nil
    }

    public func isStrictlyInside(_ url: URL, folder: URL) -> Bool {
        relativePath(of: url, in: folder).map { !$0.isEmpty } ?? false
    }

    public func parent(of path: String) -> String? {
        guard let parsed = parsed(path), !parsed.names.isEmpty else { return nil }
        let root = parsed.root.count == 3 ? "//\(parsed.root[1])/\(parsed.root[2])" : parsed.root.joined(separator: "/")
        return root + "/" + parsed.names.dropLast().joined(separator: "/")
    }

    public func path(of url: URL) -> String {
        withHost(url.path(percentEncoded: false), of: url)
    }

    public func shownPath(of url: URL) -> String {
        let path = withHost(url.path, of: url)
        return isWindows && path.count > 2 && path.hasPrefix("//") ? withoutTrailingSlash(path) : path
    }

    private func withHost(_ path: String, of url: URL) -> String {
        guard isWindows, let host = url.host(percentEncoded: false), !host.isEmpty,
              host.lowercased() != "localhost" else { return path }
        return "//" + host + path
    }

    public func nativePath(of url: URL) -> String {
        nativePath(path(of: url))
    }

    public static func written(_ path: String) -> String {
        windows.startsWithSlashAndDrive(Array(path.unicodeScalars.prefix(4))) ? windows.nativePath(path) : path
    }

    private func startsWithSlashAndDrive(_ scalars: [Unicode.Scalar]) -> Bool {
        scalars.count >= 3 && scalars[0] == "/" && Self.isDrive(String(String.UnicodeScalarView(scalars[1...2])))
            && (scalars.count == 3 || isSeparator(scalars[3]))
    }

    public func nativePath(_ path: String) -> String {
        guard isWindows else { return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        let backslash: Unicode.Scalar = "\\"
        var scalars = Array(path.unicodeScalars)
        if startsWithSlashAndDrive(scalars) { scalars.removeFirst() }
        var written = String(String.UnicodeScalarView(scalars.map { isSeparator($0) ? backslash : $0 }))
        if written.count > 1, written.hasSuffix("\\"), !Self.isDrive(String(written.dropLast())) { written.removeLast() }
        return written
    }

    public func url(for path: String, in folder: URL, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        if isAbsolute(path) { return URL(filePath: path, directoryHint: directoryHint) }
        return folder.appending(path: isWindows ? path.replacingOccurrences(of: "\\", with: "/") : path,
                                directoryHint: directoryHint)
    }

    public func standardized(_ url: URL) -> URL {
        guard isWindows, url.isFileURL else { return url.standardizedFileURL }
        let path = path(of: url.absoluteURL)
        if let place = placeOfItsOwn(path) {
            return URL(filePath: place, directoryHint: url.hasDirectoryPath || place.hasSuffix("/") ? .isDirectory : .notDirectory)
        }
        return isNetworkOrDevice(path) ? url : url.standardizedFileURL
    }

    public func resolvingLinks(_ url: URL) -> URL {
#if os(Windows)
        let written = path(of: url.absoluteURL)
        if isWindows, url.isFileURL, placeOfItsOwn(written) != nil || WindowsScopedFolder.isOnMappedDrive(written) {
            guard let final = WindowsScopedFolder.finalPath(of: nativePath(written)) else { return standardized(url) }
            return standardized(URL(filePath: final, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory))
        }
#endif
        return url.resolvingSymlinksInPath()
    }

    public func placeOfItsOwn(_ path: String) -> String? {
        guard isWindows, let (root, names) = parsed(path) else { return nil }
        if root.count == 3 { return "//" + (root.dropFirst() + names).joined(separator: "/") }
        guard root.count == 1, names.isEmpty || isNetworkOrDevice(path) else { return nil }
        return root[0] + "/" + names.joined(separator: "/")
    }

    public func withoutTrailingSlash(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        if isWindows, let (root, names) = parsed(path), root.count == 1, names.isEmpty { return path }
        return String(path.dropLast())
    }

    private func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || (isWindows && scalar == "\\")
    }

    private func parsed(_ path: String) -> (root: [String], names: [String])? {
        let pieces = names(path)
        guard isWindows else {
            guard pieces.count > 1, pieces[0].isEmpty else { return nil }
            return ([], Self.lexical(pieces.dropFirst()))
        }
        guard pieces.count > 1 else { return nil }
        if Self.isDrive(pieces[0]) { return ([pieces[0]], Self.lexical(pieces.dropFirst())) }
        guard pieces[0].isEmpty else { return nil }
        if !pieces[1].isEmpty {
            return Self.isDrive(pieces[1]) ? ([pieces[1]], Self.lexical(pieces.dropFirst(2))) : nil
        }
        guard pieces.count > 3, !pieces[2].isEmpty, !pieces[3].isEmpty else { return nil }
        if pieces[2] == "?" || pieces[2] == "." {
            let rest = pieces.dropFirst(3)
            if Self.isDrive(pieces[3]) { return ([pieces[3]], Self.lexical(rest.dropFirst())) }
            if Self.folded(pieces[3]) == Self.folded("UNC") {
                guard pieces.count > 5, !pieces[4].isEmpty, !pieces[5].isEmpty else { return nil }
                return (["\\\\", pieces[4], pieces[5]], Self.lexical(pieces.dropFirst(6)))
            }
            return (["\\\\" + pieces[2], pieces[3]], Self.lexical(rest.dropFirst()))
        }
        return (["\\\\", pieces[2], pieces[3]], Self.lexical(pieces.dropFirst(4)))
    }

    private static func isDrive(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        return scalars.count == 2 && scalars[0].isASCII && scalars[0].properties.isAlphabetic && scalars[1] == ":"
    }

    public static func isReadAsAnotherNameOnWindows(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        if name.hasSuffix(".") || name.hasSuffix(" ") { return true }
        var stem = name.prefix { $0 != "." && $0 != ":" }
        while stem.hasSuffix(" ") { stem.removeLast() }
        let upper = stem.uppercased()
        if ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(upper) { return true }
        guard upper.count == 4, upper.hasPrefix("COM") || upper.hasPrefix("LPT"), let digit = upper.last else { return false }
        return "123456789\u{B9}\u{B2}\u{B3}".contains(digit)
    }

    private static func lexical<Names: Sequence<String>>(_ pieces: Names) -> [String] {
        var names: [String] = []
        for piece in pieces where !piece.isEmpty && piece != "." {
            if piece == ".." {
                _ = names.popLast()
            } else {
                names.append(piece)
            }
        }
        return names
    }

    private func same(_ first: String, _ second: String) -> Bool {
        isWindows ? Self.folded(first) == Self.folded(second)
            : comparesBytes ? first.utf8.elementsEqual(second.utf8) : first == second
    }

    private static func foldedName(_ name: String) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: folded(name))
        return String(view)
    }

    private static func folded(_ name: String) -> [Unicode.Scalar] {
        name.unicodeScalars.map { scalar in
            if scalar.isASCII {
                return (0x61...0x7A).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value) - 0x20) : scalar
            }
            guard scalar.value <= 0xFFFF else { return scalar }
            let upper = scalar.properties.uppercaseMapping.unicodeScalars
            guard upper.count == 1, let single = upper.first, single.value <= 0xFFFF else { return scalar }
            return single
        }
    }
}
