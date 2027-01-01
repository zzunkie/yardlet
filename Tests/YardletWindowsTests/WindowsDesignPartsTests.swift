import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignPartsTests: XCTestCase {
    private typealias Part = WindowsDesignPart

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

    private var skins: [(name: String, skin: WindowsDesignSkin)] {
        YardletAccentPreference.allCases.flatMap { preset in
            ThemeMode.allCases.map { mode in
                ("\(preset.rawValue) \(mode)", WindowsDesignSkin(ColorTheme(preset: preset), mode: mode, system: blue))
            }
        }
    }

    private func least(_ look: Part.Look, on skin: WindowsDesignSkin) -> Double {
        WindowsDesignSkin.surfaces(of: skin.skin).map { surface in
            let ground = look.fill.over(surface)
            return look.words.over(ground).contrast(with: ground)
        }.min() ?? 0
    }

    func testWordsOfEveryPartReadOnItsGroundAtRestAndPointedAt() {
        XCTAssertTrue(YardletAccentPreference.allCases.contains(.plum))
        for (name, skin) in skins {
            for part in Part.allCases {
                for state in [Part.State.rest, .hovered] {
                    XCTAssertGreaterThanOrEqual(least(part.look(state, in: skin), on: skin), 4.5, "\(name) \(part) \(state)")
                }
                XCTAssertGreaterThanOrEqual(least(part.look(.pressed, in: skin), on: skin), 2.5, "\(name) \(part) pressed")
            }
        }
    }

    func testWordsInAFieldAndBelowItRead() {
        for (name, skin) in skins {
            for isSearch in [false, true] {
                let fill = WindowsDesignFieldState.fill(isSearch: isSearch, in: skin)
                for surface in WindowsDesignSkin.surfaces(of: skin.skin) {
                    let ground = fill.over(surface)
                    XCTAssertGreaterThanOrEqual(skin.text.rgb.contrast(with: ground), 4.5, name)
                    XCTAssertGreaterThanOrEqual(skin.text2.rgb.contrast(with: ground), 4.5, name)
                }
            }
        }
    }

    func testEachStateOfAPartLooksDifferent() {
        for (name, skin) in skins {
            for part in Part.allCases {
                let looks = Part.State.allCases.map { part.look($0, in: skin) }
                for (index, look) in looks.enumerated() {
                    XCTAssertFalse(looks.dropFirst(index + 1).contains(look), "\(name) \(part) \(index)")
                }
            }
        }
    }

    func testAColorHasItsRole() {
        for (name, skin) in skins {
            XCTAssertEqual(Part.primary.look(.rest, in: skin).fill, skin.accent, name)
            XCTAssertEqual(Part.plain.look(.hovered, in: skin).fill, skin.fillHover, name)
            XCTAssertEqual(Part.quiet.look(.rest, in: skin).fill.alpha, 0, name)
            XCTAssertEqual(Part.quiet.look(.rest, in: skin).words, skin.text2, name)
            XCTAssertEqual(Part.quiet.look(.hovered, in: skin).words, skin.text, name)
            XCTAssertEqual(Part.tool.look(.disabled, in: skin).words.alpha, 0.32, accuracy: 0.001, name)
            XCTAssertEqual(Part.plain.look(.disabled, in: skin).words.alpha, 0.4, accuracy: 0.001, name)
            XCTAssertEqual(Part.plain.look(.pressed, in: skin).words.alpha, 0.72, accuracy: 0.001, name)
        }
    }

    func testAContrastThemeUsesItsOwnColors() {
        let colors = WindowsContrastColors(window: .black, text: .white, disabledText: ThemeTone(red: 0, green: 1, blue: 0),
                                           link: ThemeTone(red: 1, green: 1, blue: 0),
                                           highlight: ThemeTone(red: 0, green: 1, blue: 1), highlightText: .black)
        for part in Part.allCases {
            XCTAssertEqual(part.words(.disabled, in: colors), colors.disabledText)
            XCTAssertEqual(part.words(.rest, in: colors), part == .primary ? colors.highlightText : colors.text)
            XCTAssertNotEqual(part.fill(.rest, in: colors), part.fill(.hovered, in: colors))
        }
        XCTAssertEqual(WindowsDesignFieldState.tone(.focused, in: colors), colors.highlight)
        XCTAssertEqual(WindowsDesignFieldState.tone(.rest, in: colors), colors.text)
    }

    func testADisabledSignStaysReadableInAContrastTheme() {
        let faint = ThemeTone(red: 0.2, green: 0.2, blue: 0.2)
        let colors = WindowsContrastColors(window: .black, text: .white, disabledText: faint,
                                           link: .white, highlight: .white, highlightText: .black)
        for part in Part.allCases {
            XCTAssertGreaterThanOrEqual(part.words(.disabled, in: colors).contrast(with: colors.window), 3)
        }
    }

    func testSizesOfButtonsAndTools() {
        XCTAssertEqual(WindowsDesignButtonSize.allCases.map(\.height), [32, 28, 24])
        XCTAssertEqual(WindowsDesignButtonSize.allCases.map(\.side), [15, 12, 9])
        XCTAssertEqual(WindowsDesignTool.allCases.map(\.width), [28, 30, 32, 30])
        XCTAssertEqual(WindowsDesignTool.allCases.map(\.height), [28, 26, 32, 28])
        XCTAssertEqual(WindowsDesignTool.round.glyph, 12.88, accuracy: 0.001)
        XCTAssertEqual(WindowsDesignTool.sidebar.radius(height: 40), 9)
        XCTAssertEqual(WindowsDesignTool.grouped.radius(height: 26), 13)
    }

    func testAFieldShowsItsMostUrgentState() {
        XCTAssertEqual(WindowsDesignFieldState().line, .rest)
        XCTAssertEqual(WindowsDesignFieldState(isHovered: true).line, .hovered)
        XCTAssertEqual(WindowsDesignFieldState(isFocused: true, isHovered: true).line, .focused)
        XCTAssertEqual(WindowsDesignFieldState(isFocused: true, isRefused: true).line, .refused)
        XCTAssertEqual(WindowsDesignFieldState(isHovered: true, isEnabled: false).line, .rest)
    }

    func testSegmentsStandOnlyWhereAllOfThemFit() {
        let whole = WindowsDesignRoom.whole(parts: [60, 70, 80])
        XCTAssertEqual(whole, 216)
        XCTAssertTrue(WindowsDesignRoom.fits(whole, in: 216))
        XCTAssertFalse(WindowsDesignRoom.fits(whole, in: 215))
        XCTAssertTrue(WindowsDesignRoom.fits(whole, in: .infinity))
    }

    func testAnArrowStopsAtTheEnds() {
        XCTAssertEqual(WindowsDesignRoom.next(from: 0, by: 1, of: 3), 1)
        XCTAssertNil(WindowsDesignRoom.next(from: 2, by: 1, of: 3))
        XCTAssertNil(WindowsDesignRoom.next(from: 0, by: -1, of: 3))
    }

    func testAShareStaysWithinItsEnds() {
        XCTAssertEqual([-1, 0.5, 2, .nan, .infinity].map(WindowsDesignShare.share), [0, 0.5, 1, 0, 0])
        XCTAssertTrue(WindowsDesignShare.warns(used: 0.8))
        XCTAssertFalse(WindowsDesignShare.warns(used: 0.79))
        XCTAssertEqual(WindowsDesignShare.percent(0.456), "46%")
    }
}
