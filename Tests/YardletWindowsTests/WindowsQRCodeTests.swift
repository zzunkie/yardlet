import Foundation
import QRCodeGenerator
import XCTest
@testable import NativeHarnessClient

final class WindowsQRCodeTests: XCTestCase {
    private let levels: [QRCodeECC] = [.low, .medium, .quartile, .high]

    private func code(_ segments: [QRSegment], version: Int, level: QRCodeECC, mask: Int) throws -> QRCode {
        let version = QRCodeVersion(UInt8(version))
        return try QRCode.encode(segments: segments, ecl: level, minVersion: version, maxVersion: version,
                                 mask: QRCodeMask(UInt8(mask)), boostECL: false)
    }

    private func modules(of code: QRCode) -> [Bool] {
        (0..<code.size).flatMap { y in (0..<code.size).map { code.getModule(x: $0, y: y) } }
    }

    func testEveryVersionLevelAndMaskIsRead() throws {
        var kinds = (1...40).map { (version: $0, level: levels[$0 % 4], mask: $0 % 8) }
        for version in [1, 7] {
            for level in levels { kinds += (0..<8).map { (version, level, $0) } }
        }
        for kind in kinds {
            let letters = String(repeating: "é", count: (kind.version - 1) * 3) + "~"
            let segments = [QRSegment.makeAlphanumeric(Array("A:")), .makeNumeric(Array("07")), .makeBytes(Array(letters.utf8))]
            let code = try code(segments, version: kind.version, level: kind.level, mask: kind.mask)
            let grid = try XCTUnwrap(QRCodeGrid(size: code.size, modules: modules(of: code)))
            XCTAssertEqual(grid.message, "A:07" + letters, "\(kind)")
            XCTAssertEqual(grid.transposed?.transposed?.message, grid.message)
        }
    }

    func testLongDigitsAndLettersAreRead() throws {
        for count in 1...7 {
            let digits = String("0012345".prefix(count)), letters = String("AZ $%*+".prefix(count))
            let segments = [QRSegment.makeNumeric(Array(digits)), .makeAlphanumeric(Array(letters))]
            let code = try code(segments, version: 3, level: .low, mask: 2)
            XCTAssertEqual(QRCodeGrid(size: code.size, modules: modules(of: code))?.message, digits + letters)
        }
    }

    func testDamageIsRepairedOrRefused() throws {
        let code = try code([.makeBytes(Array("otpauth://totp/Example".utf8))], version: 5, level: .high, mask: 4)
        var modules = modules(of: code)
        for y in 14..<21 {
            for x in 14..<23 { modules[y * code.size + x] = false }
        }
        XCTAssertEqual(QRCodeGrid(size: code.size, modules: modules)?.message, "otpauth://totp/Example")
        for y in 9..<30 {
            for x in 9..<30 { modules[y * code.size + x] = (x * 7 + y * 3) % 5 < 2 }
        }
        XCTAssertNil(QRCodeGrid(size: code.size, modules: modules)?.message)
        XCTAssertNil(QRCodeGrid(size: 22, modules: Array(repeating: false, count: 484)))
        XCTAssertNil(QRCodeGrid(size: 21, modules: Array(repeating: false, count: 441))?.message)
    }

    func testOnlyWholeKnownPartsAreRead() {
        XCTAssertEqual(QRCodeWords.text(in: [0x71, 0xA4, 0x02, 0xC3, 0xA9, 0x00], version: 1), "é")
        XCTAssertEqual(QRCodeWords.text(in: [0x40, 0x1E, 0x90], version: 1), "é")
        XCTAssertNil(QRCodeWords.text(in: [0x80, 0x10, 0x00], version: 1))
        XCTAssertNil(QRCodeWords.text(in: [0x40, 0x96, 0x16], version: 1))
        XCTAssertNil(QRCodeWords.text(in: [0x00], version: 1))
        XCTAssertNil(QRCodeWords.text(in: [], version: 1))
    }

    private struct Place {
        var module = 4.0
        var angle = 0.0
        var tilt = 0.0
        var noise = 0
        var shade = 0.0
        var isInverted = false
    }

