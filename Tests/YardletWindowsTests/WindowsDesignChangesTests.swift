import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignChangesTests: XCTestCase {
    private static let themes: [(name: String, palette: DesignPalette)] = [
        ("Porcelain", .porcelain), ("Moss", .moss), ("Slate", .slate), ("Plum", .plum),
        ("Ink", .ink), ("Abyss", .abyss), ("Black Plum", .blackPlum)
    ]

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func numbers(_ look: DiffLook) -> [Double] {
        [look.cardRadius, look.cardSide, look.cardBelow, look.barSide, look.barAbove, look.barBelow, look.barRule]
    }

    func testTodaysReviewKeepsItsNumbersAndColors() {
        let look = DiffLook.current
        XCTAssertFalse(look.isDesign)
        XCTAssertEqual(numbers(look), [0, 0, 0, 10, 6, 6, 1])
        XCTAssertTrue(look.words(of: .addition) === ConversationStyle.green.solid)
        XCTAssertTrue(look.words(of: .deletion) === ConversationStyle.red.solid)
        XCTAssertTrue(look.words(of: .hunkHeader) === ConversationStyle.blue.solid)
        XCTAssertTrue(look.words(of: .context) === WindowsTheme.secondaryText)
        XCTAssertNil(look.words(of: .fileHeader))
        XCTAssertTrue(look.band(of: .addition) === ConversationStyle.green.opacity(0.075))
        XCTAssertTrue(look.band(of: .deletion) === ConversationStyle.red.opacity(0.075))
        XCTAssertTrue(look.band(of: .hunkHeader) === ConversationStyle.blue.opacity(0.055))
        XCTAssertTrue(look.band(of: .fileHeader) === WindowsTheme.subtleFill)
    }

    func testTheNewReviewHasTheNumbersOfTheMac() {
        NewDesign.isOn = true
        NewDesign.parts = [.changes]
        let look = DiffLook.current
        XCTAssertTrue(look.isDesign)
        XCTAssertEqual(numbers(look), [14, 14, 14, 14, 2, 10, 0])
        XCTAssertTrue(look.words(of: .addition) === DiffLineColors.added)
        XCTAssertTrue(look.band(of: .deletion) === DiffLineColors.removedBand)
    }

    func testBothLooksDrawTheSameNumberOfBands() {
        for kind in [DiffLineKind.fileHeader, .hunkHeader, .addition, .deletion, .context, .metadata] {
            let plain = DiffLook(isDesign: false).band(of: kind), design = DiffLook(isDesign: true).band(of: kind)
            XCTAssertEqual(plain == nil, design == nil, kind.rawValue)
        }
    }

    func testEveryLineIsReadableOnItsBandOfTheCard() {
        for (name, palette) in Self.themes {
            for strong in [false, true] {
                let skin = DesignSkin(palette: palette, strong: strong), card = skin.card.rgb
                let pairs: [(String, ThemeRGB, ThemeRGB)] = [
                    ("added", skin.text.rgb, skin.addFill.over(card)), ("removed", skin.text.rgb, skin.delFill.over(card)),
                    ("hunk", skin.text2.rgb, skin.well.over(card)), ("file", skin.text.rgb, skin.well.over(card)),
                    ("context", skin.text.rgb, card), ("number", skin.text2.rgb, skin.addFill.over(skin.subtle.over(card)))
                ]
                for (kind, words, ground) in pairs {
                    XCTAssertGreaterThanOrEqual(words.contrast(with: ground), 4.5, "\(name), \(kind), strong \(strong)")
                }
            }
        }
    }
}
