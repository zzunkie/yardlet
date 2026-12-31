import Foundation
import UWP
@preconcurrency import WindowsFoundation

extension WindowsClipboard {
    static let droppedFiles = "Shell IDList Array"
    static let droppedPicture = "Bitmap"

    static func holdsAttachment(_ package: DataPackageView) -> Bool {
        !mayBeEither(package) && [droppedFiles, virtualFiles, droppedPicture].contains { holds($0, package) }
    }

    static func mayBeEither(_ package: DataPackageView) -> Bool {
        guard holds("Text", package) else { return false }
        return holds(virtualFiles, package) || holds(droppedPicture, package) && !holds(droppedFiles, package)
    }

    static func isAddress(_ words: String) -> Bool {
        let lines = words.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return !lines.isEmpty && lines.allSatisfy { line in
            !line.contains(where: \.isWhitespace) && (line.contains("://") || line.hasPrefix("mailto:") || line.hasPrefix("tel:"))
        }
    }

    nonisolated(nonsending) static func attachments(in package: DataPackageView) async -> [Attachment] {
        let isEither = mayBeEither(package), words = isEither ? await words(in: package) : nil
        let isAddress = words.map(isAddress) ?? false
        if isEither, !isAddress, !holds(virtualFiles, package) { return [] }
        var unsaved: [String] = []
        if holds(droppedFiles, package), let items = try? await package.getStorageItemsAsync()?.get() {
            let urls = items.compactMap { $0.flatMap(url) }
            var found: [Attachment] = urls.isEmpty ? [] : [.files(urls)]
            for item in items.compactMap({ $0 }) where item.path.isEmpty {
                if let picture = await picture(of: item) { found.append(picture) } else { unsaved.append(item.name) }
            }
            if !found.isEmpty { return found + (unsaved.isEmpty ? [] : [.unsaved(unsaved)]) }
        }
        if let picture = await picture(in: package) { return [picture] }
        guard !isAddress, holds(droppedFiles, package) || holds(virtualFiles, package) else { return [] }
        if unsaved.isEmpty { unsaved = await virtualNames(in: package) }
        return [.unsaved(unsaved)]
    }

    static func holdsWords(_ package: DataPackageView) -> Bool {
        !holdsAttachment(package) && holds("Text", package)
    }

    nonisolated(nonsending) static func words(in package: DataPackageView) async -> String? {
        guard let words = try? await package.getTextAsync()?.get(), !words.isEmpty else { return nil }
        return words
    }

    private nonisolated(nonsending) static func virtualNames(in package: DataPackageView) async -> [String] {
        guard holds(virtualFiles, package),
              let stream = try? await package.getDataAsync(virtualFiles)?.get() as? any IRandomAccessStream,
              let data = try? await WindowsStreams.data(of: stream) else { return [] }
        return names(inDescriptors: data)
    }

    private nonisolated(nonsending) static func picture(in package: DataPackageView) async -> Attachment? {
        guard holds(droppedPicture, package),
              let picture = try? await package.getBitmapAsync()?.get(),
              let stream = try? await picture.openReadAsync()?.get() else { return nil }
        return await Self.picture(in: stream)
    }

    nonisolated(nonsending) static func picture(of item: any IStorageItem) async -> Attachment? {
        guard let file = item as? StorageFile, file.contentType.hasPrefix("image/"),
              let stream = try? await file.openReadAsync()?.get() else { return nil }
        return await Self.picture(in: stream)
    }

    private nonisolated(nonsending) static func picture(in stream: any IRandomAccessStream) async -> Attachment? {
        guard let data = try? await WindowsStreams.data(of: stream), let png = await Self.png(from: data) else { return nil }
        return .png(png)
    }

    @concurrent private nonisolated static func png(from picture: Data) async -> Data? {
        try? await WindowsPixels.upright(picture)?.png()
    }

    private static func holds(_ format: String, _ package: DataPackageView) -> Bool {
        (try? package.contains(format)) == true
    }

    private static func url(of item: any IStorageItem) -> URL? {
        guard !item.path.isEmpty else { return nil }
        let isFolder = (try? item.isOfType(.folder)) == true
        return URL(filePath: item.path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }
}
