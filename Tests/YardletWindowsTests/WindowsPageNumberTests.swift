import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPageNumberTests: XCTestCase {
    func testNumbersAPageMadeUpDoNotEndTheApp() {
        let most = WebPageWheelAnswer("[9223372036854775807,9223372036854775807]")
        let least = WebPageWheelAnswer("[-9223372036854775808,-9223372036854775808]")
        XCTAssertNotNil(most)
        XCTAssertNotNil(least)
        var turns = WebPageWheelTurns()
        turns.turned(by: 120)
        for _ in 1...3 {
            XCTAssertEqual(turns.heard([most, most, nil]), Array(repeating: .zoomIn, count: WebPageZoom.steps.count))
            XCTAssertEqual(turns.heard([least, least]), Array(repeating: .zoomOut, count: WebPageZoom.steps.count))
        }
    }

    func testOnlyAPairOfWholeNumbersIsAnAnswer() {
        for text in [nil, "", "null", "[]", "[1]", "[1,2,3]", "[1.5,2]", "[\"1\",2]", "[1e30,1]", "[null,1]", "{}", "\"PDF\"",
                     "[1,2"] {
            XCTAssertNil(WebPageWheelAnswer(text), text ?? "nothing")
        }
        XCTAssertEqual(WebPageWheelAnswer("[ -120 , 0 ]")?.seen, -120)
        XCTAssertEqual(WebPageWheelAnswer("\"pdf\"")?.isPDF, true)
    }

    func testAWheelThatDidNotTurnIsNotWaitedFor() {
        var turns = WebPageWheelTurns()
        turns.turned(by: 0)
        XCTAssertFalse(turns.isWaiting)
        turns.turned(by: 120)
        turns.turned(by: -120)
        XCTAssertEqual(turns.heard([WebPageWheelAnswer("[0,0]")]), [])
        XCTAssertFalse(turns.isWaiting)
    }

    func testAZoomOutsideTheStepsComesBackToThem() {
        for (percent, larger, smaller) in [(-1, 25, 25), (0, 25, 25), (24, 25, 25), (105, 110, 100), (500, 500, 400),
                                           (Int.max, 500, 500)] {
            XCTAssertEqual(WebPageZoom.after(.zoomIn, at: percent), larger, "\(percent)")
            XCTAssertEqual(WebPageZoom.after(.zoomOut, at: percent), smaller, "\(percent)")
            XCTAssertEqual(WebPageZoom.after(.reset, at: percent), 100)
        }
    }

    func testAZoomedPageIsAtLeastOnePixel() throws {
        let words = WebPageZoom.metrics(width: 1_000.4, height: 0, percent: 300)
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(words.utf8))
        XCTAssertEqual(value["width"]?.integerValue, 334)
        XCTAssertEqual(value["height"]?.integerValue, 1)
        XCTAssertTrue(words.contains("\"scale\":3.0"), words)
    }

    func testTheFilesForAPageKeepTheirNames() throws {
        let paths = ["C:\\문서\\새 \"글\" 😀.txt", "\\\\server\\share\\a.png", "C:\\a\u{7}\n.txt"]
        let request = try JSONDecoder().decode(JSONValue.self, from: Data(WebPageRules.fileInput(.max, paths: paths).utf8))
        XCTAssertEqual(request["backendNodeId"]?.integerValue, Int64.max)
        XCTAssertEqual(request["files"]?.arrayValue?.compactMap(\.stringValue), paths)
        let none = try JSONDecoder().decode(JSONValue.self, from: Data(WebPageRules.fileInput(0, paths: []).utf8))
        XCTAssertEqual(none["files"]?.arrayValue?.count, 0)
    }

    func testAPageCannotMakeUpAFieldOfAnotherKind() {
        let password = WebPageWatch.field(#"{"kind":2,"moved":true}"#)
        XCTAssertEqual(password?.kind, BrowserEditableField.password.rawValue)
        XCTAssertEqual(password?.moved, true)
        XCTAssertEqual(WebPageWatch.field(#"{"kind":0,"moved":"true"}"#)?.moved, false)
        XCTAssertEqual(WebPageWatch.field(#"{"kind":8}"#)?.kind, BrowserEditableField.search.rawValue)
        for payload in ["", "null", "{}", #"{"kind":9}"#, #"{"kind":-1}"#, #"{"kind":9223372036854775807}"#, #"{"kind":"2"}"#,
                        #"[2,true]"#] {
            XCTAssertNil(WebPageWatch.field(payload), payload)
        }
    }

    func testEveryFrameOfAPageIsFollowed() throws {
        let inner = #"{"frame":{"id":"B"},"childFrames":[{"frame":{"id":"C"}}]}"#
        let tree = #"{"frame":{"id":"A"},"childFrames":["# + inner + #",{"frame":{}},{"frame":{"id":"D"}}]}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(tree.utf8))
        XCTAssertEqual(WebPageWatch.frames(value), ["A", "B", "C", "D"])
        XCTAssertEqual(WebPageWatch.frames(.null), [])
    }

    func testALimitBarFillsNoMoreThanItsCells() {
        func filled(_ fraction: Double, _ cells: Int) -> [Int] {
            let bar = LimitBar.blocks(fraction, cells: cells)
            XCTAssertTrue(bar.filled.allSatisfy { $0 == "█" } && bar.rest.allSatisfy { $0 == "░" })
            return [bar.filled.count, bar.rest.count]
        }
        XCTAssertEqual(filled(0, 10), [0, 10])
        XCTAssertEqual(filled(0.04, 10), [0, 10])
        XCTAssertEqual(filled(0.5, 9), [5, 4])
        XCTAssertEqual(filled(1, 10), [10, 0])
        XCTAssertEqual(filled(7.5, 10), [10, 0])
        XCTAssertEqual(filled(-3, 10), [0, 10])
        XCTAssertEqual(filled(0.5, 0), [0, 0])
    }

    func testAWindowComesBackOntoTheScreenThatIsLeft() {
        typealias Frame = DesktopWindowPlacement.Frame
        func fitted(_ frame: Frame, _ area: Frame) -> Frame {
            DesktopWindowPlacement(frame: frame, isMaximized: true)
                .fitted(into: area, minimumWidth: 700, minimumHeight: 500).frame
        }
        let left = Frame(x: -1_920, y: -200, width: 1_920, height: 1_080)
        XCTAssertEqual(fitted(Frame(x: 4_000, y: 3_000, width: 800, height: 600), left),
                       Frame(x: -800, y: 280, width: 800, height: 600))
        XCTAssertEqual(fitted(Frame(x: -9_000, y: -9_000, width: 10, height: 10), left),
                       Frame(x: -1_920, y: -200, width: 700, height: 500))
        let small = Frame(x: 0, y: 0, width: 600, height: 400)
        XCTAssertEqual(fitted(Frame(x: 50, y: 50, width: 800, height: 600), small), small)
    }

    func testASidebarKeepsAUsableWidth() {
        let widths: [(Double, Double)] = [(-5, 240), (0, 240), (300.4, 300), (519.6, 520), (.infinity, 520)]
        for (width, expected) in widths {
            XCTAssertEqual(DesktopSidebarWidth.clamped(width), expected)
        }
    }

    func testAClickOnTheEdgeOfAHostsPageCounts() throws {
        let fit = try XCTUnwrap(RemotePageFit(width: 400, height: 800, area: (640, 400)))
        XCTAssertEqual(fit.point(x: 220, y: 0)?.x, 0)
        XCTAssertEqual(fit.point(x: 420, y: 400)?.x, 200)
        XCTAssertNil(fit.point(x: 420.5, y: 400))
        XCTAssertNil(fit.point(x: 300, y: -0.5))
        let areas: [(width: Double, height: Double)] = [(0, 400), (640, 0), (-1, 400), (.nan, 400)]
        for area in areas { XCTAssertNil(RemotePageFit(width: 400, height: 800, area: area)) }
    }
}
