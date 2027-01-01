import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum PackagedImage {
    private static var bitmaps: [String: BitmapImage?] = [:]
    private static var icons: [Data: BitmapImage] = [:]
    private static var pairs: [(bitmap: BitmapImage, light: URL, dark: URL, showsDark: Bool)] = []

    static func bitmap(named name: String, dark darkName: String? = nil, subdirectory: String? = nil) -> BitmapImage? {
        let key = (subdirectory.map { $0 + "/" } ?? "") + name
        if let known = bitmaps[key] { return known }
        guard let file = file(named: name, subdirectory: subdirectory) else {
            bitmaps[key] = .some(nil)
            return nil
        }
        let bitmap = BitmapImage()
        bitmaps[key] = bitmap
        let dark = darkName.flatMap { self.file(named: $0, subdirectory: subdirectory) }
        let isDark = WindowsTheme.isDark
        if let dark { pairs.append((bitmap, file, dark, isDark)) }
        let first = isDark ? dark ?? file : file
        Task { await read(first, into: bitmap) }
        return bitmap
    }

    static func showTheme(dark isDark: Bool) {
        for index in pairs.indices where pairs[index].showsDark != isDark {
            pairs[index].showsDark = isDark
            let pair = pairs[index]
            Task {
                guard WindowsTheme.isDark == isDark else { return }
                await read(isDark ? pair.dark : pair.light, into: pair.bitmap)
            }
        }
    }

    static func thumbnail(of file: URL, width: Int32, height: Int32,
                          failed: @escaping @MainActor () -> Void = {}) -> BitmapImage {
        let bitmap = BitmapImage()
        bitmap.autoPlay = false
        Task {
            decode(bitmap, await AnswerPictureReading.size(ofFile: file), toCover: width, by: height)
            if await !read(file, into: bitmap) { failed() }
        }
        return bitmap
    }

    static func picture(of file: URL, width: Int32, height: Int32) async -> BitmapImage? {
        let bitmap = BitmapImage()
        bitmap.autoPlay = false
        decode(bitmap, await AnswerPictureReading.size(ofFile: file), toCover: width, by: height)
        return await read(file, into: bitmap) ? bitmap : nil
    }

    static func decode(_ bitmap: BitmapImage, _ size: ImagePixelSize?, toCover width: Int32, by height: Int32) {
        if let size, size.width * Int(height) < size.height * Int(width) {
            bitmap.decodePixelWidth = Int32(min(size.width, Int(width)))
        } else {
            bitmap.decodePixelHeight = height
        }
    }

    static func element(_ png: Data, size: Double) -> Image {
        let image = Image()
        image.width = size
        image.height = size
        image.source = bitmap(png)
        return image
    }

    private static func bitmap(_ png: Data) -> BitmapImage {
        if let known = icons[png] { return known }
        if icons.count >= 200 { icons = [:] }
        let bitmap = BitmapImage()
        icons[png] = bitmap
        Task { await read(png, into: bitmap) }
        return bitmap
    }

    @discardableResult
    static func read(_ data: Data, into bitmap: BitmapImage) async -> Bool {
        do {
            try await bitmap.setSourceAsync(WindowsStreams.stream(data))?.get()
            return true
        } catch {
            QAEventLog.shared.write("image not read: \(data.count) bytes: \(QAEventLog.masked(error))")
            return false
        }
    }

    static func icon(_ data: Data) async -> ImageSource? {
        guard WindowsIconFile.isDrawing(data) else {
            let bitmap = BitmapImage()
            return await read(WindowsIconFile.largestPicture(in: data), into: bitmap) ? bitmap : nil
        }
        let drawing = SvgImageSource()
        drawing.rasterizePixelWidth = 96
        drawing.rasterizePixelHeight = 96
        guard let stream = try? await WindowsStreams.stream(data),
              let status = try? await drawing.setSourceAsync(stream)?.get(), status == .success else { return nil }
        return drawing
    }

    private static func file(named name: String, subdirectory: String?) -> URL? {
        [Bundle.main, Bundle.module].lazy.compactMap { bundle in
            bundle.url(forResource: name, withExtension: "png", subdirectory: subdirectory)
                ?? bundle.url(forResource: name, withExtension: "png")
        }.first
    }

    @discardableResult
    static func read(_ file: URL, into bitmap: BitmapImage) async -> Bool {
        do {
            guard let opened = try await StorageFile.getFileFromPathAsync(file.nativePath)?.get(),
                  let stream = try await opened.openAsync(.read)?.get() else { return false }
            try await bitmap.setSourceAsync(stream)?.get()
            return true
        } catch {
            QAEventLog.shared.write("image not read: \(QAEventLog.masked(file.lastPathComponent)): \(QAEventLog.masked(error))")
            return false
        }
    }
}
