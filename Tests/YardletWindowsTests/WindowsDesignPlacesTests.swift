import Foundation
import XCTest
@testable import NativeHarnessClient

private struct ListedMailbox: MailAccountTransport {
    let listed: [MailFolder]

    func folders() async throws -> [MailFolder] { listed }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw MailFailure(kind: .unavailable, message: draftID) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: "1", changed: false, arrivedThreadIDs: [])
    }
}

@MainActor
final class WindowsDesignPlacesTests: XCTestCase {
    func testTheConnectPageOffersOnlyServicesThisAppCanSetUp() {
        XCTAssertEqual(ConnectableService.offered(for: .mail).map(\.presetID), ["gmail", "outlook-mail", "imap-mail"])
        XCTAssertEqual(ConnectableService.offered(for: .calendar).map(\.presetID), ["google-calendar", "outlook-calendar"])
        XCTAssertTrue(ConnectableService.offered(for: .tasks).isEmpty)
        XCTAssertTrue(ConnectableService.offered(for: .notes).isEmpty)
        for service in [SidebarTab.mail, .calendar].flatMap(ConnectableService.offered) {
            XCTAssertNotNil(ConnectorPreset.preset(id: service.presetID), service.presetID)
            XCTAssertFalse(service.detail.contains("Mac"), service.detail)
        }
        XCTAssertEqual(SidebarTab.mail.connectHeading, L10n.string("Connect your mail"))
        XCTAssertEqual(SidebarTab.calendar.connectHeading, L10n.string("Connect your calendar"))
        XCTAssertNotEqual(SidebarTab.mail.connectExplanation, SidebarTab.calendar.connectExplanation)
    }

    func testAKeptMailFolderWaitsForItsAccountAndIsForgottenOnceItIsGone() async {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let kept = SidebarTabMemory.MailFolder(accountID: account.id, folderID: "Projects")
        let gone = SidebarTabMemory.MailFolder(accountID: account.id, folderID: "Gone")
        let other = SidebarTabMemory.MailFolder(accountID: UUID(), folderID: "Projects")
        let center = MailboxCenter(defaults: nil)
        XCTAssertEqual(kept.step(in: center), .waits)
        center.setEnabled(true)
        XCTAssertEqual(kept.step(in: center), .waits)
        let folder = MailFolder(id: "Projects", name: "Projects", role: .label, unreadCount: nil)
        center.setAccounts([(account, ListedMailbox(listed: [folder]))])
        XCTAssertEqual(kept.step(in: center), .waits)
        XCTAssertEqual(other.step(in: center), .forgets)
        await center.refresh()
        XCTAssertEqual(kept.step(in: center), .opens)
        XCTAssertEqual(gone.step(in: center), .forgets)
    }

    func testAnUnknownCalendarSpanIsNotRestored() {
        var memory = SidebarTabMemory()
        XCTAssertNil(memory.restoredSpan)
        memory.calendarSpan = CalendarSpan.day.rawValue
        XCTAssertEqual(memory.restoredSpan, .day)
        memory.calendarSpan = "decade"
        XCTAssertNil(memory.restoredSpan)
    }

    func testEachMailFolderGetsTheToolsThatDoSomethingThere() {
        func symbols(_ role: MailFolderRole) -> [MailThreadTool] { MailThreadTool.symbols(in: role, hasOriginal: false) }
        XCTAssertEqual(symbols(.inbox), [.archive, .read, .star])
        XCTAssertEqual(symbols(.trash), [.read])
        for role in [MailFolderRole.starred, .sent, .drafts, .archive, .spam, .label] {
            XCTAssertEqual(symbols(role), [.read, .star], "\(role)")
            XCTAssertEqual(MailThreadTool.worded(in: role, trim: .none), role == .spam ? .notSpam : nil, "\(role)")
        }
        XCTAssertEqual(MailThreadTool.symbols(in: .trash, hasOriginal: true), [.read, .openOriginal])
        XCTAssertEqual(MailThreadTool.worded(in: .trash, trim: .extras), .untrash)
    }

    func testTheMailToolsLoseTheirStatusFirstAndTheirWordsLast() {
        let trims = [MailToolTrim.none, .extras, .labels]
        XCTAssertEqual(trims.map(\.showsStatus), [true, false, false])
        XCTAssertEqual(trims.map(\.showsWords), [true, true, false])
        XCTAssertNil(MailThreadTool.worded(in: .spam, trim: .labels))
        XCTAssertNil(MailThreadTool.worded(in: .trash, trim: .labels))
    }

    func testADayIsSpokenWithItsWeekdayAndItsNumber() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 24, hour: 12)))
        XCTAssertEqual(CalendarText.dayName(day, calendar: calendar), CalendarText.weekday(day, calendar: calendar) + " 24")
    }

    func testANewTaskNamesWhereItWillRun() {
        let draft = NewTaskDraft()
        let office = Project(name: "Office", primaryRoot: URL(filePath: "C:/work/office", directoryHint: .isDirectory))
        let shop = Project(name: "Shop", primaryRoot: URL(filePath: "C:/work/shop", directoryHint: .isDirectory))
        XCTAssertEqual(draft.placeName(in: [office]), L10n.string("Choose project"))
        draft.workspaceURL = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        XCTAssertEqual(draft.placeName(in: [office]), "shop")
        XCTAssertEqual(draft.placeName(in: [office, shop]), "Shop")
        draft.projectID = office.id
        XCTAssertEqual(draft.project(in: [office, shop])?.id, office.id)
        draft.chooseChat()
        XCTAssertEqual(draft.placeName(in: [office, shop]), L10n.string("Chat (no project)"))
    }

    func testAHomeCardsButtonsGoBelowWhenTheWordsWouldGetTooNarrow() {
        func beside(_ width: CGFloat) -> Bool {
            NewTaskHomeLayout.fitsBeside(width: width, actions: 120, spacing: 14, minimumWords: 220)
        }
        XCTAssertTrue(beside(354))
        XCTAssertFalse(beside(353))
    }

    func testTheRailsTextLinesUpWithItsTitlesAtEveryTextSize() {
        XCTAssertEqual(SessionRailInfoGroup.titleLeading(inset: 12, icon: 18, gap: 10, scale: 1), 40)
        XCTAssertEqual(SessionRailInfoGroup.titleLeading(inset: 12, icon: 18, gap: 10, scale: 2), 58)
    }

    func testAThemeMadeForOneModeKeepsItsSwatchInTheOther() {
        for mode in ThemeMode.allCases {
            XCTAssertEqual(YardletAccentPreference.moss.swatchPalette(in: mode), .moss)
            XCTAssertEqual(YardletAccentPreference.abyss.swatchPalette(in: mode), .abyss)
            XCTAssertEqual(YardletAccentPreference.system.swatchPalette(in: mode), .standard(in: mode))
            let ink = YardletAccentPreference.ink.swatchPalette(in: mode)
            XCTAssertEqual(ink.main, DesignPalette.standard(in: mode).main)
            XCTAssertEqual(ink.accent, YardletAccentPreference.ink.colors(in: mode).accent)
            XCTAssertEqual(YardletAccentPreference.nord.swatchPalette(in: mode).main,
                           YardletAccentPreference.nord.colors(in: mode).background)
        }
    }
}
