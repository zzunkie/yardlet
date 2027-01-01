import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class DesignSharedRulesTests: XCTestCase {
    func testTheCalendarPageOffersThisMacsOwnCalendarsToo() {
        XCTAssertEqual(ConnectableService.offered(for: .mail).map(\.presetID), ["gmail", "outlook-mail", "imap-mail"])
        XCTAssertEqual(ConnectableService.offered(for: .calendar).map(\.presetID),
                       ["google-calendar", "outlook-calendar", "apple-calendar"])
    }

    func testARequestsFolderIsShortenedToTheHomeFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(RequestLocation.abbreviated(home), "~")
        XCTAssertEqual(RequestLocation.abbreviated(home + "/shop"), "~/shop")
        XCTAssertEqual(RequestLocation.abbreviated(home + "s/shop"), home + "s/shop")
    }

    func testTheSidebarThePersonReopenedStaysUntilThereIsRoom() {
        XCTAssertTrue(NarrowWindowLayout.keepsSidebar(false, after: .toggled(shows: true), crowds: true))
        XCTAssertTrue(NarrowWindowLayout.keepsSidebar(false, after: .revealed, crowds: true))
        XCTAssertFalse(NarrowWindowLayout.keepsSidebar(false, after: .revealed, crowds: false))
        XCTAssertFalse(NarrowWindowLayout.keepsSidebar(true, after: .roomChanged, crowds: false))
    }

    func testTheMailToolsFollowTheFolderAndTheRoom() {
        XCTAssertEqual(MailThreadTool.symbols(in: .inbox, hasOriginal: true), [.archive, .read, .star, .openOriginal])
        XCTAssertEqual(MailThreadTool.symbols(in: .trash, hasOriginal: false), [.read])
        XCTAssertEqual(MailThreadTool.worded(in: .spam, trim: .extras), .notSpam)
        XCTAssertNil(MailThreadTool.worded(in: .spam, trim: .labels))
    }

    func testAHomeCardAsksWithItsDetailItsReasonOrItsState() {
        let folder = URL(filePath: "/tmp/shop")
        let session = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: folder, title: "Upload",
                                    titleOrigin: .provider, status: .failed)
        let failed = DeskWaitingItem(session: session, kind: .stopped(.failed(message: nil)))
        let asks = DeskWaitingItem(session: session, kind: .request(.awaitingApproval))
        let command = NewTaskHomeRequestLine(text: "npm test", kind: .command, reason: "Run the tests?")
        XCTAssertEqual(failed.ask(asking: nil, detail: nil), L10n.string("Stopped without giving a reason"))
        XCTAssertEqual(failed.ask(asking: nil, detail: DeskWaitingDetail(text: "Overloaded")), "Overloaded")
        XCTAssertEqual(asks.ask(asking: command, detail: DeskWaitingDetail(text: "npm test", isCommand: true)), "Run the tests?")
        XCTAssertEqual(asks.ask(asking: nil, detail: nil), asks.label(asking: nil))
    }

    func testARailsTextLinesUpWithItsTitles() {
        XCTAssertEqual(SessionRailInfoLayout.titleLeading(1), ParitySpace.s12 + SessionRailInfoLayout.icon + SessionRailInfoLayout.iconGap)
    }

    func testAThemesSwatchKeepsItsOwnColorsInBothModes() {
        for mode in ThemeMode.allCases {
            XCTAssertEqual(YardletAccentPreference.plum.swatchPalette(in: mode), .plum)
            XCTAssertEqual(YardletAccentPreference.system.swatchPalette(in: mode), .standard(in: mode))
        }
    }
}
