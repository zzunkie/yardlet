import Foundation

enum PersonalAgentPictureRules {
    static let maximumSide = 2048
    static let redrawnAbove = 1024 * 1024

    static func avatarSize(_ picture: Data) -> ImagePixelSize? {
        ImagePixelSize(head: picture).flatMap { max($0.width, $0.height) <= maximumSide ? $0 : nil }
    }

    static func becomesJPEG(name: String, mimeType: String) -> Bool {
        ["image/heic", "image/heif", "image/mpo", "image/avif"].contains(mimeType.lowercased())
            || ["heic", "heif", "mpo", "avif"].contains((name as NSString).pathExtension.lowercased())
    }

    static func jpegName(of name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        return (stem.isEmpty ? name : stem) + ".jpg"
    }

    static func redrawnSide(width: Int, height: Int, byteCount: Int) -> Int? {
        let longest = max(width, height)
        return longest > maximumSide || byteCount > redrawnAbove ? min(longest, maximumSide) : nil
    }
}
