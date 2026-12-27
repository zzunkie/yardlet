import Foundation
import UWP
@preconcurrency import WindowsFoundation

extension WindowsClipboard {
    static let droppedFiles = "Shell IDList Array"
    static let droppedPicture = "Bitmap"

    static func holdsAttachment(_ package: DataPackageView) -> Bool {
        holds(droppedFiles, package) || holds(droppedPicture, package) || holdsUnsaved(package)
    }

    nonisolated(nonsending) static func attachments(in package: DataPackageView) async -> [Attachment] {
        var unsaved: [String] = []
        if holds(droppedFiles, package), let items = try? await package.getStorageItemsAsync()?.get() {
            let urls = items.compactMap { $0.flatMap(url) }
            unsaved = items.compactMap { $0 }.filter { $0.path.isEmpty }.map(\.name)
            if !urls.isEmpty { return [.files(urls)] + (unsaved.isEmpty ? [] : [.unsaved(unsaved)]) }
        }
        if let picture = await picture(in: package) { return [picture] }
        guard holds(droppedFiles, package) || holdsUnsaved(package) else { return [] }
        if unsaved.isEmpty { unsaved = await virtualNames(in: package) }
        return [.unsaved(unsaved)]
    }

    private static func holdsUnsaved(_ package: DataPackageView) -> Bool {
        holds(virtualFiles, package) && !holds("Text", package)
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
              let stream = try? await picture.openReadAsync()?.get(),
              let png = try? await WindowsPixels.upright(in: stream)?.png() else { return nil }
        return .png(png)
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
