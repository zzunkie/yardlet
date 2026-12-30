import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class WindowsShrunkPageTests: XCTestCase {
    private static let width = 128
    private static let height = 80

    private static func page(at scale: Double = 1, from top: Double = 0, goesOn: Bool = false, other: Bool = false) -> [UInt8] {
        let blocks: [(x: Double, y: Double, width: Double, height: Double, light: UInt8)] = other
            ? [(70, 6, 50, 60, 90), (8, 40, 40, 30, 200)]
            : [(0, 0, 24, 80, 40), (30, 6, 60, 8, 20), (30, 20, 90, 4, 110), (30, 28, 84, 4, 110), (30, 36, 70, 4, 110),
               (34, 48, 36, 24, 160), (80, 48, 36, 24, 70)]
        return (0..<height).flatMap { row in
            (0..<width).map { column -> UInt8 in
                let x = Double(column) / scale
                var y = Double(row) / scale + top
                if goesOn { y = y.truncatingRemainder(dividingBy: Double(height)) }
                guard x < Double(width), y < Double(height) else { return 245 }
                return blocks.last { x >= $0.x && x < $0.x + $0.width && y >= $0.y && y < $0.y + $0.height }?.light ?? 245
            }
        }
    }

    private static func textPage() -> [UInt8] {
        var state: UInt32 = 31, page = [UInt8](repeating: 245, count: width * 400), row = 2
        func next(_ count: UInt32) -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Int((state >> 16) % count)
        }
        while row < 400 {
            let tall = 3 + next(12), long = next(3) > 0 ? 116 : 30 + next(80), light = UInt8(130 + next(70))
            for place in row..<min(400, row + tall) {
                let start = place * width + 6
                page.replaceSubrange(start..<(start + long), with: repeatElement(light, count: long))
            }
            row += tall + 2 + next(4)
        }
        return page
    }

    private static func light(_ values: [UInt8]) throws -> RemotePageLight {
        try XCTUnwrap(RemotePageLight(values: values.map(Float.init), width: Self.width, height: Self.height))
    }

    @MainActor
    private static func frame(_ number: Int, _ values: [UInt8], viewport: Double = 1_280) async throws -> RemoteBrowserModel.Frame {
        let pixels = WindowsPixels(bytes: values.flatMap { [$0, $0, $0, 255] }, width: Self.width, height: Self.height)
        let picture = try await pixels.png()
        return RemoteBrowserModel.Frame(number: number, image: try XCTUnwrap(picture), width: Self.width, height: Self.height,
                                        viewportWidth: viewport, viewportHeight: 800)
    }

    func testAPageDrawnSmallInTheCornerIsRecognised() throws {
        let whole = try Self.light(Self.page())
        for scale in [0.4, 0.5, 0.547, 0.67, 0.75] {
            XCTAssertTrue(try Self.light(Self.page(at: scale)).isShrunk(from: whole), "\(scale)")
            XCTAssertTrue(try Self.light(Self.page(at: scale, goesOn: true)).isShrunk(from: whole), "\(scale), more of the page below")
        }
    }

    func testAnotherPictureOfThePageIsNoSmallOne() throws {
        let whole = try Self.light(Self.page())
        XCTAssertFalse(whole.isShrunk(from: whole))
        for top in [6.0, 20, 44] { XCTAssertFalse(try Self.light(Self.page(from: top)).isShrunk(from: whole), "scrolled by \(top)") }
        XCTAssertFalse(try Self.light(Self.page(other: true)).isShrunk(from: whole), "another page")
        XCTAssertFalse(whole.isShrunk(from: try Self.light(Self.page(at: 0.5))), "the whole page after a small one")
        let blank = try Self.light([UInt8](repeating: 245, count: Self.width * Self.height))
        XCTAssertFalse(blank.isShrunk(from: whole))
        XCTAssertFalse(whole.isShrunk(from: blank))
    }

    func testScrollingAPageOfTextIsNoSmallOne() throws {
        let page = Self.textPage(), size = Self.width * Self.height
        let views = try stride(from: 0, through: 36, by: 6).map { top in
            try Self.light(Array(page[(top * Self.width)..<(top * Self.width + size)]))
        }
        for place in 1..<views.count {
            XCTAssertFalse(views[place].isShrunk(from: views[place - 1]), "scrolled to \(place * 6)")
        }
    }

    @MainActor
    func testASmallPictureIsHeldOnlyForAMoment() async throws {
        let pages = RemoteShrunkPages(), start = ContinuousClock.now
        let whole = try await Self.frame(1, Self.page()), small = try await Self.frame(2, Self.page(at: 0.5))
        let larger = try await Self.frame(3, Self.page(at: 0.547)), back = try await Self.frame(4, Self.page())
        let resizedPage = try await Self.frame(5, Self.page(at: 0.5), viewport: 640)
        let early = await pages.holds(small) { start }
        XCTAssertFalse(early, "nothing is shown yet")
        pages.shown(whole)
        let held = await pages.holds(small) { start }
        XCTAssertTrue(held)
        let again = await pages.holds(larger) { start + .milliseconds(300) }
        XCTAssertTrue(again)
        let late = await pages.holds(small) { start + RemoteShrunkPages.patience }
        XCTAssertFalse(late, "a page that stays small is shown")
        let usual = await pages.holds(back) { start + .seconds(1) }
        XCTAssertFalse(usual)
        let next = await pages.holds(small) { start + .seconds(2) }
        XCTAssertTrue(next, "the time counts anew")
        let resized = await pages.holds(resizedPage) { start + .seconds(2) }
        XCTAssertFalse(resized, "a page of another size is no small picture of this one")
        pages.forget()
        let after = await pages.holds(small) { start }
        XCTAssertFalse(after)
    }

    @MainActor
    func testOnlyAPageAnAgentUsesIsLookedAt() {
        let browser = RemoteBrowserModel()
        browser.show(taskID: "task", tabID: "tab")
        XCTAssertFalse(browser.isAgentsPage)
        func list(_ tab: RemoteBrowserTab) {
            var event = RemoteEvent(.browserTabsChanged)
            (event.taskId, event.tabs) = ("task", [tab])
            browser.receive(event)
        }
        var tab = RemoteBrowserTab(tabId: "tab")
        tab.agentDriving = true
        list(tab)
        XCTAssertTrue(browser.isAgentsPage)
        tab.agentDriving = nil
        list(tab)
        XCTAssertTrue(browser.isAgentsPage, "the agent's own tab")
    }
}
