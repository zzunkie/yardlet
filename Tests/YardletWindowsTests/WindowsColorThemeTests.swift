import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsColorThemeTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-colors-\(UUID().uuidString)"
    private let system = WindowsThemeAccent.standard

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testEveryPresetReadsOnEverySurface() {
        for preset in YardletAccentPreference.allCases {
            let failures = WindowsColorTheme.failures(for: ColorTheme(preset: preset), system: system)
            XCTAssertTrue(failures.isEmpty, "\(preset): \(failures.map(\.message))")
        }
    }

    func testAThemeThisVersionDoesNotKnowKeepsTheColorsAndTheFontBesideIt() throws {
        var theme = ColorTheme(preset: .tidepool, font: .serif)
        theme.dark.background = ThemeRGB(value: 0x101820)
        let stored = String(decoding: try JSONEncoder().encode(theme), as: UTF8.self)
        XCTAssertTrue(stored.contains("\"tidepool\""))
        let later = Data(stored.replacingOccurrences(of: "\"tidepool\"", with: "\"fromALaterVersion\"").utf8)
        theme.preset = .system
        XCTAssertEqual(ColorTheme.read(later, legacy: .ink), theme)
    }

    func testAContrastThemeIsDarkWhenItsWindowIsDarkerThanItsText() {
        let black = ThemeTone(red: 0, green: 0, blue: 0), white = ThemeTone(red: 1, green: 1, blue: 1)
        let desert = ThemeTone(red: 1, green: 0.98, blue: 0.94), brown = ThemeTone(red: 0.24, green: 0.24, blue: 0.24)
        for (window, text, isDark) in [(black, white, true), (white, black, false), (desert, brown, false)] {
            let colors = WindowsContrastColors(window: window, text: text, disabledText: text, link: text, highlight: text,
                                               highlightText: window)
            XCTAssertEqual(colors.isDark, isDark)
        }
    }

    func testAStatusColorIsReadableInAContrastTheme() {
        let orange = ThemeTone(red: 1, green: 0.584, blue: 0), green = ThemeTone(red: 0.196, green: 0.843, blue: 0.294)
        let desert = ThemeTone(red: 1, green: 0.98, blue: 0.94), brown = ThemeTone(red: 0.24, green: 0.24, blue: 0.24)
        XCTAssertLessThan(orange.contrast(with: desert), 4.5)
        let shown = orange.readable(on: desert, toward: brown)
        XCTAssertGreaterThanOrEqual(shown.contrast(with: desert), 4.5)
        XCTAssertGreaterThan(shown.red, shown.blue)
        XCTAssertEqual(green.readable(on: .black, toward: .white).rgb, green.rgb)
    }

    func testWithoutAChoiceTheWindowKeepsWindowsAccentAndItsOwnSurfaces() {
        let theme = WindowsColorTheme(ColorTheme(), system: system)
        for mode in ThemeMode.allCases {
            XCTAssertEqual(theme[mode].accent, system[mode])
            XCTAssertEqual(theme[mode].accentText, system[mode])
            XCTAssertNil(theme[mode].background)
            XCTAssertNil(theme[mode].text)
            for surface in WindowsThemeSurface.allCases {
                XCTAssertEqual(theme[mode][surface], surface.native(in: mode))
            }
        }
    }

    func testAnAccentOnlyPresetLeavesTheSurfaces() {
        let theme = WindowsColorTheme(ColorTheme(preset: .grove), system: system)
        XCTAssertEqual(theme[.light].accent.rgb.hex, "#14664A")
        XCTAssertEqual(theme[.dark].accent.rgb.hex, "#7AD1AD")
        XCTAssertNil(theme[.light].background)
        XCTAssertEqual(theme[.light][.sidebar], WindowsThemeSurface.sidebar.native(in: .light))
    }

    func testABackgroundMovesTheSurfacesTogether() throws {
        var chosen = ColorTheme()
        chosen.dark.background = try XCTUnwrap(ThemeRGB("#203040"))
        let theme = WindowsColorTheme(chosen, system: system)
        XCTAssertEqual(theme[.dark][.canvas].rgb.hex, "#203040")
        let canvas = theme[.dark][.canvas], ownCanvas = WindowsThemeSurface.canvas.native(in: .dark)
        for surface in WindowsThemeSurface.allCases {
            let moved = theme[.dark][surface], own = surface.native(in: .dark)
            XCTAssertEqual(moved.green - canvas.green, own.green - ownCanvas.green, accuracy: 0.0001, "\(surface)")
        }
        XCTAssertEqual(theme[.light][.canvas], WindowsThemeSurface.canvas.native(in: .light))
    }

    func testALinkFallsBackToTheTextColorWhenTheAccentIsHardToRead() throws {
        let nord = WindowsColorTheme(ColorTheme(preset: .nord), system: system)
        XCTAssertEqual(nord[.light].accentText.rgb.hex, "#2E3440")
        XCTAssertEqual(nord[.dark].accentText.rgb.hex, "#88C0D0")
        var pale = ColorTheme()
        pale.light.accent = try XCTUnwrap(ThemeRGB("#8A8A8A"))
        XCTAssertEqual(WindowsColorTheme(pale, system: system)[.light].accentText, ThemeTone.black.with(alpha: 0.85))
    }

    func testWordsOnTheAccentAreBlackOrWhiteWhicheverReads() {
        for preset in YardletAccentPreference.allCases {
            let theme = WindowsColorTheme(ColorTheme(preset: preset), system: system)
            for mode in ThemeMode.allCases {
                XCTAssertGreaterThanOrEqual(theme[mode].accent.contrast(with: theme[mode].onAccent), 4.5, "\(preset) \(mode)")
            }
        }
    }

    func testColorsThatHideTextAreNotSaved() throws {
        let draft = AppearanceThemeDraft(defaults: defaults)
        draft.set(ThemeRGB("#A0A0A0"), for: .background, in: .light)
        draft.set(ThemeRGB("#909090"), for: .text, in: .light)
        draft.save()
        XCTAssertTrue(draft.failures.contains { $0.mode == .light && $0.pair == L10n.string("Text / background") })
        XCTAssertEqual(ColorTheme.current(in: defaults), ColorTheme())
        draft.set(ThemeRGB("#FEFEFE"), for: .background, in: .light)
        draft.set(ThemeRGB("#202020"), for: .text, in: .light)
        XCTAssertTrue(draft.failures.isEmpty)
        draft.save()
        XCTAssertEqual(ColorTheme.current(in: defaults).light.text, ThemeRGB("#202020"))
        draft.reset()
        XCTAssertEqual(ColorTheme.current(in: defaults), ColorTheme())
    }

    func testAnAgentChoosesColorsByTheSameRules() async throws {
        let context = YardletSettingsContext(defaults: defaults)
        let preset = try XCTUnwrap(YardletSettingCatalog.setting("accent"))
        let problem = await preset.set("ember", in: context)
        XCTAssertNil(problem)
        XCTAssertEqual(ColorTheme.current(in: defaults).preset, .ember)
        let text = try XCTUnwrap(YardletSettingCatalog.setting("dark_text_color"))
        let refusal = await text.set("#211714", in: context)
        XCTAssertNotNil(refusal)
        XCTAssertNil(ColorTheme.current(in: defaults).dark.text)
        let textProblem = await text.set("#FFFFFF", in: context)
        XCTAssertNil(textProblem)
        XCTAssertEqual(preset.value(in: context), "custom")
        let lastProblem = await preset.set("system", in: context)
        XCTAssertNil(lastProblem)
        XCTAssertNil(defaults.data(forKey: ColorTheme.key))
    }

    func testTheInterfaceFontOffersWhatWindowsHas() async throws {
        let context = YardletSettingsContext(defaults: defaults)
        let font = try XCTUnwrap(YardletSettingCatalog.setting("ui_font"))
        XCTAssertEqual(font.choices.map(\.value), ["system", "serif"])
        let problem = await font.set("serif", in: context)
        XCTAssertNil(problem)
        XCTAssertEqual(ColorTheme.current(in: defaults).font, .serif)
        let refusal = await font.set("rounded", in: context)
        XCTAssertNotNil(refusal)
        XCTAssertEqual(font.value(in: context), "serif")
        ColorTheme(font: .rounded).persist(in: defaults)
        XCTAssertEqual(font.value(in: context), "system")
    }

    func testTheSerifFontBringsTheLettersOfTheShownLanguage() {
        XCTAssertNil(InterfaceFont.system.windowsFamilies(language: "ko"))
        XCTAssertNil(InterfaceFont.rounded.windowsFamilies(language: "en"))
        XCTAssertEqual(InterfaceFont.serif.windowsFamilies(language: "ko"), "Cambria, Batang, Yu Mincho, SimSun")
        XCTAssertEqual(InterfaceFont.serif.windowsFamilies(language: "zh-Hans"), "Cambria, SimSun, Batang, Yu Mincho")
    }
}
