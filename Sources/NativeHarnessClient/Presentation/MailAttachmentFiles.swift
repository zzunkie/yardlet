import Foundation

enum MailAttachmentFiles {
    static let asksAbove = MailAttachmentDownload.maximumBytes
    static let largest = MailAttachmentDownload.largestBytes
    static let pictureLimit = 10 * 1024 * 1024
    static let leftAge: TimeInterval = 12 * 3600
    private static let prefix = "yardlet-mail-view-"
    private static let launch = UUID().uuidString

    nonisolated(unsafe) static var temporary = FileManager.default.temporaryDirectory

    static var root: URL { temporary.appending(component: prefix + launch, directoryHint: .isDirectory) }

    static func sizeText(_ file: MailAttachment) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, file.size)), countStyle: .file)
    }

    static func isLarge(_ file: MailAttachment) -> Bool { file.size > asksAbove }
    static func isTooLarge(_ file: MailAttachment) -> Bool { file.size > largest }

    static func isPicture(_ file: MailAttachment) -> Bool {
        let type = file.mimeType.lowercased()
        let kind = (file.name as NSString).pathExtension.lowercased()
        return type.hasPrefix("image/") || type == "application/pdf" || pictureExtensions.contains(kind)
    }

    static func showsPicture(_ file: MailAttachment) -> Bool {
        isPicture(file) && file.size <= pictureLimit
    }

    private static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "pdf"]

    static func folder(named name: String) throws -> URL {
        let folder = root.appending(component: name, directoryHint: .isDirectory)
        try makeFolder(root)
        try makeFolder(folder)
        return folder
    }

    static func write(_ data: Data, named filename: String, in folder: URL) throws -> URL {
        try makeFolder(folder)
        let url = folder.appending(component: MailAttachmentDownload.safeName(filename), directoryHint: .notDirectory)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .withoutOverwriting)
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.nativePath)
        #endif
        MailAttachmentDownload.mark(url)
        return url
    }

    static func copy(_ source: URL, to destination: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.nativePath) { try manager.removeItem(at: destination) }
        try manager.copyItem(at: source, to: destination)
        #if !os(Windows)
        try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.nativePath)
        #endif
        MailAttachmentDownload.mark(destination)
    }

    static func unusedURL(for filename: String, in folder: URL, besides taken: Set<String> = []) -> URL {
        let name = MailAttachmentDownload.safeName(filename)
        let base = (name as NSString).deletingPathExtension
        let kind = (name as NSString).pathExtension
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased())
                || FileManager.default.fileExists(atPath: folder.appending(component: candidate).nativePath) {
            candidate = kind.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(kind)"
            number += 1
        }
        return folder.appending(component: candidate, directoryHint: .notDirectory)
    }

    static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    static func removeAll() {
        remove(root)
    }

    @discardableResult
    static func removeLeft(now: Date = Date()) -> [String] {
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: temporary.nativePath)) ?? []).filter {
            $0.hasPrefix(prefix) && $0 != prefix + launch && UUID(uuidString: String($0.dropFirst(prefix.count))) != nil
        }
        return names.filter { name in
            let folder = temporary.appending(component: name, directoryHint: .isDirectory)
            guard newest(in: folder) < now - leftAge else { return false }
            return (try? manager.removeItem(at: folder)) != nil
        }
    }

    private static func newest(in folder: URL) -> Date {
        let key = URLResourceKey.contentModificationDateKey
        var newest = (try? folder.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast
        let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [key])
        while let item = items?.nextObject() as? URL {
            newest = max(newest, (try? item.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
        }
        return newest
    }

    private static func makeFolder(_ url: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: url.nativePath) else { return }
        #if os(Windows)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        #else
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #endif
    }
}
