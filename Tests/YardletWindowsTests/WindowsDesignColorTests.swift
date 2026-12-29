import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignColorTests: XCTestCase {
    private struct Pair {
        let name: String
        let color: ThemeRGB
        let ground: ThemeRGB
    }

    private static let named: [(name: String, palette: DesignPalette)] = [
        ("Porcelain", .porcelain), ("Moss", .moss), ("Slate", .slate), ("Plum", .plum),
        ("Ink", .ink), ("Abyss", .abyss), ("Black Plum", .blackPlum),
    ]

    private static let presets = YardletAccentPreference.newDesignCases
        + [.system, .ink, .grove, .iris, .nord, .catppuccin, .ember, .tidepool]

    private static func pairs(_ palette: DesignPalette, strong: Bool = false) -> [Pair] {
        let skin = DesignSkin(palette: palette, strong: strong)
        let side = skin.side.rgb, card = skin.card.rgb
        let added = skin.addFill.over(card), removed = skin.delFill.over(card)
        var pairs = [
            Pair(name: "text on the sidebar", color: skin.text.rgb, ground: side),
            Pair(name: "second text on the sidebar", color: skin.text2.rgb, ground: side),
            Pair(name: "second text on a row under the pointer", color: skin.text2.rgb, ground: skin.hover.over(side)),
            Pair(name: "text on a chosen plate", color: skin.text.rgb, ground: skin.lifted.rgb),
            Pair(name: "words on the accent", color: skin.onAccent.rgb, ground: skin.accent.rgb),
            Pair(name: "line number of an added line", color: skin.text2.rgb, ground: added),
            Pair(name: "line number of a removed line", color: skin.text2.rgb, ground: removed),
            Pair(name: "mark of an added line", color: skin.ok.rgb, ground: added),
            Pair(name: "mark of a removed line", color: skin.bad.rgb, ground: removed),
        ]
        for (name, ground) in [("page", skin.main.rgb), ("card", card), ("floating surface", skin.raised.rgb)] {
            let button = skin.fill.over(ground)
            pairs += [
                Pair(name: "text on a \(name)", color: skin.text.rgb, ground: ground),
                Pair(name: "second text on a \(name)", color: skin.text2.rgb, ground: ground),
                Pair(name: "second text on a button of a \(name)", color: skin.text2.rgb, ground: button),
                Pair(name: "red words on a button of a \(name)", color: skin.bad.rgb, ground: button),
            ]
            for (role, color) in [("ok", skin.ok), ("warning", skin.warn), ("problem", skin.bad),
                                  ("name", skin.name), ("keyword", skin.keyword)] {
                pairs.append(Pair(name: "\(role) on a \(name)", color: color.rgb, ground: ground))
            }
        }
        return pairs
    }

    private func assertReadable(_ palette: DesignPalette, _ label: String) {
        for strong in [false, true] {
            for pair in Self.pairs(palette, strong: strong) {
                XCTAssertGreaterThanOrEqual(pair.color.contrast(with: pair.ground), 4.5,
                                            "\(label): \(pair.name), strong \(strong)")
            }
        }
    }

    func testEveryNamedThemeIsReadableOnItsOpaqueSurfaces() {
        for (name, palette) in Self.named {
            assertReadable(palette, name)
            XCTAssertGreaterThanOrEqual(palette.accent.contrast(with: palette.side), 4.5,
                                        "\(name): a mark's words on the sidebar")
        }
    }

    func testEveryThemeAPersonCanChooseIsReadableInTheNewColors() {
        for preset in Self.presets {
            for mode in ThemeMode.allCases {
                let palette = ColorTheme(preset: preset).designPalette(in: mode)
                XCTAssertEqual(palette.dark, mode == .dark, "\(preset) \(mode)")
                assertReadable(palette, "\(preset) \(mode)")
                XCTAssertGreaterThanOrEqual(palette.accent.contrast(with: palette.side), 3, "\(preset) \(mode)")
            }
        }
    }

    func testChosenColorsStayAndTheRestIsMadeReadableAroundThem() throws {
        var chosen = ColorTheme()
        chosen.light = ThemeColors(accent: ThemeRGB("#268B8B"), background: ThemeRGB("#F3EFE8"), text: ThemeRGB("#243D4A"))
        chosen.dark = ThemeColors(accent: ThemeRGB("#94DCCA"), background: ThemeRGB("#101820"), text: ThemeRGB("#EDF6FF"))
        for mode in ThemeMode.allCases {
            let palette = chosen.designPalette(in: mode), colors = chosen[overrides: mode]
            XCTAssertEqual(palette.main, colors.background)
            XCTAssertEqual(palette.ink, colors.text)
            XCTAssertEqual(palette.accent, colors.accent)
            assertReadable(palette, "chosen \(mode)")
        }
        XCTAssertTrue(chosen.designFailures { _ in nil }.isEmpty)
        chosen.light.text = try XCTUnwrap(ThemeRGB("#D0D0D0"))
        let failures = chosen.designFailures { _ in nil }
        XCTAssertTrue(failures.contains { $0.mode == .light && $0.pair == L10n.string("Text / background") })
        XCTAssertFalse(failures.contains { $0.mode == .dark })
    }

    func testWordsOnAnyAccentOfThePCAreReadable() {
        let steps = stride(from: 0, through: 255, by: 51).map { UInt8($0) }
        for red in steps {
            for green in steps {
                for blue in steps {
                    let accent = ThemeRGB(red: red, green: green, blue: blue)
                    let palette = ColorTheme().designPalette(in: .light, systemAccent: accent)
                    XCTAssertEqual(palette.accent, accent)
                    XCTAssertGreaterThanOrEqual(palette.onAccent.contrast(with: accent), 4.5, accent.hex)
                }
            }
        }
    }

    func testAThemeWithAnAccentOfItsOwnIgnoresThePCsAccent() throws {
        let blue = try XCTUnwrap(ThemeRGB("#0078D4"))
        for (preset, mode) in [(YardletAccentPreference.moss, ThemeMode.light), (.slate, .light), (.plum, .light),
                               (.abyss, .dark), (.blackPlum, .dark), (.grove, .light), (.nord, .dark)] {
            let theme = ColorTheme(preset: preset)
            XCTAssertEqual(theme.designPalette(in: mode, systemAccent: blue), theme.designPalette(in: mode), "\(preset)")
        }
        XCTAssertEqual(ColorTheme(preset: .moss).designPalette(in: .dark, systemAccent: blue).accent, blue)
    }

    func testIncreasedContrastDrawsStrongerLinesAndSecondText() {
        for (name, palette) in Self.named {
            let plain = DesignSkin(palette: palette), strong = DesignSkin(palette: palette, strong: true)
            for (color, stronger) in [(plain.line, strong.line), (plain.edge, strong.edge), (plain.text2, strong.text2)] {
                XCTAssertGreaterThan(stronger.over(palette.main).contrast(with: palette.main),
                                     color.over(palette.main).contrast(with: palette.main), name)
            }
        }
    }
}
