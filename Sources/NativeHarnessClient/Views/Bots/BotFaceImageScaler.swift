import CoreGraphics
import Foundation

struct BotFaceImageScaler: BotFaceImaging {
    func fitted(_ data: Data, longestSide: Int) -> Data? {
        guard let image = BotCreaturePaint.load(data), image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, Double(longestSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        return drawn(image, in: CGRect(x: 0, y: 0, width: width, height: height), width: width, height: height)
            .flatMap(BotCreaturePaint.png)
    }

    func cropped(_ data: Data, to crop: BotFaceCrop, side: Int) -> Data? {
        guard let image = BotCreaturePaint.load(data) else { return nil }
        return Self.cropped(image, to: crop, side: side).flatMap(BotCreaturePaint.png)
    }

    static func cropped(_ image: CGImage, to crop: BotFaceCrop, side: Int) -> CGImage? {
        let square = crop.square(width: image.width, height: image.height)
        guard let part = image.cropping(to: CGRect(x: square.x, y: square.y, width: square.side, height: square.side))
        else { return nil }
        let out = min(side, max(part.width, 1))
        return drawn(part, in: CGRect(x: 0, y: 0, width: out, height: out), width: out, height: out)
    }

    private static func drawn(_ image: CGImage, in box: CGRect, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: box)
        return context.makeImage()
    }

    private func drawn(_ image: CGImage, in box: CGRect, width: Int, height: Int) -> CGImage? {
        Self.drawn(image, in: box, width: width, height: height)
    }
}
