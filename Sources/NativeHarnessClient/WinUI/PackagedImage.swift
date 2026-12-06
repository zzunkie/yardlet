import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum PackagedImage {
    private static var bitmaps: [String: BitmapImage?] = [:]

    static func bitmap(named name: String, subdirectory: String? = nil) -> BitmapImage? {
        let key = (subdirectory.map { $0 + "/" } ?? "") + name
        if let known = bitmaps[key] { return known }
        guard let file = file(named: name, subdirectory: subdirectory) else {
            bitmaps[key] = .some(nil)
            return nil
        }
        let bitmap = BitmapImage()
        bitmaps[key] = bitmap
        Task { await read(file, into: bitmap) }
        return bitmap
    }

    static func thumbnail(of file: URL, height: Int32) -> BitmapImage {
        let bitmap = BitmapImage()
        bitmap.decodePixelHeight = height
        Task { await read(file, into: bitmap) }
        return bitmap
    }

    private static func file(named name: String, subdirectory: String?) -> URL? {
        [Bundle.main, Bundle.module].lazy.compactMap { bundle in
            bundle.url(forResource: name, withExtension: "png", subdirectory: subdirectory)
                ?? bundle.url(forResource: name, withExtension: "png")
        }.first
    }

    private static func read(_ file: URL, into bitmap: BitmapImage) async {
        do {
            guard let opened = try await StorageFile.getFileFromPathAsync(file.nativePath)?.get(),
                  let stream = try await opened.openAsync(.read)?.get() else { return }
            try await bitmap.setSourceAsync(stream)?.get()
        } catch {
            QAEventLog.shared.write("image not read: \(file.lastPathComponent): \(error)")
        }
    }
}
