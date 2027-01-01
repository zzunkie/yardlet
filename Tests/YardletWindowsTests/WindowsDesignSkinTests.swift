import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignSkinTests: XCTestCase {
    private let blue = WindowsThemeAccent(light: ThemeTone(red: 0, green: 0.37, blue: 0.72),
                                          dark: ThemeTone(red: 0.38, green: 0.8, blue: 1))

    override func setUp() async throws {
        NewDesign.isOn = true
        NewDesign.parts = [.colors]
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private var themes: [(name: String, theme: ColorTheme)] {
        var own = ColorTheme()
        own.light = ThemeColors(accent: ThemeRGB("#D9A300"), background: ThemeRGB("#F3EFE8"), text: ThemeRGB("#243D4A"))
        own.dark = ThemeColors(accent: ThemeRGB("#5A3FA0"), background: ThemeRGB("#101820"), text: ThemeRGB("#EDF6FF"))
        return YardletAccentPreference.allCases.map { ($0.rawValue, ColorTheme(preset: $0)) } + [("own", own)]
    }

    private func skins(system: WindowsThemeAccent? = nil) -> [(name: String, skin: WindowsDesignSkin)] {
        themes.flatMap { name, theme in
            ThemeMode.allCases.map { ("\(name) \($0)", WindowsDesignSkin(theme, mode: $0, system: system ?? blue)) }
        }
    }

    private func assertReads(_ color: DesignColor, on grounds: [ThemeRGB], _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let least = grounds.map { color.rgb.contrast(with: $0) }.min() ?? 0
        XCTAssertGreaterThanOrEqual(least, 4.5, label, file: file, line: line)
    }

    func testWordsInEverySignalColorReadOnEverySurfaceAlsoOnAFillAndOnTheirOwnTint() {
        XCTAssertTrue(YardletAccentPreference.allCases.contains(.moss))
        for (name, skin) in skins() {
            let grounds = WindowsDesignSkin.grounds(of: skin.skin), surfaces = WindowsDesignSkin.surfaces(of: skin.skin)
            for (role, color) in [("ok", skin.ok), ("warn", skin.warn), ("bad", skin.bad), ("keyword", skin.keyword),
                                  ("name", skin.name)] {
                assertReads(color, on: grounds, "\(name): \(role)")
                for share in [0.04, 0.08, 0.1, WindowsDesignSkin.strongestTint] {
                    let tinted = surfaces.map { DesignColor(color.rgb, share).over($0) }
                    assertReads(color, on: tinted, "\(name): \(role) on \(share)")
                }
            }
            assertReads(skin.ok, on: [skin.addFill.over(skin.card.rgb)], "\(name): added")
            assertReads(skin.bad, on: [skin.delFill.over(skin.card.rgb)], "\(name): removed")
        }
    }

    func testTextAndSecondTextReadOnEverySurface() {
        for (name, skin) in skins() {
            let grounds = WindowsDesignSkin.grounds(of: skin.skin) + [skin.request.rgb, skin.block.rgb]
            assertReads(skin.text, on: grounds + [skin.lifted.rgb], "\(name): text")
            assertReads(skin.text2, on: grounds, "\(name): second text")
            assertReads(skin.onAccent, on: [skin.accent.rgb], "\(name): on the accent")
            assertReads(DesignColor(.white), on: [skin.selection.rgb], "\(name): selected text")
        }
    }

    func testWordsInTheAccentFallBackToTextWhereTheAccentIsHardToRead() throws {
        let yellow = WindowsThemeAccent(light: ThemeTone(try XCTUnwrap(ThemeRGB("#FFD400"))),
                                        dark: ThemeTone(try XCTUnwrap(ThemeRGB("#3A2A00"))))
        for (name, skin) in skins() + skins(system: yellow) {
            assertReads(skin.accentText, on: WindowsDesignSkin.accentGrounds(of: skin.skin), name)
            XCTAssertTrue([skin.accent, skin.text].contains(skin.accentText), name)
        }
        for mode in ThemeMode.allCases {
            let chosen = WindowsDesignSkin(ColorTheme(preset: .windowsAccent), mode: mode, system: yellow)
            XCTAssertEqual(chosen.accent.rgb, yellow[mode].rgb)
            XCTAssertEqual(chosen.accentText, chosen.text)
            let standard = WindowsDesignSkin(ColorTheme(), mode: mode, system: yellow)
            XCTAssertEqual(standard.accentText, standard.accent)
        }
    }

    func testTheStandardTakesTheDesignsAccentAndWindowsOwnOnlyWhenChosen() {
        for mode in ThemeMode.allCases {
            let standard = WindowsDesignSkin(ColorTheme(), mode: mode, system: blue)
            XCTAssertEqual(standard.skin.palette, .standard(in: mode))
            let windows = WindowsDesignSkin(ColorTheme(preset: .windowsAccent), mode: mode, system: blue)
            XCTAssertEqual(windows.accent.rgb, blue[mode].rgb)
            XCTAssertEqual(windows.page, standard.page)
        }
        XCTAssertEqual(WindowsDesignSkin(ColorTheme(preset: .moss), mode: .dark, system: blue).accent.rgb,
                       DesignPalette.ink.accent)
    }

    func testThePageAndTheGroundAreOpaque() {
        XCTAssertFalse(WindowsDesignSkin.showsMica)
        for (name, skin) in skins() {
            for color in [skin.page, skin.ground, skin.card, skin.raised, skin.lifted, skin.request, skin.block] {
                XCTAssertEqual(color.alpha, 1, name)
            }
        }
    }

    func testWindowsAccentIsOfferedOnlyWithTheNewColors() {
        XCTAssertTrue(YardletAccentPreference.accentOnlyPresets.contains(.windowsAccent))
        XCTAssertNotNil(WindowsDesignSkins.shown(ColorTheme(), system: blue))
        let kept = try? JSONEncoder().encode(ColorTheme(preset: .windowsAccent))
        XCTAssertEqual(ColorTheme.read(kept, legacy: .system).preset, .windowsAccent)
        NewDesign.isOn = false
        XCTAssertFalse(YardletAccentPreference.allCases.contains(.windowsAccent))
        XCTAssertNil(WindowsDesignSkins.shown(ColorTheme(), system: blue))
        XCTAssertEqual(ColorTheme.read(kept, legacy: .system).preset, .system)
    }

    func testAChosenColorIsJudgedOnTheSurfacesThatAreDrawn() throws {
        for preset in YardletAccentPreference.allCases {
            XCTAssertTrue(PlatformAppearanceSettings.failures(for: ColorTheme(preset: preset)).isEmpty, "\(preset)")
        }
        var theme = ColorTheme()
        theme.light.accent = try XCTUnwrap(ThemeRGB("#989898"))
        XCTAssertEqual(PlatformAppearanceSettings.failures(for: theme).map(\.pair), [L10n.string("Accent / background")])
        theme.light = ThemeColors(background: ThemeRGB("#A0A0A0"), text: ThemeRGB("#909090"))
        XCTAssertTrue(PlatformAppearanceSettings.failures(for: theme).contains { $0.pair == L10n.string("Text / background") })
    }

    func testThisAppShowsOnlyThePartsOfTheNewDesignThatAreWholeHere() {
        XCTAssertEqual(NewDesign.builtParts, [.calendar, .changes, .colors, .composer, .conversation, .deleteChoice,
                                              .fileRewind, .harnessSwitch, .home, .mail, .messageMarks, .modelPicker,
                                              .notes, .palette, .planCard, .rail, .requestCards, .settingsLook, .sidebarRows,
                                              .sidebarTabs, .titleBar, .windowPlaces, .windowRoom])
    }
}
