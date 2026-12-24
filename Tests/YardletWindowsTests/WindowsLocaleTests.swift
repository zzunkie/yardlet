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
