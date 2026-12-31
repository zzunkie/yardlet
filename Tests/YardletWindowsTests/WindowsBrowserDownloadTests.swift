import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsBrowserDownloadTests: XCTestCase {
    private final class FakeConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        func send(_ command: BrowserHostCommand) { sent.append(command) }
        func terminate() {}
    }

    private func file(_ id: Int, _ state: BrowserDownload.State = .inProgress) -> BrowserDownload {
        BrowserDownload(id: id, state: state, fileName: "\(id).zip", path: "C:\\Downloads\\\(id).zip", receivedBytes: 1, totalBytes: 2)
    }

    func testARowStaysWithTheTabThatDownloads() {
        var rows = BrowserDownloadRows()
        XCTAssertTrue(rows.note(file(1, .started), of: 7, isShown: true))
        XCTAssertFalse(rows.note(file(1, .started), of: 8, isShown: false), "a tab that is not shown gets no row")
        XCTAssertTrue(rows.note(file(1), of: 7, isShown: false), "a row goes on when another tab is shown")
        XCTAssertEqual(rows.rows, [.init(tab: 7, download: file(1))])
        rows.endRunning(outside: [7])
        XCTAssertTrue(rows.rows[0].isRunning)
        rows.endRunning(outside: [8])
        XCTAssertEqual(rows.rows.map(\.download.state), [.interrupted])
        rows.remove(1, of: 8)
        XCTAssertEqual(rows.rows.count, 1)
        rows.remove(1, of: 7)
        XCTAssertTrue(rows.rows.isEmpty)
    }

    func testAFinishedRowOutlivesItsTab() {
        var rows = BrowserDownloadRows()
        _ = rows.note(file(1, .completed), of: 7, isShown: true)
        rows.endRunning(outside: [])
        XCTAssertEqual(rows.rows.map(\.download.state), [.completed])
    }

    func testTheLastThreeDownloadsHaveRows() {
        var rows = BrowserDownloadRows()
        for id in 1...4 { _ = rows.note(file(id, .started), of: 7, isShown: true) }
        XCTAssertEqual(rows.rows.map(\.download.id), [2, 3, 4])
        XCTAssertTrue(rows.note(file(1), of: 7, isShown: true))
        XCTAssertEqual(rows.rows.map(\.download.id), [2, 3, 4], "progress brings no row back")
    }

    func testTheKeyboardGoesToTheSameRowOrToAFinishedNeighbour() {
        var rows = BrowserDownloadRows()
        for (id, state) in [(1, BrowserDownload.State.completed), (2, .started), (3, .completed)] {
            _ = rows.note(file(id, state), of: 7, isShown: true)
        }
        let before = rows.rows
        rows.remove(1, of: 7)
        XCTAssertNil(rows.heir(of: before[0], at: 0), "“Cancel” of a running download is nobody's heir")
        _ = rows.note(file(2, .completed), of: 7, isShown: true)
        XCTAssertEqual(rows.heir(of: before[1], at: 0)?.download.state, .completed, "a row that has ended keeps the keyboard")
        XCTAssertEqual(rows.heir(of: before[0], at: 0)?.download.id, 2)
        rows.remove(3, of: 7)
        XCTAssertEqual(rows.heir(of: before[2], at: 1)?.download.id, 2, "after the last row comes the one before it")
        rows.remove(2, of: 7)
        XCTAssertNil(rows.heir(of: before[1], at: 0))
    }

    func testAnAttachmentTakenOffHandsTheKeyboardToTheNextOne() {
        XCTAssertEqual(ComposerAttachments.heir(of: 0, among: 2), 0)
        XCTAssertEqual(ComposerAttachments.heir(of: 2, among: 2), 1)
        XCTAssertNil(ComposerAttachments.heir(of: 0, among: 0))
    }

    func testADownloadInANewTabIsToldBeforeTheTabCloses() throws {
        let connection = FakeConnection(), session = UUID()
        let client = BrowserHostClient(idleGrace: .seconds(60)) { connection }
        let opener = try client.openTab(forSession: session, url: "https://a.test", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: opener.id, url: "https://a.test/"))
        var told: [String] = []
        let token = client.addDownloadObserver(forSession: session) { tab, download in
            told.append("\(tab.id) \(download.state.rawValue) \(client.tabs(forSession: session).count)")
        }
        let popup: BrowserTabID = 1_000_001
        connection.eventHandler?(.popupOpened(tab: popup, opener: opener.id, url: "https://a.test/a.zip", background: false))
        XCTAssertTrue(opener.openedTabs.contains(popup))
        connection.eventHandler?(.download(tab: popup, download: file(1, .started)))
        connection.eventHandler?(.download(tab: popup, download: file(1, .completed)))
        XCTAssertEqual(told, ["\(popup) started 2", "\(popup) completed 2"])
        XCTAssertEqual(client.tabs(forSession: session).map(\.id), [opener.id], "a tab that only downloaded closes")
        XCTAssertTrue(client.tab(forSession: session) === opener)
        client.removeDownloadObserver(token, forSession: session)
        connection.eventHandler?(.download(tab: opener.id, download: file(2, .started)))
        XCTAssertEqual(told.count, 2)
    }
}
