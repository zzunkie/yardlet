import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNextMessageSuggestionTests: XCTestCase {
    private typealias Chord = WindowsKeyChord
    private static let suggestion = "run the tests"
    private let tab = WindowsKeyChord(WindowsKeyChord.tab), right = WindowsKeyChord(0x27)

    private func takes(_ chord: WindowsKeyChord, text: String = "", isHeld: Bool = false, isComposing: Bool = false,
                       table: WindowsShortcutTable = .standard) -> Bool {
        ComposerSuggestionKey.takes(chord, text: text, isHeld: isHeld, isComposing: isComposing, table: table)
    }

    func testTabAndRightTakeTheSuggestionInAnEmptyBox() {
        XCTAssertTrue(takes(tab))
        XCTAssertTrue(takes(right))
        for chord in [tab, right] {
            XCTAssertFalse(takes(chord, text: "a"))
            XCTAssertFalse(takes(chord, isHeld: true), "A key still held from elsewhere takes nothing")
            XCTAssertFalse(takes(chord, isComposing: true), "The key belongs to the input method")
        }
    }

    func testOtherKeysTakeNothing() {
        for chord in [Chord(Chord.enter), Chord(Chord.escape), Chord(Chord.space), Chord(0x25), Chord(0x28),
                      Chord(Chord.tab, shift: true), Chord(Chord.tab, control: true), Chord(0x27, control: true),
                      Chord(0x27, shift: true), Chord(0x27, alt: true)] {
            XCTAssertFalse(takes(chord), chord.displayText)
        }
    }

    func testAChosenKeyTakesTheSuggestionInstead() {
        let table = WindowsShortcutTable.standard.assigning(.letter("Q"), to: .complete, send: .return)
        XCTAssertTrue(takes(.letter("Q"), table: table))
        XCTAssertFalse(takes(tab, table: table))
        XCTAssertTrue(takes(right, table: table))
    }

    func testTheSuggestionShowsOnlyWhileNothingIsWrittenAndNoTurnRuns() {
        let draft = TaskComposerDraft()
        draft.nextMessageSuggestion = Self.suggestion
        XCTAssertEqual(draft.shownNextMessageSuggestion(isEnabled: true, isRunning: false), Self.suggestion)
        XCTAssertNil(draft.shownNextMessageSuggestion(isEnabled: false, isRunning: false))
        XCTAssertNil(draft.shownNextMessageSuggestion(isEnabled: true, isRunning: true))
        draft.isBashMode = true
        XCTAssertNil(draft.shownNextMessageSuggestion(isEnabled: true, isRunning: false))
        draft.isBashMode = false
        draft.text = "c"
        draft.text = ""
        XCTAssertNil(draft.shownNextMessageSuggestion(isEnabled: true, isRunning: false), "Typing lets it go for good")
    }

    func testTakingItWritesItAtTheCaretsEndOnce() {
        let draft = TaskComposerDraft()
        draft.nextMessageSuggestion = Self.suggestion
        XCTAssertNil(draft.takeNextMessageSuggestion(isEnabled: true, isRunning: true))
        XCTAssertEqual(draft.text, "")
        XCTAssertEqual(draft.takeNextMessageSuggestion(isEnabled: true, isRunning: false), Self.suggestion)
        XCTAssertEqual(draft.text, Self.suggestion)
        XCTAssertNil(draft.nextMessageSuggestion)
        XCTAssertEqual(ComposerCard.selection(in: draft.text, remembered: draft.selection),
                       NSRange(location: Self.suggestion.utf16.count, length: 0))
        XCTAssertNil(draft.takeNextMessageSuggestion(isEnabled: true, isRunning: false))
    }

    func testTheSuggestionStandsInPlaceOfThePlaceholder() {
        XCTAssertEqual(ComposerPrompt(placeholder: "Ask").words, "Ask")
        XCTAssertEqual(ComposerPrompt(placeholder: "Ask", suggestion: Self.suggestion).words, Self.suggestion)
    }

    func testTheHelpNamesTheKeyThatTakesIt() {
        let standard = WindowsShortcutTable.standard
        func words(_ key: String) -> String {
            L10n.format("Press %1$@ to use the suggested message: %2$@", key, Self.suggestion)
        }
        XCTAssertEqual(ComposerPrompt.hint(taking: Self.suggestion, table: standard), words("Tab"))
        let arrow = standard.assigning(nil, to: .complete, send: .return)
        XCTAssertEqual(ComposerPrompt.hint(taking: Self.suggestion, table: arrow), words("Right"))
        let none = arrow.assigning(nil, to: .acceptSuggestion, send: .return)
        XCTAssertEqual(ComposerPrompt.hint(taking: Self.suggestion, table: none),
                       L10n.format("Suggested message: %@", Self.suggestion))
    }

    func testTheBoxFollowsTheSetting() throws {
        let suite = "yardlet-suggestions-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ComposerSendKeys.Choice.current(in: defaults).suggests, "On until turned off, as on the Mac")
        XCTAssertEqual(YardletSetting.nextMessageSuggestions.value(in: YardletSettingsContext(defaults: defaults)), YardletSetting.on)
        for isOn in [true, false] {
            defaults.set(isOn, forKey: NextMessageSuggestionPreference.key)
            XCTAssertEqual(ComposerSendKeys.Choice.current(in: defaults).suggests, isOn)
        }
    }
}
