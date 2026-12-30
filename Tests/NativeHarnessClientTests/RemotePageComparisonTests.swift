import AppKit
import CoreImage
import ImageIO
import XCTest
@testable import NativeHarnessClient

@MainActor
final class RemotePageComparisonTests: XCTestCase {
    private static let width = 950
    private static let height = 602
    private static let chromiumCoarse = 3_835

    func testTheCoarserPictureOfAStillPageIsKnownAndShowsNothingNew() throws {
        let page = try Self.page()
        let sharp = try Self.picture(of: page, quality: RemoteTabBridge.jpegQuality)
        let coarse = try Self.picture(of: page, quality: RemoteTabBridge.motionJPEGQuality)
        let sharpSteps = try XCTUnwrap(RemotePictureGrade.steps(in: sharp))
        let coarseSteps = try XCTUnwrap(RemotePictureGrade.steps(in: coarse))
        let first = try Self.detail(of: sharp), second = try Self.detail(of: coarse)
        let most = Self.mostDifference(first, second)
        print("page pictures: steps \(sharpSteps) and \(coarseSteps), light \(most.light), color \(most.color)")

        XCTAssertTrue(RemotePictureGrade.isCoarser(coarseSteps, than: sharpSteps))
        XCTAssertFalse(RemotePictureGrade.isCoarser(sharpSteps, than: coarseSteps))
        XCTAssertFalse(RemotePictureGrade.isCoarser(sharpSteps, than: sharpSteps))
        XCTAssertTrue(RemotePictureGrade.isCoarser(Self.chromiumCoarse, than: sharpSteps), "before a picture the browser made")
        XCTAssertEqual(second.parts(changedSince: first), [], "light \(most.light), color \(most.color)")
    }

    func testOneTypedLetterIsSeenInACoarserPicture() throws {
        let sharp = try Self.detail(of: Self.picture(of: Self.page(), quality: RemoteTabBridge.jpegQuality))
        let typed = try Self.detail(of: Self.picture(of: Self.page(typed: "w"), quality: RemoteTabBridge.motionJPEGQuality))
        let parts = typed.parts(changedSince: sharp), part = try XCTUnwrap(parts.first)
        XCTAssertEqual(parts.count, 1)
        XCTAssertLessThan(part.left, 600.0 / Double(Self.width))
        XCTAssertGreaterThan(part.right, 606.0 / Double(Self.width))
        XCTAssertLessThan(part.top, 350.0 / Double(Self.height))
        XCTAssertGreaterThan(part.bottom, 352.0 / Double(Self.height))
        XCTAssertLessThan(part.share, 0.03)
    }

    private static func picture(of page: CIImage, quality: Int64) throws -> Data {
        try XCTUnwrap(RemoteTabBridge.jpeg(of: page, quality: quality))
    }

    private static func page(typed: String? = nil) throws -> CIImage {
        let context = try Self.context(with: nil, info: CGImageAlphaInfo.premultipliedLast.rawValue)
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = before }
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let font = NSFont.systemFont(ofSize: 13)
        let text: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(srgbRed: 0.13, green: 0.14, blue: 0.16, alpha: 1)]
        let link: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor(srgbRed: 0.04, green: 0.41, blue: 0.85, alpha: 1),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        for line in 0..<30 {
            let words = NSMutableAttributedString(string: "\(line + 1) A page of the other computer that stands still, ", attributes: text)
            words.append(NSAttributedString(string: "with a link on every line", attributes: link))
            words.draw(at: NSPoint(x: 24, y: 14 + line * 19))
        }
        NSColor(srgbRed: 0.85, green: 0.31, blue: 0.12, alpha: 1).setFill()
        NSRect(x: 703, y: 61, width: 190, height: 121).fill()
        NSColor(srgbRed: 0.10, green: 0.50, blue: 0.26, alpha: 1).setFill()
        NSRect(x: 717, y: 303, width: 90, height: 33).fill()
        if let typed { NSAttributedString(string: typed, attributes: text).draw(at: NSPoint(x: 598, y: 242)) }
        return CIImage(cgImage: try XCTUnwrap(context.makeImage()))
    }

    private static func detail(of picture: Data) throws -> RemotePageDetail {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([image.width, image.height], [width, height])
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            try Self.context(with: bytes.baseAddress, info: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let grid = RemotePageGrid.pair((width, height), (width, height)).0
        var small = [UInt8](repeating: 0, count: grid.columns * grid.rows * 4)
        for row in 0..<grid.rows {
            let lines = row * height / grid.rows..<(row + 1) * height / grid.rows
            for column in 0..<grid.columns {
                let places = column * width / grid.columns..<(column + 1) * width / grid.columns
                var sums = (0, 0, 0)
                for line in lines {
                    for place in places {
                        let start = (line * width + place) * 4
                        sums = (sums.0 + Int(pixels[start]), sums.1 + Int(pixels[start + 1]), sums.2 + Int(pixels[start + 2]))
                    }
                }
                let count = lines.count * places.count, start = (row * grid.columns + column) * 4
                small[start] = UInt8(sums.0 / count)
                small[start + 1] = UInt8(sums.1 / count)
                small[start + 2] = UInt8(sums.2 / count)
            }
        }
        return try XCTUnwrap(RemotePageDetail(bytes: small, width: grid.columns, height: grid.rows))
    }

    private static func mostDifference(_ one: RemotePageDetail, _ other: RemotePageDetail) -> (light: Int, color: Int) {
        var most = (light: 0, color: 0)
        for place in stride(from: 0, to: one.bytes.count, by: 4) {
            let blue = Int(one.bytes[place]) - Int(other.bytes[place])
            let green = Int(one.bytes[place + 1]) - Int(other.bytes[place + 1])
            let red = Int(one.bytes[place + 2]) - Int(other.bytes[place + 2])
            let light = (114 * blue + 587 * green + 299 * red) / 1_000
            most = (max(most.light, abs(light)), max(most.color, abs(blue - light), abs(red - light)))
        }
        return most
    }

    private static func context(with bytes: UnsafeMutableRawPointer?, info: UInt32) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: width * 4, space: space, bitmapInfo: info))
    }
}
