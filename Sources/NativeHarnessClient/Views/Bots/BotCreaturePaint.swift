import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum BotCreaturePaint {
    static func over(_ image: CGImage, _ mask: CGImage, from base: [Double], to target: UInt32) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var area = [UInt8](repeating: 0, count: width * height)
        let box = CGRect(x: 0, y: 0, width: width, height: height), info = CGImageAlphaInfo.premultipliedLast.rawValue
        let drew = area.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(mask, in: box)
            return true
        } && pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return false }
            context.draw(image, in: box)
            return true
        }
        guard drew else { return nil }
        BotCreatureTinting.apply(to: &pixels, mask: area, base: base, target: target)
        return Self.image(from: &pixels, width: width, height: height)
    }

    static func image(from pixels: inout [UInt8], width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    static let largestSide = 16_384
    static let largestArea = 64_000_000

    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), fits(source) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func load(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), fits(source) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func thumbnail(_ data: Data, longestSide: Int) -> CGImage? {
        thumbnail(CGImageSourceCreateWithData(data as CFData, nil), longestSide: longestSide)
    }

    static func thumbnail(_ url: URL, longestSide: Int) -> CGImage? {
        thumbnail(CGImageSourceCreateWithURL(url as CFURL, nil), longestSide: longestSide)
    }

    static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private static func fits(_ source: CGImageSource) -> Bool {
        guard let size = pixelSize(source) else { return false }
        return size.width <= largestSide && size.height <= largestSide && size.width * size.height <= largestArea
    }

    private static func thumbnail(_ source: CGImageSource?, longestSide: Int) -> CGImage? {
        guard let source, fits(source), let size = pixelSize(source) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(longestSide, max(size.width, size.height)))
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
