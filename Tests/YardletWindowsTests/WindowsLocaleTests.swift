import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLocaleTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_798_333_200)

    func testTheAppsLanguageJoinsTheComputersRegion() {
        XCTAssertEqual(WindowsLocale.identifier(computer: "ko-KR", shown: "ko"), "ko-KR")
        XCTAssertEqual(WindowsLocale.identifier(computer: "ko-KR", shown: "en"), "en-KR")
        XCTAssertEqual(WindowsLocale.identifier(computer: "en-US", shown: "zh-Hans"), "zh-Hans-US")
        XCTAssertEqual(WindowsLocale.identifier(computer: "de-DE", shown: nil), "de-DE")
    }

    func testTheAppWritesDatesInThatLanguage() {
        let locale = WindowsLocale.current
        XCTAssertEqual(WindowsLocale.calendar.locale, locale)
        XCTAssertEqual(MailText.messageTime(date),
                       Date.FormatStyle(locale: locale).year().month(.abbreviated).day().weekday(.abbreviated).hour().minute()
                           .format(date))
        XCTAssertEqual(MailText.listTime(date, now: date), Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
            .format(date))
    }

    func testTimesFollowANewTimeZone() {
        let before = TimeZone.current.identifier, calendar = WindowsLocale.calendar
        defer { WindowsTimeZone.use(before) }
        func words() -> String { ScheduleDateFormatters.shared.formatter(.time, calendar: calendar).string(from: date) }
        XCTAssertEqual(WindowsTimeZone.use("Asia/Tokyo"), "Asia/Tokyo")
        XCTAssertEqual(calendar.component(.hour, from: date), 10)
        let tokyo = words()
        WindowsTimeZone.use("America/New_York")
        XCTAssertEqual(calendar.component(.hour, from: date), 20)
        XCTAssertNotEqual(words(), tokyo)
    }

    func testOnlyAnotherLanguageNeedsARestart() throws {
        let shown = try XCTUnwrap(L10n.shownLocalization).lowercased()
        let named = AppLanguagePreference.availableCases.filter { $0 != .system }
        XCTAssertTrue(named.contains { $0.rawValue.lowercased() == shown })
        for language in named {
            XCTAssertEqual(language.changesShownLanguage(), language.rawValue.lowercased() != shown, language.rawValue)
        }
    }

    func testAKoreanAgeReadsAsKorean() {
        let ago = RelativeTime.ago(date.addingTimeInterval(-46_800), relativeTo: date, locale: Locale(identifier: "ko-KR"))
        XCTAssertEqual(ago, "13시간 전")
    }
}
