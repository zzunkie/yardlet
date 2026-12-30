import Foundation
import UWP
import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSharpPageTests: XCTestCase {
    private static let width = 640
    private static let height = 400

    private static func page(from first: UInt32 = 7) -> [UInt8] {
        var state = first, page = [UInt8](repeating: 250, count: width * height * 4)
        func next(_ count: UInt32) -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Int((state >> 16) % count)
        }
        for line in stride(from: 8, to: height - 16, by: 18) {
            var column = 12
            while column < width - 24 {
                let wide = 2 + next(6), color: (UInt8, UInt8, UInt8) = next(5) == 0 ? (200, 90, 20) : (40, 40, 40)
                if next(4) > 0 { fill(&page, column, line + next(4), wide, 6 + next(6), color) }
                column += wide + 1 + next(4)
            }
        }
        return page
    }

    private static func fill(_ page: inout [UInt8], _ x: Int, _ y: Int, _ wide: Int, _ tall: Int,
                             _ color: (UInt8, UInt8, UInt8)) {
        for row in y..<(y + tall) {
            for column in x..<(x + wide) {
                let place = (row * width + column) * 4
                (page[place], page[place + 1], page[place + 2]) = color
            }
        }
    }

    @MainActor
    private static func frame(_ number: Int, _ page: [UInt8], quality: Float, tab: String = "tab", viewport: Double = 1_280,
                              columns: Int = width, isLive: Bool = true) async throws -> RemoteBrowserModel.Frame {
        let stream = WindowsComponents.memoryStream(), options = BitmapPropertySet()
        defer { try? stream.close() }
        _ = options.insert("ImageQuality", BitmapTypedValue(quality, .single))
        let encoder = try await BitmapEncoder.createAsync(BitmapEncoder.jpegEncoderId, stream, options)?.get()
        let kept = columns == width ? page : (0..<height).flatMap { page[($0 * width * 4)..<(($0 * width + columns) * 4)] }
        try encoder?.setPixelData(.bgra8, .ignore, UInt32(columns), UInt32(height), 96, 96, kept)
        try await encoder?.flushAsync()?.get()
        let image = try await WindowsStreams.data(of: stream)
        return RemoteBrowserModel.Frame(number: number, image: try XCTUnwrap(image), width: columns, height: height,
                                        viewportWidth: viewport, viewportHeight: 800, tabID: tab, isLive: isLive)
    }

    @MainActor
    func testACoarserPictureOfAPageThatStandsStillIsLeftOut() async throws {
        let sharp = RemoteSharpPage(), page = Self.page()
        let first = try await Self.frame(1, page, quality: 0.72), coarse = try await Self.frame(2, page, quality: 0.48)
        XCTAssertFalse(sharp.isCoarser(coarse), "nothing is shown yet")
        sharp.shown(first)
        XCTAssertTrue(sharp.isShown(first))
        XCTAssertFalse(sharp.isShown(coarse))
        XCTAssertTrue(sharp.isCoarser(coarse))
        XCTAssertFalse(sharp.isCoarser(first))
        let still = await sharp.change(in: coarse, hasBars: true)
        XCTAssertEqual(still, .none)
        XCTAssertEqual(sharp.frame, first)
        sharp.shown(coarse)
        XCTAssertFalse(sharp.isCoarser(first), "a sharper picture is always drawn")
        sharp.forget()
        XCTAssertFalse(sharp.isShown(coarse))
        XCTAssertFalse(sharp.isCoarser(coarse))
    }

    @MainActor
    func testOnlyThePartThatChangedIsDrawnFromACoarserPicture() async throws {
        let sharp = RemoteSharpPage(), page = Self.page()
        sharp.shown(try await Self.frame(1, page, quality: 0.72))
        var typed = page
        Self.fill(&typed, 320, 200, 3, 12, (0, 0, 0))
        Self.fill(&typed, 325, 200, 2, 12, (250, 250, 250))
        Self.fill(&typed, 327, 200, 4, 12, (0, 0, 0))
        guard case let .part(part) = await sharp.change(in: try await Self.frame(2, typed, quality: 0.48), hasBars: true) else {
            return XCTFail("one letter is a part of the page")
        }
        XCTAssertLessThan(part.left, 320.0 / 640)
        XCTAssertLessThan(part.top, 200.0 / 400)
        XCTAssertGreaterThan(part.right, 331.0 / 640)
        XCTAssertGreaterThan(part.bottom, 212.0 / 400)
        XCTAssertLessThan(part.share, 0.03)
        let other = try await Self.frame(3, Self.page(from: 99), quality: 0.48)
        for _ in 0..<2 {
            let moved = await sharp.change(in: other, hasBars: true)
            XCTAssertEqual(moved, .whole)
        }
        let after = await sharp.change(in: try await Self.frame(4, page, quality: 0.48), hasBars: true)
        XCTAssertEqual(after, .whole, "a page that moves as a whole is not compared until the next sharp picture")
    }

    @MainActor
    func testAPictureOfAnotherTabOrSizeIsNoCoarserPictureOfThisOne() async throws {
        let sharp = RemoteSharpPage(), page = Self.page()
        let first = try await Self.frame(1, page, quality: 0.72)
        sharp.shown(first)
        let otherTab = try await Self.frame(2, page, quality: 0.48, tab: "other")
        let past = try await Self.frame(3, page, quality: 0.48, isLive: false)
        XCTAssertFalse(sharp.isCoarser(otherTab))
        XCTAssertFalse(sharp.isCoarser(past))
        var live = first
        live.isLive = false
        XCTAssertFalse(sharp.isShown(live), "a page that takes clicks again is drawn as such")
        let narrower = try await Self.frame(4, page, quality: 0.48, viewport: 1_200, columns: 600)
        let change = await sharp.change(in: narrower, hasBars: true)
        XCTAssertEqual(change, .whole)
    }

    @MainActor
    func testACoarserPictureWithoutTheScrollBarIsComparedToo() async throws {
        let sharp = RemoteSharpPage(), page = Self.page()
        let whole = try await Self.frame(1, page, quality: 0.72), wholeCoarse = try await Self.frame(2, page, quality: 0.48)
        let barless = try await Self.frame(3, page, quality: 0.48, viewport: 1_264, columns: 632)
        let barlessSharp = try await Self.frame(4, page, quality: 0.72, viewport: 1_264, columns: 632)
        var typed = page
        Self.fill(&typed, 320, 200, 10, 12, (120, 0, 200))
        let changed = try await Self.frame(5, typed, quality: 0.48, viewport: 1_264, columns: 632)
        sharp.shown(whole)
        let still = await sharp.change(in: barless, hasBars: true)
        XCTAssertEqual(still, .none)
        guard case let .part(part) = await sharp.change(in: changed, hasBars: true) else { return XCTFail("a part changed") }
        XCTAssertLessThan(part.left, 320.0 / 632)
        XCTAssertGreaterThan(part.right, 330.0 / 632)
        XCTAssertLessThan(part.share, 0.03)
        sharp.shown(barlessSharp)
        let withBar = await sharp.change(in: wholeCoarse, hasBars: true)
        XCTAssertEqual(withBar, .none)
        let firstBar = await sharp.change(in: wholeCoarse, hasBars: false)
        XCTAssertEqual(firstBar, .whole, "the first picture with the bar is drawn")
    }

    func testTwoPicturesOfOnePageAreMadeSmallerByTheSameShare() {
        let (one, other) = RemotePageGrid.pair((1_898, 1_202), (1_898, 1_202))
        XCTAssertEqual(one, other)
        XCTAssertEqual([one.columns, one.rows], [238, 151])
        for (width, narrower) in [(1_898, 1_875), (1_280, 1_265), (640, 632), (2_530, 2_500), (17, 9)] {
            let (whole, barless) = RemotePageGrid.pair((width, 800), (narrower, 800))
            XCTAssertEqual(whole.rows, barless.rows)
            XCTAssertEqual(Double(barless.columns), Double(whole.columns) * Double(narrower) / Double(width),
                           accuracy: width > 100 ? 0.03 : 0.5, "\(width)")
        }
        XCTAssertEqual(RemotePageGrid.pair((0, 0), (0, 0)).0, RemotePageGrid(columns: 1, rows: 1))
    }

    func testThePictureSaysHowCoarseItIs() {
        func table(_ kind: UInt8, _ step: UInt8) -> [UInt8] {
            let steps = [UInt8](repeating: step, count: 64)
            return kind >> 4 == 0 ? [kind] + steps : [kind] + steps.flatMap { [1, $0] }
        }
        func picture(_ tables: [UInt8]) -> Data {
            Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xDB, UInt8((tables.count + 2) >> 8), UInt8((tables.count + 2) & 0xFF)]
                + tables + [0xFF, 0xDA, 0, 2])
        }
        XCTAssertEqual(RemotePictureGrade.steps(in: picture(table(0, 9))), 576)
        XCTAssertEqual(RemotePictureGrade.steps(in: picture(table(1, 30) + table(0, 9))), 576)
        XCTAssertEqual(RemotePictureGrade.steps(in: picture(table(0x10, 9))), 64 * 265)
        XCTAssertNil(RemotePictureGrade.steps(in: picture(table(1, 30))))
        XCTAssertNil(RemotePictureGrade.steps(in: picture(table(0, 9)).prefix(40)))
        XCTAssertNil(RemotePictureGrade.steps(in: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])))
        XCTAssertNil(RemotePictureGrade.steps(in: Data()))
        let whole = picture(table(0, 9))
        XCTAssertEqual(RemotePictureGrade.steps(in: (Data([1, 2, 3]) + whole).dropFirst(3)), 576)
    }

    func testTheSharpPageStaysUnderACoarserOne() {
        var stack = RemotePageStack()
        XCTAssertTrue(stack.put(0, over: false, isWhole: true, isSamePage: false))
        XCTAssertEqual(stack.order, [0])
        XCTAssertFalse(stack.put(1, over: true, isWhole: true, isSamePage: true))
        XCTAssertFalse(stack.put(2, over: true, isWhole: true, isSamePage: true))
        XCTAssertEqual(stack.order, [0, 2])
        XCTAssertEqual(stack.free(of: 4, after: 2), 3)
        XCTAssertEqual(stack.free(of: 4, after: 3), 1)
        stack.dropTop()
        XCTAssertEqual(stack.order, [0])
        XCTAssertTrue(stack.put(3, over: false, isWhole: false, isSamePage: true))
        XCTAssertEqual(stack.order, [0, 3], "the page's scroll bar stays beside a picture that leaves it out")
        XCTAssertFalse(stack.put(1, over: true, isWhole: false, isSamePage: true))
        XCTAssertEqual(stack.order, [0, 3, 1])
        XCTAssertEqual(stack.free(of: 4, after: 1), 2)
        XCTAssertTrue(stack.put(2, over: false, isWhole: true, isSamePage: true))
        XCTAssertEqual(stack.order, [2])
        XCTAssertTrue(stack.put(0, over: true, isWhole: true, isSamePage: false))
        XCTAssertEqual(stack.order, [0], "another page keeps nothing of the last one, and its first picture is the one to compare with")
    }
}
