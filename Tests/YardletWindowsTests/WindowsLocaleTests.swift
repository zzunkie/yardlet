import Foundation
import FoundationNetworking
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

    func testSimplifiedChineseIsKeptOnATraditionalChineseComputer() {
        XCTAssertEqual(WindowsLocale.identifier(computer: "zh-TW", shown: "zh-Hans"), "zh-Hans-TW")
        XCTAssertEqual(WindowsLocale.identifier(computer: "zh-HK", shown: "zh-hans"), "zh-hans-HK")
        XCTAssertEqual(WindowsLocale.identifier(computer: "zh-CN", shown: "zh-Hans"), "zh-CN")
        XCTAssertEqual(WindowsLocale.identifier(computer: "zh-SG", shown: "zh-Hans"), "zh-SG")
        XCTAssertEqual(WindowsLocale.identifier(computer: "zh-TW", shown: "ko"), "ko-TW")
        XCTAssertEqual(WindowsLocale.identifier(computer: "en-GB", shown: "en"), "en-GB")
    }

    func testSuggestionsAskInTheShownLanguage() throws {
        for (shown, code) in [("ko", "ko"), ("en", "en"), ("ja", "en"), (nil, "en")] as [(String?, String)] {
            let request = try XCTUnwrap(BrowserSearchSuggestService.request(
                for: "날씨", korean: BrowserAddressAutocomplete.asksInKorean(shown: shown)))
            let items = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems)
            XCTAssertEqual(items.first { $0.name == "hl" }?.value, code, shown ?? "")
        }
    }

    func testAClockChosenInWindowsIsKept() {
        func identifier(_ computer: String, _ shortTime: String, shown: String? = nil) -> String {
            WindowsLocale.identifier(computer: computer, shown: shown, shortTime: shortTime)
        }
        XCTAssertEqual(identifier("ko-KR", "tt h:mm"), "ko-KR")
        XCTAssertEqual(identifier("ko-KR", "HH:mm"), "ko-KR-u-hc-h23")
        XCTAssertEqual(identifier("ko-KR", "HH:mm", shown: "en"), "en-KR-u-hc-h23")
        XCTAssertEqual(identifier("de-DE", "HH:mm"), "de-DE")
        XCTAssertEqual(identifier("fr-FR", "HH 'h' mm"), "fr-FR")
        XCTAssertEqual(identifier("ja-JP", "tt h:mm"), "ja-JP-u-hc-h12")
        XCTAssertEqual(identifier("es-ES_tradnl", "h:mm tt"), "es-ES-u-hc-h12")
        XCTAssertEqual(identifier("ko-KR", ""), "ko-KR")
    }

    func testTimesFollowAnotherClockWhileTheAppRuns() {
        let before = WindowsLocale.current.identifier
        defer { _ = WindowsLocale.use(before) }
        func words() -> [String] {
            [MailText.listTime(date, now: date),
             ScheduleDateFormatters.shared.formatter(.time, calendar: WindowsLocale.calendar).string(from: date)]
        }
        _ = WindowsLocale.use("en-US")
        XCTAssertFalse(WindowsLocale.use("en-US"))
        let told = expectation(forNotification: NSLocale.currentLocaleDidChangeNotification, object: nil)
        for time in words() { XCTAssertTrue(time.hasSuffix("M"), time) }
        XCTAssertTrue(WindowsLocale.use("en-US-u-hc-h23"))
        wait(for: [told], timeout: 30)
        for time in words() { XCTAssertFalse(time.hasSuffix("M"), time) }
        XCTAssertEqual(WindowsLocale.calendar.locale, WindowsLocale.current)
    }

    @MainActor
    func testTheWeekStartsOnWindowsDayAndTheCalendarFollows() {
        XCTAssertEqual(["0", "5", "6", "7", ""].map(WindowsLocale.firstWeekday), [2, 7, 1, nil, nil])
        let before = (WindowsLocale.current.identifier, WindowsLocale.calendar.firstWeekday)
        defer { _ = WindowsLocale.use(before.0, firstWeekday: before.1) }
        _ = WindowsLocale.use("en-US", firstWeekday: 1)
        let window = CalendarWindowState(now: { [date] in date })
        XCTAssertEqual(window.days.first.map { window.calendar.component(.weekday, from: $0) }, 1)
        XCTAssertTrue(WindowsLocale.use("en-US", firstWeekday: 2))
        XCTAssertFalse(WindowsLocale.use("en-US", firstWeekday: 2))
        XCTAssertEqual(window.days.first.map { window.calendar.component(.weekday, from: $0) }, 2)
        XCTAssertEqual(ScheduleWeekday.ordered(ScheduleWeekday.everyDay).first, .monday)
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

    func testARunNearTodayNamesItsDay() throws {
        let calendar = WindowsLocale.calendar
        let time = ScheduleDateFormatters.shared.formatter(.time, calendar: calendar).string(from: date)
        for (days, words) in [(-1, L10n.format("Yesterday %@", time)), (0, L10n.format("Today %@", time)),
                              (1, L10n.format("Tomorrow %@", time))] {
            let now = try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: date))
            XCTAssertEqual(ScheduleText.moment(date, relativeTo: now, calendar: calendar), words)
        }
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

    func testSizesNumbersAndListsAreInThatLanguage() {
        let korean = Locale(identifier: "ko-KR"), english = Locale(identifier: "en-US")
        XCTAssertEqual(WindowsLocale.size(512, .file, locale: korean), "512바이트")
        XCTAssertEqual(WindowsLocale.size(1_234_567, .file, locale: korean), "1.2MB")
        XCTAssertEqual(WindowsLocale.size(2_000, .file, locale: english), "2 KB")
        XCTAssertEqual(NewTaskHomeNotice.lowDisk(availableBytes: 2_000_000_000).text,
                       L10n.format("%@ free on disk", WindowsLocale.size(2_000_000_000, .file)))
        XCTAssertEqual(TokenUsageFormat.tokens(1_234_567),
                       FloatingPointFormatStyle<Double>(locale: WindowsLocale.current).notation(.compactName)
                           .precision(.significantDigits(1...3)).format(1_234_567))
    }

    func testAKoreanAgeReadsAsKorean() {
        let ago = RelativeTime.ago(date.addingTimeInterval(-46_800), relativeTo: date, locale: Locale(identifier: "ko-KR"))
        XCTAssertEqual(ago, "13시간 전")
    }
}
