import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTopLoadingTests: XCTestCase {
    func testAnotherComputersPageIsAskedForTwoScreensBeforeTheTop() {
        let reach = TranscriptTopLoading.reach(ahead: 800)
        XCTAssertEqual(reach, 1_600)
        XCTAssertEqual(TranscriptTopLoading.reach(ahead: 60), TranscriptTopLoading.reach)
        var loading = TranscriptTopLoading()
        XCTAssertFalse(loading.shouldLoad(offset: 1_700, reach: reach, userDriven: true, key: "c3|t20"))
        XCTAssertTrue(loading.shouldLoad(offset: 1_500, reach: reach, userDriven: true, key: "c3|t20"))
        loading.readerBeganScrolling()
        XCTAssertFalse(loading.shouldLoad(offset: 0, reach: reach, userDriven: true, key: "c3|t20"), "on its way")
        XCTAssertFalse(loading.shouldLoad(offset: 3_000, reach: reach, userDriven: false, key: "c2|t10"))
        XCTAssertTrue(loading.shouldLoad(offset: 1_590, reach: reach, userDriven: true, key: "c2|t10"))
    }

    func testAPageThatDidNotComeIsAskedForAgainWhenTheReaderGoesOn() {
        var loading = TranscriptTopLoading()
        XCTAssertTrue(loading.shouldLoad(offset: 100, reach: 1_600, userDriven: true, key: "c3|t20"))
        loading.loadEnded(at: "c3|t20")
        XCTAssertNil(loading.inFlight)
        XCTAssertFalse(loading.shouldLoad(offset: 90, reach: 1_600, userDriven: true, key: "c3|t20"), "not by itself")
        loading.readerBeganScrolling()
        XCTAssertTrue(loading.shouldLoad(offset: 80, reach: 1_600, userDriven: true, key: "c3|t20"))
        loading.loadEnded(at: "c2|t10")
        XCTAssertEqual(loading.inFlight, "c3|t20")
    }

    func testAKeyOrTheScrollBarAsksForTheNextPageAfterAShortOne() {
        var loading = TranscriptTopLoading()
        XCTAssertTrue(loading.shouldLoad(offset: 0, reach: 1_600, userDriven: true, key: "c3|t20"))
        loading.scrolled(byReader: false, goesOn: false)
        XCTAssertFalse(loading.shouldLoad(offset: 700, reach: 1_600, userDriven: false, key: "c2|t10"), "the page moves by itself")
        loading.scrolled(byReader: true, goesOn: true)
        XCTAssertTrue(loading.shouldLoad(offset: 500, reach: 1_600, userDriven: true, key: "c2|t10"))
        loading.loadEnded(at: "c2|t10")
        loading.scrolled(byReader: true, goesOn: true)
        XCTAssertFalse(loading.shouldLoad(offset: 300, reach: 1_600, userDriven: true, key: "c2|t10"), "the same stroke")
        loading.scrolled(byReader: false, goesOn: false)
        loading.scrolled(byReader: true, goesOn: false)
        XCTAssertTrue(loading.shouldLoad(offset: 200, reach: 1_600, userDriven: true, key: "c2|t10"))
    }
}
