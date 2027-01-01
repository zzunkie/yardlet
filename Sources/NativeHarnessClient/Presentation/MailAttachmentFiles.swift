import Foundation
import YardletRemote

enum MailAttachmentFiles {
    static let asksAbove = MailAttachmentDownload.maximumBytes
    static let largest = MailAttachmentDownload.largestBytes
    static let pictureLimit = 10 * 1024 * 1024
    static let leftAge: TimeInterval = 12 * 3600
    private static let prefix = "yardlet-mail-view-"
    private static let leftPrefixes = [prefix, "yardlet-remote-mail-"]
    private static let launch = UUID().uuidString

    nonisolated(unsafe) static var temporary = FileManager.default.temporaryDirectory

    static var root: URL { temporary.appending(component: prefix + launch, directoryHint: .isDirectory) }

    static func passingFolder() -> URL {
        temporary.appending(component: prefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    static func sizeText(_ file: MailAttachment) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, file.size)), countStyle: .file)
    }

    static func askingWords(_ file: MailAttachment, oversize: Bool) -> String {
        if oversize, !isLarge(file) {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(asksAbove), countStyle: .file)
            return L10n.format("This file is larger than %@. It is downloaded only when you ask.", limit)
        }
        guard file.size > 0 else { return L10n.string("This file is downloaded only when you ask.") }
        return L10n.format("This file is %@. It is downloaded only when you ask.", sizeText(file))
    }

    static func isLarge(_ file: MailAttachment) -> Bool { file.size > asksAbove }
    static func isTooLarge(_ file: MailAttachment) -> Bool { file.size > largest }

    static func isPicture(_ file: MailAttachment) -> Bool {
        let type = file.mimeType.lowercased()
        guard !MailHTMLDocument.isDrawing(URL(filePath: "/" + MailAttachmentDownload.safeName(file.name)), mimeType: type) else {
            return false
        }
        return type.hasPrefix("image/") || type == "application/pdf" || pictureExtensions.contains(kind(of: file))
    }

    static func isImage(_ file: MailAttachment) -> Bool {
        FileTypes.mediaKind(forExtension: kind(of: file)) == .image
    }

    static func inShownOrder(_ items: [MailAttachmentViewer.Item]) -> [MailAttachmentViewer.Item] {
        guard NewDesign.isOn else { return items }
        return items.filter { showsPicture($0.file) } + items.filter { !showsPicture($0.file) }
    }

    static func showsPicture(_ file: MailAttachment) -> Bool {
        isPicture(file) && (1...pictureLimit).contains(file.size)
    }

    private static func kind(of file: MailAttachment) -> String {
        (MailAttachmentDownload.safeName(file.name) as NSString).pathExtension.lowercased()
    }

    private static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "pdf"]

    static func holds(_ url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        #if os(Windows)
        let places = places(of: url)
        return self.places(of: root).contains { root in
            places.contains { PathRules.current.isStrictlyInside($0, folder: root) }
        }
        #else
        func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false) }
        let inside = path(root)
        return path(url).hasPrefix(inside.hasSuffix("/") ? inside : inside + "/")
        #endif
    }

    #if os(Windows)
    private static func places(of url: URL) -> [String] {
        let rules = PathRules.current, written = rules.path(of: url.standardizedFileURL)
        guard !rules.isNetworkOrDevice(written) else { return [written] }
        return [written, FileRepositoryResolver.standardized(written), rules.path(of: url.resolvingSymlinksInPath())]
    }
    #endif

    static func keepMark(from source: URL?, on copy: URL) {
        if holds(source) { MailAttachmentDownload.mark(copy) }
    }

    static func folder(named name: String) throws -> URL {
        let folder = root.appending(component: name, directoryHint: .isDirectory)
        try makeFolder(root)
        try makeFolder(folder)
        return folder
    }

    static func write(_ data: Data, named filename: String, in folder: URL) throws -> URL {
        try makeFolder(folder)
        #if os(Windows)
        let name = MailAttachmentDownload.safeName(filename, longest: MailAttachmentDownload.shortName)
        #else
        let name = MailAttachmentDownload.safeName(filename)
        #endif
        let url = folder.appending(component: name, directoryHint: .notDirectory)
        try data.write(to: url, options: .withoutOverwriting)
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.nativePath)
        #endif
        MailAttachmentDownload.mark(url)
        return url
    }

    static func copy(_ source: URL, to destination: URL, replacing: Bool) throws {
        if replacing {
            try KeptFile.replace(destination, with: Data(contentsOf: source))
        } else {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.nativePath)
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
        removeTree(folder)
    }

    static func removeAll() {
        remove(root)
    }

    @discardableResult
    static func removeLeft(now: Date = Date()) -> [String] {
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: temporary.nativePath)) ?? []).filter { name in
            name != prefix + launch && leftPrefixes.contains { name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil }
        }
        return names.filter { name in
            let folder = temporary.appending(component: name, directoryHint: .isDirectory)
            guard !isLink(folder), newest(in: folder) < now - leftAge else { return false }
            removeTree(folder)
            return !manager.fileExists(atPath: folder.nativePath)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        FileLinks.destination(at: url.nativePath) != nil
    }

    private static func children(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? []).map {
            folder.appending(component: $0)
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.nativePath, isDirectory: &folder) && folder.boolValue
    }

    private static func removeTree(_ url: URL) {
        if isLink(url) {
            _ = FileLinks.remove(at: url.nativePath)
            return
        }
        if isFolder(url) {
            children(of: url).forEach(removeTree)
        }
        try? FileManager.default.removeItem(at: url)
    }

    private static func newest(in folder: URL) -> Date {
        let key = URLResourceKey.contentModificationDateKey
        var newest = (try? folder.fileValues(forKeys: [key]).contentModificationDate) ?? .distantPast
        for item in children(of: folder) where !isLink(item) {
            let date = isFolder(item) ? self.newest(in: item) : (try? item.fileValues(forKeys: [key]).contentModificationDate)
            newest = max(newest, date ?? .distantPast)
        }
        return newest
    }

    private static func makeFolder(_ url: URL) throws {
        let manager = FileManager.default
        if isLink(url) { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.nativePath]) }
        guard !manager.fileExists(atPath: url.nativePath) else { return }
        #if os(Windows)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        #else
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #endif
    }
}

struct MailAttachmentHeader: Equatable {
    let opensElsewhere: Bool
    let savesProminently: Bool

    init(_ fetch: MailAttachmentViewer.Fetch?, drawsPreview: Bool?, isNewDesign: Bool) {
        let isReady = if case .ready? = fetch { true } else { false }
        let asksInTheMiddle = switch fetch {
        case .asking?, .failed?: true
        case .ready?: drawsPreview == false
        case .reading?, .tooLarge?, nil: false
        }
        opensElsewhere = isReady && !(isNewDesign && asksInTheMiddle)
        savesProminently = !(isNewDesign && asksInTheMiddle)
    }
}
