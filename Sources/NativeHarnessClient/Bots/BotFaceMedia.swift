import Foundation

struct BotFaceCrop: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var size: Double

    static let whole = BotFaceCrop(x: 0.5, y: 0.5, size: 1)
    static let face = BotFaceCrop(x: 0.5, y: 0.4, size: 0.6)
    static let smallest = 0.2

    var clamped: BotFaceCrop {
        BotFaceCrop(x: Self.unit(x, 0.5), y: Self.unit(y, 0.5), size: min(1, max(Self.smallest, size.isFinite ? size : 1)))
    }

    func square(width: Int, height: Int) -> (x: Int, y: Int, side: Int) {
        let crop = clamped, shorter = Double(max(1, min(width, height)))
        let side = max(1, Int((shorter * crop.size).rounded()))
        let left = min(max(0, Int((Double(width) * crop.x - Double(side) / 2).rounded())), max(0, width - side))
        let top = min(max(0, Int((Double(height) * crop.y - Double(side) / 2).rounded())), max(0, height - side))
        return (left, top, side)
    }

    private static func unit(_ value: Double, _ fallback: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : fallback
    }
}

struct BotFaceImageFiles: Hashable, Sendable {
    var full: URL
    var small: URL?
    var crop: BotFaceCrop
}

protocol BotFaceImaging: Sendable {
    func fitted(_ data: Data, longestSide: Int) -> Data?
    func cropped(_ data: Data, to crop: BotFaceCrop, side: Int) -> Data?
}

enum BotFaceMediaError: Error, Equatable, Sendable {
    case unreadable
    case tooLarge
    case refused(String)
}

enum BotFaceMedia {
    static let fileName = "look.png"
    static let fullSide = 512
    static let smallSide = 96
    static let smallSlot = 24.0
    static let largestUpload = 25 * 1_048_576

    static func smallName(for name: String) -> String { stem(name) + "-small.png" }
    static func cropName(for name: String) -> String { stem(name) + "-crop.json" }

    static func store(_ data: Data, crop: BotFaceCrop, in folder: URL, root: URL,
                      imaging: any BotFaceImaging) throws -> BotLook {
        guard data.count <= largestUpload else { throw BotFaceMediaError.tooLarge }
        guard let fitted = imaging.fitted(data, longestSide: fullSide) else { throw BotFaceMediaError.unreadable }
        try checked(folder, in: root)
        try write(fitted, named: fileName, in: folder)
        try writeSmall(from: fitted, named: fileName, crop: crop, in: folder, imaging: imaging)
        return .image(fileName)
    }

    static func recrop(_ name: String, to crop: BotFaceCrop, in folder: URL, root: URL,
                       imaging: any BotFaceImaging) throws {
        try checked(folder, in: root)
        guard let full = BotFiles.regularFile(name, in: folder) else { throw BotFaceMediaError.refused(name) }
        guard fitsUpload(full) else { throw BotFaceMediaError.tooLarge }
        try writeSmall(from: try Data(contentsOf: full), named: name, crop: crop, in: folder, imaging: imaging)
    }

    static func files(named name: String, in folder: URL) -> BotFaceImageFiles? {
        guard BotLook.imageExtensions.contains(URL(filePath: name).pathExtension.lowercased()),
              !BotFiles.isLink(folder), let full = BotFiles.regularFile(name, in: folder), fitsUpload(full) else { return nil }
        let small = BotFiles.regularFile(smallName(for: name), in: folder).flatMap { fitsUpload($0) ? $0 : nil }
        return BotFaceImageFiles(full: full, small: small,
                                 crop: crop(named: name, in: folder))
    }

    static func crop(named name: String, in folder: URL) -> BotFaceCrop {
        guard let file = BotFiles.regularFile(cropName(for: name), in: folder),
              let data = try? Data(contentsOf: file),
              let crop = try? JSONDecoder().decode(BotFaceCrop.self, from: data) else { return .face }
        return crop.clamped
    }

    static func picksSmall(for size: Double) -> Bool { size <= smallSlot }

    static func fitsUpload(_ file: URL) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.nativePath))?[.size] as? Int else {
            return false
        }
        return size <= largestUpload
    }

    private static func writeSmall(from full: Data, named name: String, crop: BotFaceCrop, in folder: URL,
                                   imaging: any BotFaceImaging) throws {
        let crop = crop.clamped
        guard let small = imaging.cropped(full, to: crop, side: smallSide) else { throw BotFaceMediaError.unreadable }
        try write(small, named: smallName(for: name), in: folder)
        try write(try JSONEncoder().encode(crop), named: cropName(for: name), in: folder)
    }

    private static func checked(_ folder: URL, in root: URL) throws {
        guard BotFiles.exists(folder), !BotFiles.isLink(folder), BotFiles.isInside(folder, root) else {
            throw BotFaceMediaError.refused(folder.lastPathComponent)
        }
    }

    private static func write(_ data: Data, named name: String, in folder: URL) throws {
        guard BotFolderNames.isPlainFileName(name) else { throw BotFaceMediaError.refused(name) }
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        if BotFiles.isLink(file) { try BotFiles.remove(file) }
        guard BotFiles.isInside(file, folder) else { throw BotFaceMediaError.refused(name) }
        try StateFile.write(data, to: file)
    }

    private static func stem(_ name: String) -> String {
        URL(filePath: name).deletingPathExtension().lastPathComponent
    }
}
