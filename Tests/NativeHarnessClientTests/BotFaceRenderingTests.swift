import AppKit
import ImageIO
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class BotFaceRenderingTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "bot-face-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func bundled() throws -> URL {
        try XCTUnwrap(BotCreatureShelf.bundledFolder(), "The creatures folder is not in the resource bundle")
    }

    func testATintIsPaintedOnceAndThenComesFromMemoryOrDisk() throws {
        let cache = scratch.appending(path: "cache")
        let shelf = BotCreatureShelf(folder: try bundled(), diskCache: cache)
        let look = BotCreatureLook(style: .clay, creature: .owl, tint: .brick)
        let plain = try XCTUnwrap(shelf.piece(BotCreatureLook(style: .clay, creature: .owl), "body"))
        XCTAssertEqual(shelf.tintedThisRun, 0, "The natural color is never painted")
        let first = try XCTUnwrap(shelf.piece(look, "body"))
        XCTAssertEqual(shelf.tintedThisRun, 1)
        XCTAssertTrue(first === shelf.piece(look, "body"))
        _ = shelf.piece(look, "eye-0")
        XCTAssertEqual(shelf.tintedThisRun, 1, "Eyes keep their color")

        let again = BotCreatureShelf(folder: try bundled(), diskCache: cache)
        let stored = try XCTUnwrap(again.piece(look, "body"))
        XCTAssertEqual(again.tintedThisRun, 0, "A painted tint is read back from disk")
        XCTAssertEqual(stored.width, first.width)

        let before = averageLightness(plain), after = averageLightness(first)
        XCTAssertEqual(after, before, accuracy: 10, "Tinting keeps the shading's lightness")
        XCTAssertGreaterThan(averageRedness(first), averageRedness(plain) + 5)
    }

    func testMissingOrBrokenFilesDrawNothingRatherThanCrash() throws {
        let broken = scratch.appending(path: "broken")
        try FileManager.default.createDirectory(at: broken.appending(path: "clay/owl"), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: broken.appending(path: BotCreatureRigs.fileName))
        try Data("not a picture".utf8).write(to: broken.appending(path: "clay/owl/body.webp"))
        let shelf = BotCreatureShelf(folder: broken, diskCache: nil)
        XCTAssertEqual(shelf.rig(.standard), .plain)
        XCTAssertNil(shelf.piece(.standard, "body"))
        XCTAssertNil(BotCreatureShelf(folder: nil, diskCache: nil).piece(.standard, "body"))
        let cache = scratch.appending(path: "cache")
        let real = BotCreatureShelf(folder: try bundled(), diskCache: cache)
        let look = BotCreatureLook(style: .print, creature: .bee, tint: .sea)
        _ = real.piece(look, "body")
        let files = try FileManager.default.subpathsOfDirectory(atPath: cache.path).filter { $0.hasSuffix(".png") }
        for file in files { try Data("junk".utf8).write(to: cache.appending(path: file)) }
        let fresh = BotCreatureShelf(folder: try bundled(), diskCache: cache)
        XCTAssertNotNil(fresh.piece(look, "body"))
        XCTAssertEqual(fresh.tintedThisRun, 1, "A damaged cached tint is painted again")
        _ = try WindowlessRender.image(BotFaceView(source: .creature(.standard), size: 18))
    }

    func testABotSenderIsDrawnAsItsCreatureAndAGoneBotAsItsInitial() throws {
        let creature = try WindowlessRender.bitmap(
            TaskMessageSenderFace(face: .bot(id: "b", look: .creature(BotCreatureLook(style: .clay, creature: .frog))),
                                  name: "Day", size: 32).padding(4).background(Color.white))
        let initial = try WindowlessRender.bitmap(
            TaskMessageSenderFace(face: .bot(id: "b", look: nil), name: "Day", size: 32).padding(4).background(Color.white))
        XCTAssertGreaterThan(colorfulness(creature), 0.1, "The frog was not drawn")
        XCTAssertLessThan(colorfulness(initial), 0.01, "A gone bot is drawn as its gray initial")
    }

    func testAnUploadedPictureIsShrunkAndItsSmallFaceIsTheCroppedSquare() throws {
        let data = try XCTUnwrap(BotCreaturePaint.png(try picture(width: 1200, height: 600)))
        let scaler = BotFaceImageScaler()
        let fitted = try XCTUnwrap(BotCreaturePaint.load(try XCTUnwrap(scaler.fitted(data, longestSide: 512))))
        XCTAssertEqual([fitted.width, fitted.height], [512, 256])
        let small = try XCTUnwrap(BotCreaturePaint.load(try XCTUnwrap(
            scaler.cropped(data, to: BotFaceCrop(x: 0, y: 0.5, size: 0.5), side: BotFaceMedia.smallSide))))
        XCTAssertEqual([small.width, small.height], [96, 96])
        XCTAssertGreaterThan(averageRedness(small), 100, "The left half of the picture is red")
        XCTAssertNil(scaler.fitted(Data("x".utf8), longestSide: 512))

        let bots = scratch.appending(path: "bots"), folder = bots.appending(path: "one")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let look = try BotFaceMedia.store(data, crop: .face, in: folder, root: bots, imaging: scaler)
        guard case let .image(files) = BotFaceSource.of(look, in: folder) else { return XCTFail("The picture was lost") }
        XCTAssertNotNil(files.small)
        _ = try WindowlessRender.image(BotFaceView(source: .image(files), size: 18))
        _ = try WindowlessRender.image(BotFaceView(source: .image(files), size: 72))
    }

    func testAHugePictureIsRefusedBeforeItIsDecodedAndAPhotoKeepsItsOrientation() throws {
        let bomb = pngHeader(width: 20_000, height: 20_000)
        let scaler = BotFaceImageScaler()
        XCTAssertNil(scaler.fitted(bomb, longestSide: 512))
        XCTAssertNil(scaler.cropped(bomb, to: .face, side: 96))
        XCTAssertNil(BotCreaturePaint.load(bomb))
        let file = scratch.appending(path: "bomb.png")
        try bomb.write(to: file)
        XCTAssertNil(BotFaceImages.image(at: file))

        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try picture(width: 200, height: 100),
                                   [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let upright = try XCTUnwrap(BotCreaturePaint.load(try XCTUnwrap(scaler.fitted(data as Data, longestSide: 512))))
        XCTAssertEqual([upright.width, upright.height], [100, 200])
    }

    private func pngHeader(width: UInt32, height: UInt32) -> Data {
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let typed = Array(type.utf8) + body
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in typed {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            crc ^= 0xFFFF_FFFF
            return bigEndian(UInt32(body.count)) + typed + bigEndian(crc)
        }
        func bigEndian(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let header = bigEndian(width) + bigEndian(height) + [8, 6, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])
                    + chunk("IEND", []))
    }

    private func picture(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func pixels(_ image: CGImage) -> [(r: Double, g: Double, b: Double)] {
        let bitmap = NSBitmapImageRep(cgImage: image)
        var result: [(Double, Double, Double)] = []
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
                result.append((color.redComponent * 255, color.greenComponent * 255, color.blueComponent * 255))
            }
        }
        return result
    }

    private func averageLightness(_ image: CGImage) -> Double {
        let all = pixels(image)
        return all.map { BotCreatureTinting.lab($0.r / 255, $0.g / 255, $0.b / 255).l }.reduce(0, +) / Double(max(all.count, 1))
    }

    private func averageRedness(_ image: CGImage) -> Double {
        let all = pixels(image)
        return all.map { $0.r - ($0.g + $0.b) / 2 }.reduce(0, +) / Double(max(all.count, 1))
    }

    private func colorfulness(_ bitmap: NSBitmapImageRep) -> Double {
        var colored = 0, total = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                total += 1
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                if (channels.max() ?? 0) - (channels.min() ?? 0) > 0.15 { colored += 1 }
            }
        }
        return Double(colored) / Double(max(total, 1))
    }
}
