#if os(Windows)
import Foundation
import WinSDK

extension RemoteFileReader {
    struct WindowsRoot {
        let written: String
        let final: String
    }

    struct WindowsFile {
        let item: WindowsScopedFolder.Item
        let path: String
    }

    static func windowsFinalFolder(_ path: String) -> String? {
        guard let item = WindowsScopedFolder.open(PathRules.windows.nativePath(path), directory: true, asItself: false) else {
            return nil
        }
        defer { CloseHandle(item.handle) }
        return WindowsScopedFolder.finalPath(of: item.handle)
    }

    static func windowsHolds(_ home: String, root: WindowsRoot) -> Bool {
        let rules = PathRules.windows
        return [root.written, root.final].contains { rules.isInside(home, folder: $0) }
    }

    static func windowsRoots(_ folders: [URL], home: String) -> [WindowsRoot] {
        let rules = PathRules.windows
        let homes = [home] + (windowsFinalFolder(home).map { [$0] } ?? [])
        return folders.compactMap { folder in
            let written = rules.path(of: folder)
            guard rules.isAbsolute(written), let final = windowsFinalFolder(written) else { return nil }
            let root = WindowsRoot(written: written, final: final)
            return homes.contains { windowsHolds($0, root: root) } ? nil : root
        }
    }

    static func windowsAbsolute(_ path: String, folder: String, home: String) -> String? {
        let rules = PathRules.windows
        if path == "~" { return home }
        if path.hasPrefix("~/") || path.hasPrefix("~\\") { return home + "\\" + path.dropFirst(2) }
        if rules.isAbsolute(path) { return path }
        return rules.isRelative(path) ? folder + "\\" + path : drivePath(ofShellPath: path) ?? temporaryPath(ofShellPath: path)
    }

    public static func isDrivePath(ofShell path: String) -> Bool { path.wholeMatch(of: /\/[A-Za-z]\/.*/) != nil }

    public static func drivePath(ofShellPath path: String) -> String? {
        guard let match = path.wholeMatch(of: /\/([A-Za-z])(\/.*)/), let letter = match.1.uppercased().utf8.first,
              GetLogicalDrives() & (1 << DWORD(letter - UInt8(ascii: "A"))) != 0 else { return nil }
        return "\(match.1.uppercased()):\(match.2)"
    }

    public static func isTemporaryPath(ofShell path: String) -> Bool { path == "/tmp" || path.hasPrefix("/tmp/") }

    public static func temporaryPath(ofShellPath path: String) -> String? {
        guard isTemporaryPath(ofShell: path) else { return nil }
        let folder = PathRules.windows.path(of: FileManager.default.temporaryDirectory)
        let place = (folder.hasSuffix("/") ? String(folder.dropLast()) : folder) + path.dropFirst(4)
        return FileManager.default.fileExists(atPath: place) ? place : nil
    }

    static func windowsNames(_ relative: String) -> [String] {
        relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }

    static func windowsOpened(_ item: WindowsScopedFolder.Item) -> WindowsFile? {
        guard let final = WindowsScopedFolder.finalPath(of: item.handle) else {
            CloseHandle(item.handle)
            return nil
        }
        return WindowsFile(item: item, path: WindowsScopedFolder.plainPath(final))
    }

    static func windowsUnderRoot(_ requested: String, roots: [WindowsRoot]) -> WindowsFile? {
        let rules = PathRules.windows
        for root in roots {
            guard let relative = rules.relativePath(of: requested, in: root.written)
                    ?? rules.relativePath(of: requested, in: root.final), !relative.isEmpty,
                  let item = WindowsScopedFolder(nativeRoot: root.final).open(windowsNames(relative), directory: false),
                  let file = windowsOpened(item) else { continue }
            return file
        }
        return nil
    }

    static func windowsDrive(_ path: String) -> String? {
        let names = PathRules.windows.names(path)
        let drive = names.first == "" && names.count > 2 ? names[1] : names.first
        guard let drive, names.count > 1, drive.unicodeScalars.count == 2, drive.unicodeScalars.last == ":",
              let letter = drive.unicodeScalars.first, letter.isASCII, letter.properties.isAlphabetic else { return nil }
        return drive
    }

