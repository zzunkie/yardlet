import XCTest
@testable import NativeHarnessClient

final class WindowsComposerKeysTests: XCTestCase {
    private func key(_ keys: SendShortcut, draft: String = "", control: Bool = false, shift: Bool = false,
                     alt: Bool = false) -> ComposerReturnKey? {
        ComposerReturnKey(control: control, shift: shift, alt: alt, keys: keys, draft: draft)
    }

    func testEnterSendsAsTheSettingSays() {
        XCTAssertEqual(key(.return, draft: "a\rb"), .send)
        XCTAssertEqual(key(.return, control: true), .alternate)
        XCTAssertNil(key(.return, control: true, shift: true))

        XCTAssertEqual(key(.commandReturnForMultiline, draft: "one line"), .send)
        XCTAssertEqual(key(.commandReturnForMultiline, draft: "a\rb"), .newline)
        XCTAssertEqual(key(.commandReturnForMultiline, draft: "a\rb", control: true), .send)

        XCTAssertEqual(key(.commandReturn, draft: "one line"), .newline)
        XCTAssertEqual(key(.commandReturn, control: true), .send)
        XCTAssertEqual(key(.commandReturn, control: true, shift: true), .alternate)
    }

    func testShiftEnterAlwaysStartsALineAndAltEnterIsNotTaken() {
        for keys in SendShortcut.allCases {
            XCTAssertEqual(key(keys, shift: true), .newline)
            XCTAssertNil(key(keys, alt: true))
        }
    }

    func testTheKeyShownOnAnApprovalIsOneThatAllowsIt() {
        for keys in SendShortcut.allCases {
            let symbol = ComposerReturnKey.allowSymbol(keys)
            XCTAssertEqual(key(keys, control: symbol == "Ctrl+Enter"), .send)
        }
    }

    @MainActor
    func testTheSettingIsShownWithWindowsKeys() throws {
        let suite = "yardlet-keys-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let setting = try XCTUnwrap(YardletSettingCatalog.setting("send_shortcut"))
        XCTAssertTrue(setting.isShown(in: YardletSettingsContext(defaults: defaults)))
        XCTAssertFalse(setting.choices.map(\.title).contains { $0.contains("⌘") })
        XCTAssertEqual(ComposerSendKeys.Choice.current(in: defaults).keys, .return)
        defaults.set(SendShortcut.commandReturn.rawValue, forKey: SendShortcut.preferenceKey)
        XCTAssertEqual(ComposerSendKeys.Choice.current(in: defaults).keys, .commandReturn)
    }
}
