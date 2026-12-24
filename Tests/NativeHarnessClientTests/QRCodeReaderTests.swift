import CoreImage.CIFilterBuiltins
import XCTest
@testable import NativeHarnessClient

final class QRCodeReaderTests: XCTestCase {
    func testCodesDrawnByTheSystemAreRead() throws {
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let messages = ["otpauth://totp/Example:ada@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example": "M",
                        String(repeating: "A long message. ", count: 60): "L", "짧은 글": "H"]
        for (words, level) in messages {
            let generator = CIFilter.qrCodeGenerator()
            generator.message = Data(words.utf8)
            generator.correctionLevel = level
            let picture = try XCTUnwrap(generator.outputImage).transformed(by: CGAffineTransform(scaleX: 3, y: 3))
            let width = Int(picture.extent.width), height = Int(picture.extent.height)
            var colors = Array(repeating: UInt8(0), count: width * height * 4)
            context.render(picture, toBitmap: &colors, rowBytes: width * 4, bounds: picture.extent, format: .BGRA8, colorSpace: nil)
            let gray = try XCTUnwrap(QRCodePicture(width: width, height: height, overWhite: colors))
            XCTAssertEqual(QRCodeReader.messages(in: gray), [words])
        }
    }
}
