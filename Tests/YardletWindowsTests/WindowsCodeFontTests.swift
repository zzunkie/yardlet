import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsCodeFontTests: XCTestCase {
    func testTheStandardFontIsAFileOfTheApp() {
        let program = URL(fileURLWithPath: "C:/Apps/Yardlet/Yardlet.exe")
        let file = URL(fileURLWithPath: "c:/apps/yardlet/Yardlet.bundle/CascadiaMono.ttf")
        XCTAssertEqual(WindowsCodeFont.families(file: file, program: program),
                       "ms-appx:///Yardlet.bundle/CascadiaMono.ttf#Cascadia Mono, Consolas")
        let elsewhere = URL(fileURLWithPath: "C:/Other/CascadiaMono.ttf")
        XCTAssertEqual(WindowsCodeFont.families(file: elsewhere, program: program), "Consolas")
        XCTAssertEqual(WindowsCodeFont.families(file: nil, program: program), "Consolas")
        XCTAssertTrue(WindowsCodeFont.standardFamilies.hasPrefix("ms-appx:///"), WindowsCodeFont.standardFamilies)
    }
}