    private func drawn(_ code: QRCode, _ place: Place) throws -> QRCodePicture {
        let span = Double(code.size + 8) * place.module * (place.angle == 0 ? 1 : 1.5) * (place.tilt == 0 ? 1 : 1.3)
        let side = Int(span) + (Int(span) + code.size * Int(place.module)) % 2, half = Double(code.size) * place.module / 2
        let cosine = cos(place.angle), sine = sin(place.angle)
        var gray: [UInt8] = [], seed: UInt32 = 7
        for y in 0..<side {
            for x in 0..<side {
                var light = 0
                for part in 0..<9 {
                    let across = Double(x) + (Double(part % 3) + 0.5) / 3 - Double(side) / 2
                    let along = Double(y) + (Double(part / 3) + 0.5) / 3 - Double(side) / 2
                    let depth = 1 + place.tilt * (across + along * 0.6) / half
                    let column = (across * cosine + along * sine) / depth + half
                    let row = (along * cosine - across * sine) / depth + half
                    let isDark = code.getModule(x: Int((column / place.module).rounded(.down)),
                                                y: Int((row / place.module).rounded(.down)))
                    light += isDark == place.isInverted ? 230 : 25
                }
                seed = seed &* 1_103_515_245 &+ 12345
                let noise = place.noise == 0 ? 0 : Int(seed >> 16) % (place.noise * 2) - place.noise
                let shaded = Double(light / 9 + noise) * (1 - place.shade * Double(x + y) / Double(side * 2))
                gray.append(UInt8(max(0, min(255, shaded))))
            }
        }
        return try XCTUnwrap(QRCodePicture(width: side, height: side, gray: gray))
    }

    func testCodesInPicturesAreFound() throws {
        let words = "otpauth://totp/Example:ada@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example"
        let places = [
            "a screenshot": Place(), "one pixel a module": Place(module: 1), "seven pixels a module": Place(module: 7),
            "upside down": Place(angle: .pi), "a little turned": Place(angle: 0.15),
            "turned by 45 degrees": Place(angle: .pi / 4),
            "seen from the side": Place(module: 5, angle: 0.2, tilt: 0.1),
            "a photo": Place(module: 5, angle: -0.1, tilt: 0.05, noise: 20, shade: 0.5),
            "light on dark": Place(isInverted: true)
        ]
        let code = try QRCode.encode(text: words, ecl: .medium)
        for (name, place) in places {
            XCTAssertEqual(QRCodeReader.messages(in: try drawn(code, place)), [words], name)
        }
        for (version, place) in [(1, Place(module: 3)), (24, Place(module: 2)), (1, Place(angle: 0.3, tilt: 0.06)),
                                 (2, Place(angle: 0.3, tilt: 0.06)), (13, Place(angle: 0.3, tilt: 0.06))] {
            let code = try self.code([.makeBytes(Array("v\(version)".utf8))], version: version, level: .low, mask: version % 8)
            XCTAssertEqual(QRCodeReader.messages(in: try drawn(code, place)), ["v\(version)"], "\(version) \(place)")
        }
    }

    func testAMirroredCodeIsRead() throws {
        let picture = try drawn(try QRCode.encode(text: "mirrored code", ecl: .low), Place())
        let gray = (0..<picture.height).flatMap { y in
            (0..<picture.width).map { picture.gray[y * picture.width + picture.width - 1 - $0] }
        }
        let mirrored = try XCTUnwrap(QRCodePicture(width: picture.width, height: picture.height, gray: gray))
        XCTAssertEqual(QRCodeReader.messages(in: mirrored), ["mirrored code"])
    }

    func testSeveralCodesInOnePictureAreAllRead() throws {
        let pictures = try (1...4).map { try drawn(try QRCode.encode(text: "code number \($0)", ecl: .low), Place(module: 3)) }
        let side = pictures[0].width
        XCTAssertEqual(Set(pictures.map(\.width)), [side])
        var gray = Array(repeating: UInt8(230), count: side * side * 4)
        for (index, picture) in pictures.enumerated() {
            for y in 0..<side {
                for x in 0..<side { gray[(y + index / 2 * side) * side * 2 + x + index % 2 * side] = picture.gray[y * side + x] }
            }
        }
        let sheet = try XCTUnwrap(QRCodePicture(width: side * 2, height: side * 2, gray: gray))
        XCTAssertEqual(QRCodeReader.messages(in: sheet).sorted(), (1...4).map { "code number \($0)" })
    }

