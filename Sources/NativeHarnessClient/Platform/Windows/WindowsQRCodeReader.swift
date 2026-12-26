import Foundation

enum VaultQRCodeReader {
    static let largestSide = 4096

    static func messages(in file: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= WindowsImagePreviews.largestFile,
                  let picture = try? Data(contentsOf: file) else { return [] }
            return await messages(in: picture)
        }.value
    }

    @concurrent nonisolated static func messages(in picture: Data) async -> [String] {
        guard let pixels = try? await WindowsPixels.upright(picture, longestSide: largestSide),
              let gray = QRCodePicture(width: pixels.width, height: pixels.height, overWhite: pixels.bytes) else { return [] }
        return QRCodeReader.messages(in: gray)
    }
}
