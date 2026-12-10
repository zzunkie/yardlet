import XCTest
@testable import NativeHarnessClient

final class DesktopWindowPlacementTests: XCTestCase {
    private typealias Placement = DesktopWindowPlacement
    private let area = Placement.Frame(x: 1920, y: 0, width: 1600, height: 1000)

    func testASavedWindowComesBackOnTheMonitorItIsNearest() {
        let inside = Placement(frame: .init(x: 2000, y: 100, width: 1000, height: 680), isMaximized: true)
        XCTAssertEqual(inside.fitted(into: area, minimumWidth: 760, minimumHeight: 520), inside)

        let offTheRight = Placement(frame: .init(x: 4000, y: -300, width: 1000, height: 680), isMaximized: false)
        XCTAssertEqual(offTheRight.fitted(into: area, minimumWidth: 760, minimumHeight: 520).frame,
                       .init(x: 2520, y: 0, width: 1000, height: 680))

        let tooLarge = Placement(frame: .init(x: 1000, y: 50, width: 2400, height: 1400), isMaximized: false)
        XCTAssertEqual(tooLarge.fitted(into: area, minimumWidth: 760, minimumHeight: 520).frame,
                       .init(x: 1920, y: 0, width: 1600, height: 1000))

        let tooSmall = Placement(frame: .init(x: 1950, y: 10, width: 300, height: 200), isMaximized: false)
        XCTAssertEqual(tooSmall.fitted(into: area, minimumWidth: 760, minimumHeight: 520).frame,
                       .init(x: 1950, y: 10, width: 760, height: 520))
    }

    func testThePlacementAndSidebarWidthAreKept() throws {
        let suite = "DesktopWindowPlacementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(Placement.saved(Placement.mainWindowKey, in: defaults))
        let placement = Placement(frame: .init(x: 10, y: 20, width: 900, height: 700), isMaximized: true)
        placement.save(Placement.mainWindowKey, in: defaults)
        XCTAssertEqual(Placement.saved(Placement.mainWindowKey, in: defaults), placement)
        XCTAssertNil(Placement.saved(Placement.remoteWindowKey, in: defaults))

        XCTAssertEqual(DesktopSidebarWidth.saved(in: defaults), 240)
        DesktopSidebarWidth.save(500, in: defaults)
        XCTAssertEqual(DesktopSidebarWidth.saved(in: defaults), 360)
        DesktopSidebarWidth.save(120, in: defaults)
        XCTAssertEqual(DesktopSidebarWidth.saved(in: defaults), 200)
    }

    func testOnlyWebAndMailLinksOpenOutsideTheApp() throws {
        for address in ["https://example.com/a?b=c", "http://example.com", "HTTPS://Example.com", "mailto:someone@example.com"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(ConversationLinkPolicy.externalURL(url), url, address)
        }
        for address in ["file:///C:/Windows/System32/cmd.exe", "javascript:alert(1)", "cmd:/c calc", "ms-settings:display",
                        "vbscript:msgbox", "https:///no-host", "mailto:", "mailto:%20%20%20", "mailto:a%0Ab@example.com",
                        "mailto:%22a%22@example.com", "relative/path.md", "C:\\Windows\\notepad.exe"] {
            guard let url = URL(string: address) else { continue }
            XCTAssertNil(ConversationLinkPolicy.externalURL(url), address)
        }
    }
}
