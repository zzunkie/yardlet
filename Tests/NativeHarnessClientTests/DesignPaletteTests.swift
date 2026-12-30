import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

final class DesignPaletteTests: XCTestCase {
    private var systemAccent = MacSystemAccent.chosen

    override func setUp() {
        super.setUp()
        systemAccent = MacSystemAccent.chosen
        MacSystemAccent.chosen = { _ in nil }
    }

    override func tearDown() {
        NewDesign.isOn = false
        MacSystemAccent.chosen = systemAccent
        ThemeResolution.invalidate()
        super.tearDown()
    }

    private static let named: [(name: String, palette: DesignPalette)] = [
        ("Porcelain", .porcelain), ("Moss", .moss), ("Slate", .slate), ("Plum", .plum),
        ("Ink", .ink), ("Abyss", .abyss), ("Black Plum", .blackPlum),
    ]

    private static func textPairs(_ palette: DesignPalette, strong: Bool) -> [(name: String, ratio: Double)] {
        let skin = DesignSkin(palette: palette, strong: strong)
        let onGlass = DesignSkin(palette: palette, strong: strong, glass: true)
        let grounds = [("sidebar", skin.side.rgb, skin), ("canvas", skin.main.rgb, skin), ("card", skin.card.rgb, skin),
                       ("raised", skin.raised.rgb, skin), ("glass", skin.glassSurface, onGlass)]
        var pairs: [(name: String, ratio: Double)] = []
        func add(_ name: String, _ color: ThemeRGB, on ground: ThemeRGB) { pairs.append((name, color.contrast(with: ground))) }
        for (name, ground, skin) in grounds {
            add("secondary text on \(name)", skin.text2.rgb, on: ground)
            add("text on \(name)", skin.text.rgb, on: ground)
            if name == "sidebar" {
                add("secondary text on hovered \(name)", skin.text2.rgb, on: skin.hover.over(ground))
                continue
            }
            add("secondary text on filled \(name)", skin.text2.rgb, on: skin.fill.over(ground))
            add("problem on filled \(name)", skin.bad.rgb, on: skin.fill.over(ground))
            for (role, color) in [("good", skin.ok), ("warning", skin.warn), ("problem", skin.bad), ("link", skin.name),
                                  ("keyword", skin.keyword)] {
                add("\(role) on \(name)", color.rgb, on: ground)
            }
        }
        for (name, ground, skin) in [("card", skin.card.rgb, skin), ("glass", skin.well.over(skin.glassSurface), onGlass)] {
            let added = skin.addFill.over(ground), removed = skin.delFill.over(ground)
            add("line number on added \(name)", skin.text2.rgb, on: added)
            add("line number on removed \(name)", skin.text2.rgb, on: removed)
            add("plus on added \(name)", skin.ok.rgb, on: added)
            add("minus on removed \(name)", skin.bad.rgb, on: removed)
        }
        add("text on lifted", skin.text.rgb, on: skin.lifted.rgb)
        add("text on accent", skin.onAccent.rgb, on: skin.accent.rgb)
        return pairs
    }

    private static func namedOnlyPairs(_ palette: DesignPalette) -> [(name: String, ratio: Double)] {
        let skin = DesignSkin(palette: palette), button = skin.fill.over(skin.glassSurface)
        return [("shortcut on button", DesignColor(palette.ink, 0.8).over(button).contrast(with: button)),
         ("accent on sidebar", palette.accent.contrast(with: palette.side)),
         ("shortcut on accent", DesignColor(palette.onAccent, 0.8).over(palette.accent).contrast(with: palette.accent))]
    }

