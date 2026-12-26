import Foundation
import UWP
@preconcurrency import WindowsFoundation

extension WindowsClipboard {
    static let droppedFiles = "Shell IDList Array"
    static let droppedPicture = "Bitmap"

    static func holdsAttachment(_ package: DataPackageView) -> Bool {
        holds(droppedFiles, package) || holds(droppedPicture, package)
    }

    nonisolated(nonsending) static func attachment(in package: DataPackageView) async -> Attachment? {
        if holds(droppedFiles, package), let items = try? await package.getStorageItemsAsync()?.get() {
            let urls = items.compactMap { $0.flatMap(url) }
            if !urls.isEmpty { return .files(urls) }
        }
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
