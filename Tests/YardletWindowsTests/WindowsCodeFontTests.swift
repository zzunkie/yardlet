import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCodeFontTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-code-font-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testTheStandardFontKeepsEverySize() {
        let font = WindowsCodeFont.current(in: defaults)
        XCTAssertEqual(font, WindowsCodeFont())
        XCTAssertEqual(font.size(12.5), 12.5)
        XCTAssertEqual(font.families, WindowsCodeFont.standardFamilies)
    }

    func testTheChosenSizeMovesEveryCodeSizeInStep() async throws {
        let context = YardletSettingsContext(defaults: defaults)
        let setting = try XCTUnwrap(YardletSettingCatalog.setting("code_font_size"))
        XCTAssertTrue(setting.isShown(in: context))
        XCTAssertEqual(setting.value(in: context), "12")
        let problem = await setting.set("18", in: context)
        XCTAssertNil(problem)
        let font = WindowsCodeFont.current(in: defaults)
        XCTAssertEqual(font.size(12), 18)
        XCTAssertEqual(font.size(12.5), 18.75)
        XCTAssertEqual(font.size(20), 30)
    }

    func testAChosenFamilyFallsBackToTheStandardOnes() {
        defaults.set("D2Coding", forKey: CodeFontPreference.nameKey)
        XCTAssertEqual(WindowsCodeFont.current(in: defaults).families, "D2Coding, \(WindowsCodeFont.standardFamilies)")
    }

    func testOnlyRegularFixedWidthFontsAreOffered() {
        XCTAssertTrue(WindowsCodeFont.isListed(pitch: 0x31, weight: 400, type: TRUETYPE_FONTTYPE))
        XCTAssertFalse(WindowsCodeFont.isListed(pitch: 0x32, weight: 400, type: TRUETYPE_FONTTYPE))
        XCTAssertFalse(WindowsCodeFont.isListed(pitch: 0x31, weight: 300, type: TRUETYPE_FONTTYPE))
        XCTAssertFalse(WindowsCodeFont.isListed(pitch: 0x31, weight: 400, type: RASTER_FONTTYPE))
        XCTAssertFalse(WindowsCodeFont.isUsable("@MS Gothic"))
        XCTAssertFalse(WindowsCodeFont.isUsable("One, Two"))
    }

    func testTheInstalledFamiliesHoldWhatEveryWindowsHas() {
        let families = WindowsCodeFont.installedFamilies()
        XCTAssertTrue(families.contains("Consolas"))
        XCTAssertTrue(families.contains("Courier New"))
        XCTAssertFalse(families.contains("Segoe UI"))
        XCTAssertFalse(families.contains { $0.hasPrefix("@") })
        XCTAssertEqual(Set(families).count, families.count)
    }

    func testTheStandardFontIsAFileOfTheApp() throws {
        let program = URL(fileURLWithPath: "C:/Apps/Yardlet/Yardlet.exe")
        let file = URL(fileURLWithPath: "c:/apps/yardlet/Yardlet.bundle/CascadiaMono.ttf")
        XCTAssertEqual(WindowsCodeFont.families(file: file, program: program),
                       "ms-appx:///Yardlet.bundle/CascadiaMono.ttf#Cascadia Mono, Consolas")
        let elsewhere = URL(fileURLWithPath: "C:/Other/CascadiaMono.ttf")
        XCTAssertEqual(WindowsCodeFont.families(file: elsewhere, program: program), "Consolas")
        XCTAssertEqual(WindowsCodeFont.families(file: nil, program: program), "Consolas")
        XCTAssertTrue(WindowsCodeFont.standardFamilies.hasPrefix("ms-appx:///"), WindowsCodeFont.standardFamilies)
    }

    func testFontsThatComeWithTerminalAreNotOffered() {
        XCTAssertFalse(WindowsCodeFont.installedFamilies().contains { $0.hasPrefix("Cascadia") })
        defaults.set("Cascadia Code", forKey: CodeFontPreference.nameKey)
        XCTAssertEqual(WindowsCodeFont.current(in: defaults).families, WindowsCodeFont.standardFamilies)
    }
}
