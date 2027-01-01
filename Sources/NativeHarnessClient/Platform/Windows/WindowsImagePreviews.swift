import Foundation
import YardletRemote

enum WindowsImagePreviews {
    static let largestFile = 64 * 1_048_576

    static let make: RemoteImagePreviews.Make = { url, maximumSide in
        await Task.detached(priority: .utility) {
            guard let picture = picture(at: url) else { return nil }
            return await PersonalAgentImagePreparation.redraw(picture, as: .jpeg, side: maximumSide)
        }.value
    }

    static func picture(at url: URL) -> Data? {
        guard url.isFileURL else {
            return InlineImageInput.image(from: url).flatMap { Data(base64Encoded: $0.base64Data) }
        }
        guard TranscriptPictureTarget.isHere(url, workspace: nil),
              let size = try? url.fileValues(forKeys: [.fileSizeKey]).fileSize, size <= largestFile else { return nil }
        return try? Data(contentsOf: url)
    }
}