    func testEveryNamedThemeKeepsEveryTextPairReadable() throws {
        for strong in [false, true] {
            var lowest = (ratio: Double.infinity, name: "")
            for (name, palette) in Self.named {
                let pairs = Self.textPairs(palette, strong: strong) + Self.namedOnlyPairs(palette)
                XCTAssertEqual(pairs.count, 52, name)
                for pair in pairs {
                    XCTAssertGreaterThanOrEqual(pair.ratio, 4.5, "\(name), strong \(strong): \(pair.name)")
                }
                let low = try XCTUnwrap(pairs.min { $0.ratio < $1.ratio })
                print("Design contrast", name, "strong", strong, String(format: "%.2f", low.ratio), low.name)
                if low.ratio < lowest.ratio { lowest = (low.ratio, "\(name): \(low.name)") }
            }
            print("Lowest design contrast, strong", strong, String(format: "%.2f", lowest.ratio), lowest.name)
        }
    }

    func testEarlierThemesAndChosenColorsFillEveryRoleReadably() {
        NewDesign.isOn = true
        var custom = ColorTheme()
        custom.light = ThemeColors(accent: ThemeRGB("#268B8B"), background: ThemeRGB("#F3EFE8"), text: ThemeRGB("#243D4A"))
        custom.dark = ThemeColors(accent: ThemeRGB("#94DCCA"), background: ThemeRGB("#101820"), text: ThemeRGB("#EDF6FF"))
        var backgroundOnly = ColorTheme(preset: .plum)
        backgroundOnly.light.background = ThemeRGB("#F0F4FF")
        let earlier: [YardletAccentPreference] = [.nord, .catppuccin, .ember, .tidepool]
        for theme in earlier.map({ ColorTheme(preset: $0) }) + [custom, backgroundOnly] {
            for mode in ThemeMode.allCases {
                let palette = theme.designPalette(in: mode), label = "\(theme.preset) \(mode)"
                XCTAssertEqual(palette.dark, mode == .dark, label)
                XCTAssertEqual(palette.main, theme[mode].background, label)
                XCTAssertEqual(palette.ink, theme[mode].text, label)
                if let accent = theme[overrides: mode].accent ?? theme.preset.colors(in: mode).accent {
                    XCTAssertEqual(palette.accent, accent, label)
                }
                for strong in [false, true] {
                    for pair in Self.textPairs(palette, strong: strong) {
                        XCTAssertGreaterThanOrEqual(pair.ratio, 4.5, "\(label), strong \(strong): \(pair.name)")
                    }
                }
                XCTAssertGreaterThanOrEqual(palette.accent.contrast(with: palette.side), 3, label)
            }
            XCTAssertTrue(ThemeContrast.failures(for: theme).isEmpty, "\(theme.preset)")
        }
        custom.light.text = ThemeRGB("#D0D0D0")
        XCTAssertFalse(ThemeContrast.failures(for: custom).isEmpty, "Unreadable colors are still refused")
    }