    static func windowsPlaced(_ requested: String, withheldFrom home: String?) -> WindowsFile? {
        let rules = PathRules.windows
        guard let drive = windowsDrive(requested),
              let relative = rules.relativePath(of: requested, in: drive + "\\"), !relative.isEmpty else { return nil }
        let names = windowsNames(relative)
        guard let leaf = names.last, WindowsScopedFolder.isPlainName(leaf),
              names.dropLast().allSatisfy(WindowsScopedFolder.isPlainName) else { return nil }
        let parent = #"\\?\"# + drive + "\\" + names.dropLast().joined(separator: "\\")
        guard let folder = WindowsScopedFolder.open(parent, directory: true, asItself: false) else { return nil }
        defer { CloseHandle(folder.handle) }
        guard let location = WindowsScopedFolder.finalPath(of: folder.handle),
              let item = WindowsScopedFolder.openChild(leaf, in: location, directory: false),
              let file = windowsOpened(item) else { return nil }
        if let home, isWithheldOnWindows(file.path, home: home) {
            CloseHandle(file.item.handle)
            return nil
        }
        return file
    }

    static func isWithheldOnWindows(_ path: String, home: String) -> Bool {
        let rules = PathRules.windows
        let homes = [home] + (windowsFinalFolder(home).map { [$0] } ?? [])
        for home in homes {
            guard let relative = rules.relativePath(of: path, in: home), let first = windowsNames(relative).first else { continue }
            if first.hasPrefix(".") || rules.key(first) == rules.key("AppData") { return true }
        }
        return false
    }

    static func windowsLocate(_ path: String, in scope: RemoteFileScope, home: String) -> WindowsFile? {
        let rules = PathRules.windows
        guard let requested = windowsAbsolute(path, folder: rules.path(of: scope.folder), home: home),
              rules.isAbsolute(requested) else { return nil }
        let roots = windowsRoots([scope.folder] + scope.otherFolders, home: home)
        var outputs: Set<String> = []
        var placedOutputs: Set<String> = []
        for output in scope.outputs {
            let written = rules.path(of: output)
            outputs.insert(rules.key(written))
            if let placed = windowsPlaced(written, withheldFrom: nil) {
                CloseHandle(placed.item.handle)
                outputs.insert(rules.key(placed.path))
                placedOutputs.insert(rules.key(placed.path))
            }
        }
        let isOutput = outputs.contains(rules.key(requested))
        let isUnderRoot = roots.contains { rules.isInside(requested, folder: $0.written) || rules.isInside(requested, folder: $0.final) }
        let isNamed = scope.named.contains(requested)
        guard isOutput || isUnderRoot || isNamed else { return nil }
        if isOutput, let file = windowsPlaced(requested, withheldFrom: nil) {
            if placedOutputs.contains(rules.key(file.path)) { return file }
            CloseHandle(file.item.handle)
        }
        if isUnderRoot, let file = windowsUnderRoot(requested, roots: roots) { return file }
        if isNamed, let file = windowsPlaced(requested, withheldFrom: home) { return file }
        return nil
    }

    static func windowsRead(_ path: String, offset: Int, in scope: RemoteFileScope,
                            home: String) -> Result<RemoteFilePart, RemoteError> {
        guard let file = windowsLocate(path, in: scope, home: home) else { return .failure(refused()) }
        defer { CloseHandle(file.item.handle) }
        let size = Int(file.item.size)
        guard size <= RemoteProtocol.maxReadFileBytes else { return .failure(RemoteError(.tooLarge, "A file is at most 100 MiB")) }
        guard offset <= size else { return .failure(RemoteError(.badRequest, "The offset is past the end of the file")) }
        guard let data = windowsRead(file.item.handle, from: offset, count: min(RemoteProtocol.maxReadPartBytes, size - offset)),
              let start = windowsRead(file.item.handle, from: 0, count: min(512, size)) else {
            return .failure(RemoteError(.internal, "The file could not be read"))
        }
        let name = windowsNames(file.path.replacingOccurrences(of: "\\", with: "/")).last ?? ""
        let written = file.item.information.ftLastWriteTime
        let ticks = Int64(written.dwHighDateTime) << 32 | Int64(written.dwLowDateTime)
        return .success(RemoteFilePart(
            path: file.path, name: name, mediaType: mediaType(name: name, start: start), size: size, offset: offset,
            data: data, modifiedAt: (ticks - 116_444_736_000_000_000) / 10_000))
    }

    static func windowsAllowsPage(_ path: String, in scope: RemoteFileScope, home: String) -> Bool {
        let rules = PathRules.windows
        guard rules.isAbsolute(path) else { return false }
        for root in windowsRoots([scope.folder] + scope.otherFolders, home: home) {
            guard let relative = rules.relativePath(of: path, in: root.written) ?? rules.relativePath(of: path, in: root.final) else {
                continue
            }
            let names = relative.isEmpty ? [] : windowsNames(relative)
            let folder = WindowsScopedFolder(nativeRoot: root.final)
            if let item = folder.open(names, directory: true) ?? folder.open(names, directory: false) {
                CloseHandle(item.handle)
                return true
            }
        }
        guard let file = windowsLocate(path, in: scope, home: home) else { return false }
        CloseHandle(file.item.handle)
        return true
    }

