import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsShortcutTests: XCTestCase {
    private typealias Chord = WindowsKeyChord

    func testNoTwoCommandsOfOnePlaceShareADefault() {
        for scope in WindowsShortcut.Scope.allCases {
            for send in SendShortcut.allCases {
                let chords = WindowsShortcut.all.filter { $0.scope == scope }.flatMap { $0.defaults(send: send) }
                XCTAssertEqual(Set(chords).count, chords.count, scope.rawValue)
            }
        }
        XCTAssertEqual(Set(WindowsShortcut.all.map(\.id)).count, WindowsShortcut.all.count)
    }

    func testThePanelsHaveTheMacsNumbers() {
        let commands: [WindowsShortcut] = [.surfaceChat, .surfaceReview, .surfaceTerminal, .surfaceBrowser]
        XCTAssertEqual(commands.map { WindowsShortcutTable.standard.displayText(for: $0) }, ["Ctrl+1", "Ctrl+2", "Ctrl+3", "Ctrl+4"])
        XCTAssertFalse(TerminalKeys.keepsFromWindow(TerminalKeys.Press(key: 0x33, control: true)))
    }

    func testAPlainNumberChoosesInAList() {
        XCTAssertEqual(Chord(0x31).choice, 1)
        XCTAssertEqual(Chord(0x69).choice, 9)
        XCTAssertNil(Chord(0x30).choice)
        XCTAssertNil(Chord(0x60).choice)
        XCTAssertNil(Chord(0x31, control: true).choice)
        XCTAssertNil(Chord(0x31, shift: true).choice)
        XCTAssertNil(Chord(0x41).choice)
    }

    func testAChordIsSavedAndShown() throws {
        for command in WindowsShortcut.all {
            for chord in command.defaults() {
                XCTAssertEqual(Chord(notation: chord.notation), chord)
                XCTAssertFalse(chord.displayText.contains("?"), command.id)
            }
        }
        XCTAssertEqual(Chord.letter("D", shift: true, alt: true).displayText, "Ctrl+Alt+Shift+D")
        XCTAssertEqual(Chord(0x71).displayText, "F2")
        XCTAssertEqual(Chord(0x6B, control: true), Chord(0xBB, control: true))
        XCTAssertNotEqual(Chord(0x61, alt: true), Chord(0x31, alt: true))
        XCTAssertNil(Chord(notation: "C:999"))
        XCTAssertNil(Chord(notation: ""))
    }

    func testKeysThatWindowsOrATextBoxNeedAreRefused() {
        for chord in [Chord(0x73, alt: true), .letter("C"), Chord(0x41), Chord(0x41, shift: true), Chord(0x25, control: true),
                      Chord(0xFF, control: true)] {
            guard case .refused = WindowsShortcutTable.standard.proposal(chord, for: .palette, send: .return) else {
                XCTFail(chord.displayText)
                continue
            }
        }
        for chord in [Chord(0x75), Chord(0x41, alt: true), .letter("Q")] {
            XCTAssertEqual(WindowsShortcutTable.standard.proposal(chord, for: .palette, send: .return), .ready)
        }
    }

    func testAChosenKeyTakesTheDefaultsPlace() {
        let table = WindowsShortcutTable.standard.assigning(.letter("Q"), to: .palette, send: .return)
        XCTAssertEqual(table.commands(for: .letter("Q"), in: .window), [.palette])
        XCTAssertTrue(table.commands(for: .letter("K"), in: .window).isEmpty)
        XCTAssertEqual(table.displayText(for: .palette), "Ctrl+Q")
        XCTAssertTrue(table.assigning(.letter("K"), to: .palette, send: .return).overrides.isEmpty)
        let cleared = table.assigning(nil, to: .palette, send: .return)
        XCTAssertNil(cleared.displayText(for: .palette))
        XCTAssertNil(cleared.allKeys(for: .palette, send: .return))
    }

    func testATakenKeyIsAskedAbout() {
        let table = WindowsShortcutTable.standard
        XCTAssertEqual(table.proposal(.letter("N"), for: .palette, send: .return), .conflicts([.newTask]))
        XCTAssertEqual(table.proposal(.letter("T"), for: .newTab, send: .return), .ready)
        XCTAssertEqual(table.proposal(.letter("L"), for: .palette, send: .return), .conflicts([.browserAddress]))
        let taken = table.assigning(.letter("N"), to: .palette, send: .return, replacing: [.newTask])
        XCTAssertEqual(taken.commands(for: .letter("N"), in: .window), [.palette])
        XCTAssertEqual(taken.proposal(.letter("N"), for: .newTask, send: .return), .conflicts([.palette]))
    }

    func testTheBrowserAndTheTerminalFollowTheTable() {
        let table = WindowsShortcutTable.standard
            .assigning(.letter("Q"), to: .browserFind, send: .return)
            .assigning(.letter("Q", shift: true), to: .toggleTerminal, send: .return)
            .assigning(.letter("Y", alt: true), to: .attachSelection, send: .return)
        func press(_ letter: Unicode.Scalar, shift: Bool = false, alt: Bool = false) -> TerminalKeys.Press {
            TerminalKeys.Press(key: Int32(letter.value), control: true, shift: shift, alt: alt)
        }
        XCTAssertEqual(BrowserPanelCommand.of(press("Q"), inPage: true, table: table), .find)
        XCTAssertNil(BrowserPanelCommand.of(press("F"), inPage: true, table: table))
        XCTAssertFalse(TerminalKeys.keepsFromWindow(press("Q", shift: true), table: table))
        XCTAssertTrue(TerminalKeys.keepsFromWindow(press("J"), table: table))
        XCTAssertFalse(TerminalKeys.keepsFromWindow(press("J")))
        XCTAssertTrue(TerminalKeys.keepsFromWindow(press("Y", alt: true), table: table))
        XCTAssertEqual(TerminalKeys.action(for: press("Y", alt: true), hasSelection: true, applicationCursor: false, table: table),
                       .attachSelection)
    }

    func testAMessageIsSentByTheChosenKey() {
        let table = WindowsShortcutTable.standard.assigning(.letter("Q"), to: .composerSend, send: .return)
        func resolve(_ chord: Chord, _ keys: SendShortcut = .return) -> ComposerReturnKey? {
            ComposerReturnKey.resolve(chord, keys: keys, draft: "", table: table)
        }
        XCTAssertEqual(resolve(.letter("Q")), .send)
        XCTAssertNil(resolve(Chord(Chord.enter)))
        XCTAssertEqual(resolve(Chord(Chord.enter, control: true)), .alternate)
        XCTAssertEqual(resolve(Chord(Chord.enter, shift: true)), .newline)
        XCTAssertEqual(ComposerReturnKey.resolve(Chord(Chord.enter), keys: .return, draft: ""), .send)
    }

    @MainActor
    func testTheEditorAsksBeforeItTakesAKeyAndKeepsWhatWasChosen() throws {
        let suite = "yardlet-shortcuts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let editor = WindowsShortcutEditor(preferences: WindowsShortcutPreferences(defaults: defaults))
        editor.send = { .return }

        editor.start(.palette)
        XCTAssertTrue(editor.isRecording)
        editor.record(.letter("N"))
        XCTAssertEqual(editor.edit, .conflict(.letter("N"), [.newTask]))
        XCTAssertFalse(editor.isRecording)
        editor.set(.letter("N"), for: .palette, replacing: [.newTask])
        XCTAssertNil(editor.selection)

        editor.start(.help)
        editor.record(Chord(0x73, alt: true))
        guard case .refused = editor.edit else { return XCTFail("not refused") }
        editor.start(.help)
        editor.record(Chord(Chord.escape))
        XCTAssertNil(editor.selection)

        let saved = WindowsShortcutPreferences(defaults: defaults).table
        XCTAssertEqual(saved.displayText(for: .palette), "Ctrl+N")
        XCTAssertNil(saved.displayText(for: .newTask))
        XCTAssertEqual(saved.displayText(for: .help), "F1")
        editor.restoreAll()
        XCTAssertTrue(WindowsShortcutPreferences(defaults: defaults).table.overrides.isEmpty)
    }

    @MainActor
    func testRecordingLeavesTheKeysThatMoveAndPress() {
        func isRecorded(_ key: Int32, control: Bool = false) -> Bool {
            TaskKeys.isRecorded(TerminalKeys.Press(key: key, control: control))
        }
        for key in [Chord.tab, Chord.enter, Chord.space] {
            XCTAssertFalse(isRecorded(key))
            XCTAssertTrue(isRecorded(key, control: true))
        }
        XCTAssertTrue(isRecorded(Chord.escape))
        XCTAssertTrue(isRecorded(0x70))
    }
}
