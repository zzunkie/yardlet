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

    func testAChoiceMadeInOneWindowIsToldToTheOthers() throws {
        let suite = "yardlet-shown-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shown = ShownPreferences(defaults: defaults)
        XCTAssertEqual(shown.homeView, .now)
        XCTAssertFalse(shown.hidesConnectorOffers)
        XCTAssertEqual(shown.openedSetupSteps, "")
        var told: [String] = []
        withObservationTracking { _ = shown.homeView } onChange: { MainActor.assumeIsolated { told.append("home") } }
        withObservationTracking { _ = shown.hidesConnectorOffers } onChange: { MainActor.assumeIsolated { told.append("offers") } }
        withObservationTracking { _ = shown.openedSetupSteps } onChange: { MainActor.assumeIsolated { told.append("steps") } }
        shown.set(NewTaskHomeView.now.rawValue, for: NewTaskHomeView.key)
        XCTAssertEqual(told, [])
        shown.set(NewTaskHomeView.projects.rawValue, for: NewTaskHomeView.key)
        XCTAssertEqual(told, ["home"])
        shown.set(true, for: ConnectorImportSuggestion.dismissedKey)
        shown.set("one two", for: ConnectorSetupProgress.key)
        XCTAssertEqual(told, ["home", "offers", "steps"])
        XCTAssertEqual(ShownPreferences(defaults: defaults).homeView, .projects)
        XCTAssertTrue(shown.hidesConnectorOffers)
        XCTAssertEqual(shown.openedSetupSteps, "one two")
        shown.set("a view of a later version", for: NewTaskHomeView.key)
        XCTAssertEqual(shown.homeView, .now)
    }
}
