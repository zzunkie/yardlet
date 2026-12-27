import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsShownPreferencesTests: XCTestCase {
    func testOnlyAChangedPreferenceIsTold() throws {
        let suite = "yardlet-shown-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shown = ShownPreferences(defaults: defaults)
        XCTAssertTrue(shown.suggestsPages)
        XCTAssertEqual(shown.autoFixPrompt, .ask)
        var told: [String] = []
        withObservationTracking { _ = shown.suggestsPages } onChange: { MainActor.assumeIsolated { told.append("pages") } }
        withObservationTracking { _ = shown.autoFixPrompt } onChange: { MainActor.assumeIsolated { told.append("prompt") } }
        defaults.set("something", forKey: "another")
        defaults.set(true, forKey: BrowserPageSuggestionPreference.key)
        shown.read()
        XCTAssertEqual(told, [])
        defaults.set(PullRequestAutoFixPrompt.never.rawValue, forKey: PullRequestAutoFixPrompt.preferenceKey)
        shown.read()
        XCTAssertEqual(told, ["prompt"])
        defaults.set(false, forKey: BrowserPageSuggestionPreference.key)
        shown.read()
        XCTAssertEqual(told, ["prompt", "pages"])
        XCTAssertFalse(shown.suggestsPages)
        XCTAssertEqual(shown.autoFixPrompt, .never)
    }
}