    func testTheDefaultFollowsTheMacsAccentOnlyWhenOneColorIsChosen() throws {
        NewDesign.isOn = true
        let blue = try XCTUnwrap(ThemeRGB("#007AFF"))
        let system = ColorTheme()
        XCTAssertEqual(system.designPalette(in: .light), .porcelain)
        XCTAssertEqual(system.designPalette(in: .dark), .ink)
        XCTAssertEqual(system.designPalette(in: .light, systemAccent: blue).accent, blue)
        XCTAssertEqual(system.designPalette(in: .light, systemAccent: blue).main, DesignPalette.porcelain.main)
        let themes: [(YardletAccentPreference, ThemeMode, DesignPalette)] = [
            (.moss, .light, .moss), (.slate, .light, .slate), (.plum, .light, .plum),
            (.abyss, .dark, .abyss), (.blackPlum, .dark, .blackPlum),
        ]
        for (preset, mode, palette) in themes {
            let theme = ColorTheme(preset: preset), other: ThemeMode = mode == .light ? .dark : .light
            XCTAssertEqual(theme.designPalette(in: mode, systemAccent: blue), palette, "\(preset)")
            XCTAssertEqual(theme.designPalette(in: other), .standard(in: other), "\(preset)")
            XCTAssertEqual(theme.designPalette(in: other, systemAccent: blue).accent, blue, "\(preset)")
        }
        XCTAssertEqual(ColorTheme(preset: .grove).designPalette(in: .light, systemAccent: blue).accent, ThemeRGB("#14664A"))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("SystemAccent")))
        if UserDefaults.standard.object(forKey: "AppleAccentColor") == nil {
            XCTAssertNil(MacSystemAccent.read(in: .light, defaults: defaults))
        }
        defaults.set(4, forKey: "AppleAccentColor")
        XCTAssertEqual(MacSystemAccent.read(in: .light, defaults: defaults, accent: blue.nsColor), blue)

        MacSystemAccent.chosen = { _ in blue }
        ThemeResolution.invalidate()
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        XCTAssertEqual(ParityTheme.accent.resolve(in: environment), blue.resolved)
        XCTAssertEqual(ThemeRGB(Color(nsColor: ParityTheme.accentColor(for: .system)).resolve(in: environment)), blue)
    }

    func testTheNewValuesReachTheTokens() {
        NewDesign.isOn = true
        var environment = EnvironmentValues()
        for mode in ThemeMode.allCases {
            environment.colorScheme = mode.scheme
            let skin = DesignSkin(palette: .standard(in: mode))
            let tokens: [(String, Color, DesignColor)] = [
                ("canvas", ParityTheme.canvas, skin.main), ("sidebar", ParityTheme.sidebar, skin.side),
                ("innerRail", ParityTheme.innerRail, skin.side), ("userBubble", ParityTheme.userBubbleFill, skin.card),
                ("elevated", ParityTheme.elevated, skin.raised), ("raised", ParityTheme.raised, skin.raised),
                ("lifted", ParityTheme.lifted, skin.lifted), ("card", ParityTheme.card, skin.card),
                ("well", ParityTheme.well, skin.well), ("hover", ParityTheme.hoverFill, skin.hover),
                ("fill", ParityTheme.selectedFill, skin.fill), ("fillHover", ParityTheme.fillHover, skin.fillHover),
                ("line", ParityTheme.separator, skin.line), ("edge", ParityTheme.strongSeparator, skin.edge),
                ("text", ParityTheme.text, skin.text), ("text2", ParityTheme.text2, skin.text2),
                ("ok", ParityTheme.statusSuccess, skin.ok), ("warn", ParityTheme.statusWarning, skin.warn),
                ("bad", ParityTheme.statusBad, skin.bad), ("added", ParityTheme.addFill, skin.addFill),
                ("removed", ParityTheme.delFill, skin.delFill), ("keyword", ParityTheme.codeKeyword, skin.keyword),
                ("name", ParityTheme.codeName, skin.name), ("accent", ParityTheme.accent, skin.accent),
                ("primary action", ParityTheme.primaryActionFill, skin.accent),
                ("on primary action", ParityTheme.primaryActionForeground, skin.onAccent),
            ]
            for (name, token, expected) in tokens {
                XCTAssertEqual(token.resolve(in: environment), expected.resolved, "\(name) \(mode)")
            }
        }
        environment.yardletOnGlass = true
        XCTAssertEqual(ParityTheme.text2.resolve(in: environment),
                       DesignSkin(palette: .ink, glass: true).text2.resolved, "Secondary text is brighter on dark glass")

        for (_, palette) in Self.named {
            let plain = DesignSkin(palette: palette), strong = DesignSkin(palette: palette, strong: true)
            XCTAssertGreaterThan(strong.line.alpha, plain.line.alpha)
            XCTAssertGreaterThan(strong.edge.alpha, plain.edge.alpha)
            XCTAssertGreaterThan(strong.text2.rgb.contrast(with: palette.main), plain.text2.rgb.contrast(with: palette.main))
        }
        XCTAssertEqual([ParityRadius.control, ParityRadius.row, ParityRadius.surface, ParityRadius.composer], [7, 10, 14, 24])
        XCTAssertEqual(ParityType.allCases.map(\.size), [12, 13, 14, 18, 24])
        XCTAssertEqual(ParityTheme.sidebarWidth, 244)
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 2000), DesignMetrics.column)
        XCTAssertEqual(SessionRailPlacement.width, 278)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1400, windowHeight: 900, keepsRail: false), 468)
        XCTAssertEqual(ParityMotion.easeOut(reduceMotion: false), .easeOut(duration: 0.12))
        XCTAssertEqual(ParityMotion.easeInOut(reduceMotion: false), .snappy(duration: 0.22))
        for animation in [ParityMotion.easeOut(reduceMotion: true), ParityMotion.easeInOut(reduceMotion: true),
                          ParityMotion.quick(reduceMotion: true), ParityMotion.settle(reduceMotion: true)] {
            XCTAssertNil(animation)
        }
    }

    func testNothingChangesWithoutTheHiddenDefault() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewDesign")))
        XCTAssertFalse(NewDesign.isRequested(in: defaults))
        defaults.set(true, forKey: NewDesign.key)
        XCTAssertTrue(NewDesign.isRequested(in: defaults))
        XCTAssertFalse(NewDesign.isOn)

        XCTAssertEqual(YardletAccentPreference.allCases.map(\.rawValue),
                       ["system", "ink", "grove", "iris", "nord", "catppuccin", "ember", "tidepool"])
        XCTAssertEqual(YardletAccentPreference.system.title, L10n.string("System"))
        XCTAssertEqual(ColorTheme()[.light], ThemeColors())
        ColorTheme(preset: .moss, font: .serif).persist(in: defaults)
        XCTAssertEqual(ColorTheme.current(in: defaults), ColorTheme(font: .serif))
        NewDesign.isOn = true
        XCTAssertEqual(ColorTheme.current(in: defaults).preset, .moss, "Turning it off keeps the stored choice")
        NewDesign.isOn = false

        for (mode, canvas, sidebar, elevated) in [(ThemeMode.light, "#FCFCFC", "#F4F5F7", "#FFFFFF"),
                                                  (.dark, "#191A1C", "#202124", "#27282C")] {
            var environment = EnvironmentValues()
            environment.colorScheme = mode.scheme
            try XCTUnwrap(NSAppearance(named: mode == .light ? .aqua : .darkAqua)).performAsCurrentDrawingAppearance {
                XCTAssertEqual(ThemeRGB(ParityTheme.canvas.resolve(in: environment)).hex, canvas)
                XCTAssertEqual(ThemeRGB(ParityTheme.sidebar.resolve(in: environment)).hex, sidebar)
                XCTAssertEqual(ThemeRGB(ParityTheme.elevated.resolve(in: environment)).hex, elevated)
                XCTAssertEqual(ParityTheme.card.resolve(in: environment), ParityTheme.elevated.resolve(in: environment))
                XCTAssertEqual(ParityTheme.lifted.resolve(in: environment), ParityTheme.elevated.resolve(in: environment))
                XCTAssertEqual(ParityTheme.separator.resolve(in: environment).opacity, mode == .dark ? 0.105 : 0.095, accuracy: 0.001)
            }
        }
        XCTAssertEqual(ParityTheme.hoverFill, Color.primary.opacity(0.062))
        XCTAssertEqual(ParityTheme.selectedFill, Color.primary.opacity(0.095))
        XCTAssertEqual(ParityTheme.subtleFill, Color.primary.opacity(0.035))
        XCTAssertEqual([ParityRadius.control, ParityRadius.row, ParityRadius.surface, ParityRadius.composer], [6, 8, 12, 14])
        XCTAssertEqual(ParityTheme.sidebarWidth, 240)
        XCTAssertEqual(SessionRailPlacement.width, 280)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1400, windowHeight: 900, keepsRail: false), 834)
        XCTAssertEqual([SidebarMetrics.rowHeight, SidebarMetrics.twoLineRowHeight], [30, 42])
        XCTAssertEqual(ParityMotion.easeOut(reduceMotion: false), .easeOut(duration: 0.15))
        XCTAssertEqual(ParityMotion.easeInOut(reduceMotion: false), .easeInOut(duration: 0.16))
        XCTAssertEqual(Font.yardlet(.caption, scale: 1), .system(.caption))
    }
}