    func testAPictureWithoutACodeHasNoMessages() throws {
        var seed: UInt32 = 3
        let noise = (0..<(150 * 90)).map { _ -> UInt8 in
            seed = seed &* 1_103_515_245 &+ 12345
            return UInt8(truncatingIfNeeded: seed >> 16)
        }
        for gray in [noise, Array(repeating: 255, count: 150 * 90), Array(repeating: 0, count: 150 * 90)] {
            XCTAssertEqual(QRCodeReader.messages(in: try XCTUnwrap(QRCodePicture(width: 150, height: 90, gray: gray))), [])
        }
        XCTAssertEqual(QRCodeReader.messages(in: try XCTUnwrap(QRCodePicture(width: 1, height: 1, gray: [0]))), [])
        XCTAssertNil(QRCodePicture(width: 2, height: 2, gray: [0]))
        XCTAssertNil(QRCodePicture(width: 0, height: 0, gray: []))
    }

    func testAPhotoHeldUprightIsScaledAndRead() async throws {
        let picture = try drawn(try QRCode.encode(text: "a phone's photo", ecl: .medium), Place(module: 6)), side = picture.width
        let colors = (0..<side).flatMap { y in
            (0..<side * 2).flatMap { x -> [UInt8] in
                let value = x < side ? picture.gray[y * side + x] : 230
                return [value, value, value, 255]
            }
        }
        let png = try await WindowsPixels(bytes: colors, width: side * 2, height: side).png()
        let drawn = await PersonalAgentImagePreparation.redraw(try XCTUnwrap(png), as: .jpeg, side: nil)
        let jpeg = try XCTUnwrap(drawn)
        let exif = Array("Exif".utf8) + [0, 0] + Array("II".utf8)
            + [42, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
        let turned = Data(jpeg.prefix(2) + [0xFF, 0xE1, 0, UInt8(exif.count + 2)] + exif + jpeg.dropFirst(2))
        let upright = try await WindowsPixels.upright(turned, longestSide: side)
        let pixels = try XCTUnwrap(upright)
        XCTAssertEqual(pixels.width, side / 2)
        XCTAssertEqual(pixels.height, side)
        let gray = try XCTUnwrap(QRCodePicture(width: pixels.width, height: pixels.height, overWhite: pixels.bytes))
        XCTAssertEqual(QRCodeReader.messages(in: gray), ["a phone's photo"])
    }

    func testPictureFilesAreReadAndClearPixelsAreWhite() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-qr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = "otpauth://totp/Vercel:ada?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Vercel"
        let picture = try drawn(try QRCode.encode(text: words, ecl: .medium), Place())
        let colors = picture.gray.flatMap { value -> [UInt8] in value < 128 ? [0, 0, 0, 255] : [0, 0, 0, 0] }
        let drawn = try await WindowsPixels(bytes: colors, width: picture.width, height: picture.height).png()
        let png = try XCTUnwrap(drawn), file = folder.appending(path: "코드 그림.png")
        try png.write(to: file)
        let messages = await VaultQRCodeReader.messages(in: file)
        XCTAssertEqual(messages, [words])
        XCTAssertEqual(OneTimeCodeSetup.setups(in: messages + messages).setups.map(\.issuer), ["Vercel"])
        let small = try await WindowsPixels.upright(png, longestSide: 50)
        XCTAssertEqual(small?.width, 50)
        XCTAssertEqual(small?.height, 50)
        try Data("not a picture".utf8).write(to: file)
        let none = await VaultQRCodeReader.messages(in: file)
        XCTAssertEqual(none, [])
        let missing = await VaultQRCodeReader.messages(in: folder.appending(path: "missing.png"))
        XCTAssertEqual(missing, [])
    }
}
