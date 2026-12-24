import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPreferencesTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 설정 \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAChangeIsInTheFileSoonWithoutAQuit() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        preferences.set(true, forKey: "flag")
        preferences.set("dark", forKey: "theme")
        preferences.set(["ko"], forKey: "languages")
        XCTAssertEqual(try written { $0.count == 3 } as NSDictionary, ["flag": true, "theme": "dark", "languages": ["ko"]])
        preferences.set("light", forKey: "theme")
        preferences.removeObject(forKey: "flag")
        XCTAssertEqual(try written { $0.count == 2 } as NSDictionary, ["theme": "light", "languages": ["ko"]])
    }

    func testTheFirstStartTakesTheEarlierPreferencesAndLaterOnesDoNot() throws {
        let first = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier(["theme": "dark", "size": 240])))
        XCTAssertEqual(first.string(forKey: "theme"), "dark")
        XCTAssertEqual(try written { $0.count == 2 } as NSDictionary, ["theme": "dark", "size": 240])
        let second = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier(["theme": "light", "new": 1])))
        XCTAssertEqual(second.string(forKey: "theme"), "dark")
        XCTAssertNil(second.object(forKey: "new"))
    }

    func testAChangeTellsThoseWhoFollowThePreferences() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        let told = expectation(forNotification: UserDefaults.didChangeNotification, object: preferences)
        told.expectedFulfillmentCount = 2
        preferences.set(200_000, forKey: "limit")
        preferences.removeObject(forKey: "limit")
        wait(for: [told], timeout: 1)
    }

    func testARemovedValueIsGoneAtOnceEvenWhenItWasInTheFile() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        preferences.set(1.25, forKey: "zoom")
        preferences.set("dark", forKey: "theme")
        XCTAssertEqual(try written { $0.count == 2 } as NSDictionary, ["zoom": 1.25, "theme": "dark"])
        preferences.removeObject(forKey: "zoom")
        XCTAssertNil(preferences.object(forKey: "zoom"))
        preferences.set(nil, forKey: "theme")
        XCTAssertNil(preferences.string(forKey: "theme"))
        XCTAssertEqual(try written { $0.isEmpty } as NSDictionary, [:])
    }

    func testAChosenLanguageIsReadBack() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        XCTAssertEqual(AppLanguagePreference.stored(in: preferences), .system)
        let chosen = try XCTUnwrap(AppLanguagePreference.availableCases.first { $0 != .system })
        AppLanguagePreference.store(chosen, in: preferences)
        XCTAssertEqual(AppLanguagePreference.stored(in: preferences), chosen)
        AppLanguagePreference.store(.system, in: preferences)
        XCTAssertEqual(AppLanguagePreference.stored(in: preferences), .system)
    }

    private static func earlier(_ values: [String: Any]) -> UserDefaults {
        EarlierPreferences(values)
    }

    private func written(when isExpected: ([String: Any]) -> Bool) throws -> [String: Any] {
        let file = folder.appending(path: "\(WindowsPreferences.fileName).plist")
        var found: [String: Any]?
        for _ in 0..<60 {
            found = Self.values(in: file) ?? found
            if let found, isExpected(found) { return found }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return try XCTUnwrap(found, "The preferences file could not be read")
    }

    private static func values(in file: URL) -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: file.nativePath) else { return [:] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}

private final class EarlierPreferences: UserDefaults {
    private var values: [String: Any] = [:]

    convenience init(_ values: [String: Any]) {
        self.init(suiteName: "yardlet-earlier-\(UUID().uuidString)")!
        self.values = values
    }

    override func dictionaryRepresentation() -> [String: Any] { values }
}
