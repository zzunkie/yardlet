import Foundation
import WinSDK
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
        wait(for: [told], timeout: 30)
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

    func testAValueSetAgainWhileTheFileIsWrittenStays() throws {
        let opened = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        nonisolated(unsafe) let preferences = opened
        let goesOn = NSLock(), writer = DispatchGroup()
        nonisolated(unsafe) var isDone = false
        DispatchQueue.global().async(group: writer) {
            while !goesOn.withLock({ isDone }) { _ = preferences.synchronize() }
        }
        var lost: [Int] = []
        let end = ContinuousClock.now + .seconds(3)
        var turn = 0
        while turn < 400 || ContinuousClock.now < end {
            preferences.removeObject(forKey: "turns")
            preferences.set(turn, forKey: "turns")
            if turn % 8 == 0 { Thread.sleep(forTimeInterval: 0.002) }
            if preferences.object(forKey: "turns") as? Int != turn { lost.append(turn) }
            turn += 1
        }
        goesOn.withLock { isDone = true }
        writer.wait()
        XCTAssertEqual(lost, [])
        XCTAssertEqual(try written { $0["turns"] as? Int == turn - 1 } as NSDictionary, ["turns": turn - 1])
    }

    func testALargeValueIsReadAtOnceAndReachesTheFile() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier(["draft": Data("early".utf8)])))
        XCTAssertEqual(preferences.data(forKey: "draft"), Data("early".utf8))
        let large = Data((0..<300_000).map { UInt8($0 % 251) })
        preferences.set(large, forKey: "draft")
        XCTAssertEqual(preferences.data(forKey: "draft"), large)
        XCTAssertEqual(preferences.dictionaryRepresentation()["draft"] as? Data, large)
        XCTAssertEqual(try written { $0["draft"] as? Data == large } as NSDictionary, ["draft": large])
        let later = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        XCTAssertEqual(later.data(forKey: "draft"), large)
        preferences.set(large, forKey: "draft")
        preferences.set("words", forKey: "draft")
        XCTAssertEqual(preferences.string(forKey: "draft"), "words")
        XCTAssertEqual(try written { $0["draft"] as? String == "words" } as NSDictionary, ["draft": "words"])
        preferences.set(large, forKey: "draft")
        preferences.removeObject(forKey: "draft")
        XCTAssertNil(preferences.data(forKey: "draft"))
        XCTAssertEqual(try written { $0.isEmpty } as NSDictionary, [:])
    }

    func testDataSetWhileTheFileIsWrittenStays() throws {
        let opened = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        nonisolated(unsafe) let preferences = opened
        let goesOn = NSLock(), writer = DispatchGroup(), names = ["one", "two", "three"]
        nonisolated(unsafe) var isDone = false
        DispatchQueue.global().async(group: writer) {
            while !goesOn.withLock({ isDone }) { _ = preferences.synchronize() }
        }
        var expected: [String: Any] = [:], lost: [String] = []
        func isSame(_ value: Any?, _ other: Any?) -> Bool {
            switch (value, other) {
            case (nil, nil): true
            case let (value as Data, other as Data): value == other
            case let (value as String, other as String): value == other
            default: false
            }
        }
        let end = ContinuousClock.now + .seconds(2)
        var turn = 0
        while turn < 300 || ContinuousClock.now < end {
            for (place, name) in names.enumerated() {
                switch (turn + place) % 3 {
                case 0:
                    expected[name] = nil
                    preferences.removeObject(forKey: name)
                case 1:
                    expected[name] = "\(turn)"
                    preferences.set("\(turn)", forKey: name)
                default:
                    let data = Data(repeating: UInt8(turn % 256), count: 20_000 + turn)
                    expected[name] = data
                    preferences.set(data, forKey: name)
                }
                if !isSame(preferences.object(forKey: name), expected[name]) { lost.append("\(name) \(turn)") }
            }
            if turn % 8 == 0 { Thread.sleep(forTimeInterval: 0.002) }
            turn += 1
        }
        goesOn.withLock { isDone = true }
        writer.wait()
        XCTAssertEqual(lost, [])
        let saved = try written { saved in names.allSatisfy { isSame(saved[$0], expected[$0]) } }
        XCTAssertEqual(names.filter { !isSame(saved[$0], expected[$0]) }, [])
    }

    func testAFileLeftHalfWrittenIsTakenFromItsCopy() throws {
        let whole = try PropertyListSerialization.data(fromPropertyList: ["theme": "dark", "size": 240], format: .xml, options: 0)
        for broken in [Data(), Data(whole.prefix(whole.count / 2))] {
            let folder = folder.appending(path: "\(broken.count)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try whole.write(to: folder.appending(path: "\(WindowsPreferences.copyName).plist"))
            try broken.write(to: folder.appending(path: "\(WindowsPreferences.fileName).plist"))
            let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier(["theme": "light"])))
            XCTAssertEqual(preferences.string(forKey: "theme"), "dark")
            XCTAssertEqual(preferences.integer(forKey: "size"), 240)
        }
    }

    func testSettingsInAFolderBeyondASCIICountAsWrittenOnlyWhenTheyAre() throws {
        let opened = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])) as? WindowsPreferences)
        opened.set("light", forKey: "theme")
        XCTAssertTrue(opened.writeNow())
        opened.set("dark", forKey: "theme")
        let plist = folder.appending(path: "\(WindowsPreferences.fileName).plist")
        let holder = plist.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, GENERIC_READ, DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertNotEqual(holder, INVALID_HANDLE_VALUE)
        XCTAssertFalse(opened.writeNow())
        CloseHandle(holder)
        XCTAssertTrue(opened.writeNow())
        XCTAssertEqual(try written { !$0.isEmpty } as NSDictionary, ["theme": "dark"])
    }

    func testDamagedSettingsAreKeptNextToTheNewOnes() throws {
        let damaged = Data("<plist><dict><key>theme".utf8)
        try damaged.write(to: folder.appending(path: "\(WindowsPreferences.fileName).plist"))
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        preferences.set("dark", forKey: "theme")
        XCTAssertEqual(try written { !$0.isEmpty } as NSDictionary, ["theme": "dark"])
        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(WindowsPreferences.fileName)-unreadable-") }
        XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [damaged])
    }

    @MainActor
    func testDamagedSettingsWithoutACopyAreTold() async throws {
        let failures = StateFileFailures.shared
        failures.reset()
        failures.isOn = true
        defer {
            failures.isOn = false
            failures.reset()
        }
        let plist = folder.appending(path: "\(WindowsPreferences.fileName).plist")
        try Data("<plist><dict><key>theme".utf8).write(to: plist)
        _ = WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:]))
        for _ in 0..<500 where failures.unreadable.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(failures.unreadable, [plist])
    }

    func testTheCopyFollowsTheFileAndGoesWithIt() throws {
        let file = folder.appending(path: "a.plist"), kept = folder.appending(path: "b.plist")
        let copy = PreferencesCopy(file: file, copy: kept)
        let first = try PropertyListSerialization.data(fromPropertyList: ["size": 1], format: .xml, options: 0)
        try first.write(to: file)
        try copy.restore()
        copy.keep()
        XCTAssertEqual(try Data(contentsOf: kept), first)
        try Data().write(to: file)
        copy.keep()
        XCTAssertEqual(try Data(contentsOf: kept), first)
        try FileManager.default.removeItem(at: file)
        try copy.restore()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.nativePath))
        copy.keep()
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.nativePath))
    }

    func testAChangeReachesTheCopyToo() throws {
        let preferences = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: Self.earlier([:])))
        preferences.set("dark", forKey: "theme")
        XCTAssertEqual(try written(to: WindowsPreferences.copyName) { !$0.isEmpty } as NSDictionary, ["theme": "dark"])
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

    private func written(to name: String = WindowsPreferences.fileName,
                         when isExpected: ([String: Any]) -> Bool) throws -> [String: Any] {
        let file = folder.appending(path: "\(name).plist")
        var found: [String: Any]?
        for _ in 0..<600 {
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