    static func windowsSize(_ path: String) -> Int? {
        guard let file = windowsPlaced(path, withheldFrom: nil) else { return nil }
        CloseHandle(file.item.handle)
        return Int(file.item.size)
    }

    static func windowsWriteTarget(_ path: String, in scope: RemoteFileScope,
                                   home: String) -> Result<RemoteFileWriteTarget, RemoteError> {
        let refused = RemoteError(.notAllowed, "Not a file of the task's folder that can be written")
        guard let root = windowsRoots([scope.folder], home: home).first,
              let relative = writePath(path, in: root.final, home: windowsFinalFolder(home) ?? home, rules: .windows),
              let item = WindowsScopedFolder(nativeRoot: root.final).open(windowsNames(relative), directory: false) else {
            return .failure(refused)
        }
        let size = item.size
        CloseHandle(item.handle)
        guard size <= RemoteProtocol.maxWriteFileBytes else {
            return .failure(RemoteError(.tooLarge, "A file written is at most 4 MiB"))
        }
        return .success(RemoteFileWriteTarget(
            folder: URL(filePath: WindowsScopedFolder.plainPath(root.final), directoryHint: .isDirectory), path: relative))
    }

    static func windowsIndex(in scope: RemoteFileScope, home: String) -> Result<RemoteWorkspaceFileIndex, RemoteError> {
        guard let root = windowsRoots([scope.folder], home: home).first,
              let top = WindowsScopedFolder.open(root.final, directory: true, asItself: false) else { return .failure(refused()) }
        defer { CloseHandle(top.handle) }
        guard let location = WindowsScopedFolder.finalPath(of: top.handle) else { return .failure(refused()) }
        var paths: [String] = []
        var visited = 0, bytes = 0
        var limited = false
        var built: [(name: String, location: String, path: String, depth: Int)] = [], isAmongBuilt = false
        func enter(_ name: String, in location: String, _ path: String, depth: Int) {
            guard let child = WindowsScopedFolder.open(WindowsScopedFolder.child(location, name),
                                                       directory: true, asItself: true) else { return }
            defer { CloseHandle(child.handle) }
            guard let resolved = WindowsScopedFolder.childFinalPath(of: child.handle, in: location) else { return }
            walk(child.handle, resolved, path + "/", depth: depth)
        }
        func walk(_ handle: HANDLE, _ location: String, _ prefix: String, depth: Int) {
            guard depth < 64 else { limited = true; return }
            guard visited < 100_000, let entries = WindowsScopedFolder.entries(of: handle, limit: 100_000 - visited) else {
                limited = true
                return
            }
            for entry in entries where !limited {
                visited += 1
                guard visited <= 100_000 else { limited = true; break }
                guard !entry.isLink, WindowsScopedFolder.isPlainName(entry.name) else { continue }
                let path = prefix + entry.name
                if entry.isDirectory {
                    guard !indexSkipped.contains(entry.name.lowercased()) else { continue }
                    if !isAmongBuilt, BuildOutputFolder.isOne(entry.name, beside: { entries.map(\.name) }) {
                        built.append((entry.name, location, path, depth + 1))
                    } else {
                        enter(entry.name, in: location, path, depth: depth + 1)
                    }
                } else {
                    guard paths.count < 20_000, bytes + path.utf8.count <= 128 * 1024 else { limited = true; break }
                    paths.append(path)
                    bytes += path.utf8.count
                }
            }
        }
        walk(top.handle, location, "", depth: 0)
        isAmongBuilt = true
        for folder in built where !limited { enter(folder.name, in: folder.location, folder.path, depth: folder.depth) }
        return .success(.init(paths: paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, isLimited: limited))
    }

    private static func windowsRead(_ handle: HANDLE, from offset: Int, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var distance = LARGE_INTEGER()
        distance.QuadPart = LONGLONG(offset)
        guard SetFilePointerEx(handle, distance, nil, DWORD(FILE_BEGIN)) else { return nil }
        var data = Data(count: count)
        var total = 0
        let read = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            while total < count {
                var got: DWORD = 0
                guard ReadFile(handle, base + total, DWORD(min(count - total, 1 << 20)), &got, nil) else { return false }
                if got == 0 { break }
                total += Int(got)
            }
            return true
        }
        guard read else { return nil }
        data.count = total
        return data
    }
}

public enum DownloadMark {
    public static func set(on url: URL) {
        let stream = KeptFile.extendedPath(of: url, from: 220) + ":Zone.Identifier"
        let file = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file, file != INVALID_HANDLE_VALUE else { return }
        defer { CloseHandle(file) }
        Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8).withUnsafeBytes {
            _ = WriteFile(file, $0.baseAddress, DWORD($0.count), nil, nil)
        }
    }
}
#endif
