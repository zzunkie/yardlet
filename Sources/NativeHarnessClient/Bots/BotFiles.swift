import Foundation
import YardletRemote

enum BotFilesError: Error, Equatable, Sendable {
    case linked(String)
    case outside(String)
}

enum BotFiles {
    struct Entry: Equatable, Sendable {
        var relativePath: String
        var bytes: Int64
    }

    static func isLink(_ url: URL) -> Bool {
        if FileLinks.destination(at: url.nativePath) != nil { return true }
        if (try? FileManager.default.attributesOfItem(atPath: url.nativePath))?[.type] as? FileAttributeType == .typeSymbolicLink {
            return true
        }
        return (try? url.fileValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.nativePath)) != nil
    }

    static func isInside(_ url: URL, _ root: URL) -> Bool {
        let rules = PathRules.current
        return rules.isInside(rules.resolvingLinks(url), folder: rules.resolvingLinks(root))
    }

    static func checkFolder(_ folder: URL, in root: URL) throws {
        guard exists(folder) else { return }
        if isLink(folder) { throw BotFilesError.linked(folder.lastPathComponent) }
        if !isInside(folder, root) { throw BotFilesError.outside(folder.lastPathComponent) }
    }

    static func regularFile(_ name: String, in folder: URL) -> URL? {
        guard BotFolderNames.isPlainFileName(name) else { return nil }
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        guard !isLink(file), isInside(file, folder),
              (try? FileManager.default.attributesOfItem(atPath: file.nativePath))?[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        return file
    }

    static func readText(_ name: String, in folder: URL) throws -> String? {
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        guard exists(file) else { return nil }
        guard let regular = regularFile(name, in: folder) else { throw BotFilesError.linked(name) }
        return String(decoding: try Data(contentsOf: regular), as: UTF8.self)
    }

    static func write(_ text: String, named name: String, in folder: URL, root: URL) throws {
        try checkFolder(folder, in: root)
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        if isLink(file) { try remove(file) }
        try StateFile.write(Data(text.utf8), to: file)
    }

    static func remove(_ url: URL) throws {
        guard exists(url) else { return }
        if isLink(url) {
            if FileLinks.remove(at: url.nativePath) || FileLinks.removeEmptyFolder(at: url.nativePath) { return }
            if FileLinks.destination(at: url.nativePath) != nil { throw BotFilesError.linked(url.lastPathComponent) }
            try FileManager.default.removeItem(at: url)
            return
        }
        try removeLinks(inside: url)
        try FileManager.default.removeItem(at: url)
    }

    private static func removeLinks(inside folder: URL) throws {
        let manager = FileManager.default
        guard (try? manager.attributesOfItem(atPath: folder.nativePath))?[.type] as? FileAttributeType == .typeDirectory,
              let names = try? manager.contentsOfDirectory(atPath: folder.nativePath) else { return }
        for name in names {
            let child = folder.appending(path: name)
            if isLink(child) {
                try remove(child)
            } else {
                try removeLinks(inside: child)
            }
        }
    }

    static func entries(in folder: URL?) -> [Entry] {
        guard let folder, exists(folder), !isLink(folder) else { return [] }
        let manager = FileManager.default
        var result: [Entry] = []
        var pending: [(URL, String)] = [(folder, "")]
        while let (directory, prefix) = pending.popLast() {
            guard let names = try? manager.contentsOfDirectory(atPath: directory.nativePath) else { continue }
            for name in names.sorted() {
                let item = directory.appending(path: name)
                guard let attributes = try? manager.attributesOfItem(atPath: item.nativePath),
                      let type = attributes[.type] as? FileAttributeType, !isLink(item), isInside(item, folder) else { continue }
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                if type == .typeDirectory {
                    pending.append((item, relative))
                } else if type == .typeRegular {
                    result.append(Entry(relativePath: relative, bytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0))
                }
            }
        }
        return result.sorted { $0.relativePath < $1.relativePath }
    }
}
