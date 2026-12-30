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
    private static func frame(_ number: Int, _ values: [UInt8], viewport: Double = 1_280,
                              columns: Int = width) async throws -> RemoteBrowserModel.Frame {
        let kept = (0..<height).flatMap { values[($0 * width)..<($0 * width + columns)] }
        let pixels = WindowsPixels(bytes: kept.flatMap { [$0, $0, $0, 255] }, width: columns, height: Self.height)
        let picture = try await pixels.png()
        return RemoteBrowserModel.Frame(number: number, image: try XCTUnwrap(picture), width: columns, height: Self.height,
                                        viewportWidth: viewport, viewportHeight: 800)
    }

    func testAPageDrawnSmallInTheCornerIsRecognised() throws {
        let whole = try Self.light(Self.page())
        for scale in [0.4, 0.5, 0.547, 0.67, 0.75] {
            XCTAssertTrue(try Self.light(Self.page(at: scale)).isSmall(after: whole), "\(scale)")
            XCTAssertTrue(try Self.light(Self.page(at: scale, goesOn: true)).isSmall(after: whole), "\(scale), more of the page below")
        }
    }

    func testAnotherPictureOfThePageIsNoSmallOne() throws {
        let whole = try Self.light(Self.page())
        XCTAssertFalse(whole.isSmall(after: whole))
        for top in [6.0, 20, 44] { XCTAssertFalse(try Self.light(Self.page(from: top)).isSmall(after: whole), "scrolled by \(top)") }
        XCTAssertFalse(try Self.light(Self.page(other: true)).isSmall(after: whole), "another page")
        XCTAssertFalse(whole.isSmall(after: try Self.light(Self.page(at: 0.5))), "the whole page after a small one")
        let blank = try Self.light([UInt8](repeating: 245, count: Self.width * Self.height))
        XCTAssertFalse(blank.isSmall(after: whole))
        XCTAssertFalse(whole.isSmall(after: blank))
    }

    func testScrollingAPageOfTextIsNoSmallOne() throws {
        let page = Self.textPage(), size = Self.width * Self.height
        let views = try stride(from: 0, through: 36, by: 6).map { top in
            try Self.light(Array(page[(top * Self.width)..<(top * Self.width + size)]))
        }
        for place in 1..<views.count {
            XCTAssertFalse(views[place].isSmall(after: views[place - 1]), "scrolled to \(place * 6)")
        }
    }

    func testAPictureOfOneMoreRowIsComparedToo() throws {
        let whole = Self.page(), row = [UInt8](repeating: 245, count: Self.width)
        let page = try Self.light(whole), small = Self.page(at: 0.5)
        let higher = try XCTUnwrap(RemotePageLight(values: (small + row).map(Float.init), width: Self.width, height: Self.height + 1))
        let highest = try XCTUnwrap(RemotePageLight(values: (small + row + row + row).map(Float.init), width: Self.width,
                                                    height: Self.height + 3))
        XCTAssertEqual(higher.sight(after: page), .small)
        XCTAssertEqual(page.sight(after: higher), .other)
        XCTAssertEqual(highest.sight(after: page), .other)
        XCTAssertEqual(page.sight(after: page), .same)
    }

    func testOnlyAnOlderComputerDrawsEveryPageSmall() {
        for version in ["0.11.37", "0.11.9", "0.10.40", "dev", "", nil] as [String?] {
            XCTAssertTrue(RemoteShrunkPages.isExpected(from: version), version ?? "none")
        }
        for version in ["0.11.38", "0.12.0", "1.0.0", "0.11.38-local.1"] {
            XCTAssertFalse(RemoteShrunkPages.isExpected(from: version), version)
        }
    }

    @MainActor
    func testASmallPictureIsHeldOnlyForAMoment() async throws {
        let pages = RemoteShrunkPages(), start = ContinuousClock.now
        let whole = try await Self.frame(1, Self.page()), small = try await Self.frame(2, Self.page(at: 0.5))
        let larger = try await Self.frame(3, Self.page(at: 0.547)), back = try await Self.frame(4, Self.page())
        let resizedPage = try await Self.frame(5, Self.page(at: 0.5), viewport: 640)
        let noBar = try await Self.frame(6, Self.page(at: 0.5), viewport: 1_265, columns: 123)
        func verdict(_ frame: RemoteBrowserModel.Frame, after wait: Duration = .zero) async -> RemoteShrunkPages.Verdict {
            await pages.verdict(on: frame) { start + wait }
        }
        let early = await verdict(small)
        XCTAssertEqual(early, .draw, "nothing is shown yet")
        pages.shown(whole)
        XCTAssertEqual(pages.rest(now: start), .zero)
        let held = await verdict(small)
        XCTAssertEqual(held, .hold)
        XCTAssertEqual(pages.rest(now: start), RemoteShrunkPages.patience)
        let again = await verdict(larger, after: .milliseconds(300))
        XCTAssertEqual(again, .hold)
        let asked = await verdict(small, after: RemoteShrunkPages.patience)
        XCTAssertEqual(asked, .ask, "a page that stays small is asked for once more")
        XCTAssertEqual(pages.rest(now: start + RemoteShrunkPages.patience), RemoteShrunkPages.limit - RemoteShrunkPages.patience)
        let still = await verdict(small, after: .seconds(1))
        XCTAssertEqual(still, .hold)
        let late = await verdict(small, after: RemoteShrunkPages.limit)
        XCTAssertEqual(late, .draw, "a page that is small for good is shown")
        let usual = await verdict(back, after: .seconds(3))
        XCTAssertEqual(usual, .draw)
        let next = await verdict(small, after: .seconds(4))
        XCTAssertEqual(next, .hold, "the time counts anew")
        let barless = await verdict(noBar, after: .milliseconds(4_100))
        XCTAssertEqual(barless, .hold, "a picture without the scroll bar is of the same page")
        pages.settle()
        XCTAssertEqual(pages.rest(now: start + .seconds(4)), .zero)
        let anew = await verdict(small, after: .seconds(9))
        XCTAssertEqual(anew, .hold, "the page came back whole in between")
        pages.settle()
        let resized = await verdict(resizedPage, after: .seconds(4))
        XCTAssertEqual(resized, .draw, "a page of another size is no small picture of this one")
        pages.forget()
        let after = await verdict(small)
        XCTAssertEqual(after, .draw)
    }

    @MainActor
    func testAnEmptyPictureBetweenTwoPagesIsHeldForAMoment() async throws {
        let pages = RemoteShrunkPages(), start = ContinuousClock.now
        let page = Self.page(), empty = page.map { _ in UInt8(255) }, dark = page.map { _ in UInt8(18) }
        let shown = try await Self.frame(1, page), white = try await Self.frame(2, empty)
        let next = try await Self.frame(3, Self.page(other: true)), black = try await Self.frame(4, dark)
        func verdict(_ frame: RemoteBrowserModel.Frame, after wait: Duration) async -> RemoteShrunkPages.Verdict {
            await pages.verdict(on: frame) { start + wait }
        }
        pages.shown(shown)
        let first = await verdict(white, after: .zero)
        XCTAssertEqual(first, .hold)
        XCTAssertEqual(pages.rest(now: start), RemoteShrunkPages.patience)
        let filled = await verdict(next, after: .milliseconds(200))
        XCTAssertEqual(filled, .draw)
        pages.shown(shown)
        _ = await verdict(white, after: .seconds(1))
        let still = await verdict(black, after: .milliseconds(1_300))
        XCTAssertEqual(still, .hold)
        let late = await verdict(white, after: .seconds(1) + RemoteShrunkPages.patience)
        XCTAssertEqual(late, .draw, "a page that stays empty is shown")
        pages.shown(shown)
        var otherTab = white
        otherTab.tabID = "other"
        let elsewhere = await verdict(otherTab, after: .seconds(2))
        XCTAssertEqual(elsewhere, .draw, "another tab that is empty is shown at once")
        pages.shown(white)
        let after = await verdict(black, after: .seconds(3))
        XCTAssertEqual(after, .draw, "nothing is lost when an empty page follows an empty one")
    }

    @MainActor
    func testAPageThatIsTheSameAgainWaitsForItsSharpPicture() async throws {
        let pages = RemoteShrunkPages(), start = ContinuousClock.now
        let whole = try await Self.frame(1, Self.page()), small = try await Self.frame(2, Self.page(at: 0.5))
        let soft = try await Self.frame(3, Self.page().map { $0 > 200 ? $0 - 1 : $0 + 1 })
        let other = try await Self.frame(4, Self.page(from: 6))
        func verdict(_ frame: RemoteBrowserModel.Frame, after wait: Duration) async -> RemoteShrunkPages.Verdict {
            await pages.verdict(on: frame) { start + wait }
        }
        pages.shown(whole)
        let plain = await verdict(soft, after: .zero)
        XCTAssertEqual(plain, .draw, "no small picture came before it")
        let held = await verdict(small, after: .zero)
        XCTAssertEqual(held, .hold)
        let same = await verdict(soft, after: .milliseconds(100))
        XCTAssertEqual(same, .hold)
        let changed = await verdict(other, after: .milliseconds(200))
        XCTAssertEqual(changed, .draw, "a page that changed is shown at once")
        _ = await verdict(small, after: .milliseconds(300))
        let settled = await verdict(soft, after: .milliseconds(900))
        XCTAssertEqual(settled, .draw)
    }

    @MainActor
    func testAskingForAnotherPictureChangesThePageByOneRow() {
        let browser = RemoteBrowserModel()
        var heights: [Int] = []
        browser.send = { request, _ in if case let .watchTab(_, _, _, _, viewport, _, _) = request { heights.append(viewport?.height ?? 0) } }
        browser.show(taskID: "task", tabID: "tab")
        browser.setPanelSize(width: 1_200, height: 800, scale: 1)
        let start = ContinuousClock.now
        browser.askForAnotherPicture(at: start)
        XCTAssertNil(browser.viewportNote)
        browser.askForAnotherPicture(at: start + .seconds(1))
        XCTAssertEqual(heights.suffix(2), [800, 799], "a second window or the next small picture doesn't ask again at once")
        browser.askForAnotherPicture(at: start + RemoteBrowserModel.askRest)
        XCTAssertEqual(heights.suffix(3), [800, 799, 800])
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

private extension RemotePageLight {
    func isSmall(after page: RemotePageLight) -> Bool { sight(after: page) == .small }
}
