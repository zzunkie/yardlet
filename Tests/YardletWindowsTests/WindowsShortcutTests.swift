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

    func testARestoredCommandLeavesAChosenKeyToItsHolder() {
        let second = Chord.letter("B")
        let taken = WindowsShortcutTable.standard.assigning(second, to: .archive, send: .return, replacing: [.toggleSidebar])
        let restored = taken.assigning(WindowsShortcut.toggleSidebar.defaults().first, to: .toggleSidebar, send: .return)
        XCTAssertFalse(restored.isCustomized(.toggleSidebar))
        XCTAssertEqual(restored.commands(for: second, in: .window), [.archive])
        XCTAssertEqual(restored.chords(for: .toggleSidebar), WindowsShortcut.toggleSidebar.defaults().filter { $0 != second })
        XCTAssertEqual(restored.proposal(second, for: .toggleSidebar, send: .return), .conflicts([.archive]))
        let free = restored.assigning(nil, to: .archive, send: .return)
        XCTAssertEqual(free.commands(for: second, in: .window), [.toggleSidebar])
    }

    func testFixedKeysAreWhatTheCodeActsOn() {
        for (key, mark) in [(WindowsFixedKey.bold, ComposerMarkdown.InlineMark.bold), (.italic, .italic), (.code, .code)] {
            XCTAssertEqual(key.chords.map { ComposerMarkdown.mark(for: $0) }, [mark])
        }
        for scope in [WindowsShortcut.Scope.composer, .palette] {
            XCTAssertEqual(WindowsFixedKey.paletteRun.chords.map { ComposerListKey($0, in: scope) }, [.choose])
            XCTAssertEqual(WindowsFixedKey.paletteClose.chords.map { ComposerListKey($0, in: scope) }, [.dismiss])
        }
    }

    func testTheNumbersOfAListCanBeChanged() {
        let table = WindowsShortcutTable.standard
        for scope in [WindowsShortcut.Scope.models, .question] {
            XCTAssertEqual((1...9).map { table.number(Chord(0x30 + $0), in: scope) }, (1...9).map { $0 })
            XCTAssertEqual(table.number(Chord(0x69), in: scope), 9)
            XCTAssertNil(table.number(Chord(0x31, control: true), in: scope))
        }
        XCTAssertEqual(table.proposal(Chord(0x32), for: .modelOption(1), send: .return), .conflicts([.modelOption(2)]))
        XCTAssertEqual(table.proposal(Chord(0x31), for: .modelOption(1), send: .return), .ready)
        XCTAssertEqual(table.proposal(.letter("K"), for: .answerOption(1), send: .return), .conflicts([.palette]))
        let key = Chord(0x51, alt: true)
        XCTAssertEqual(table.proposal(key, for: .modelOption(1), send: .return), .ready)
        let moved = table.assigning(key, to: .modelOption(1), send: .return)
        XCTAssertEqual(moved.number(key, in: .models), 1)
        XCTAssertNil(moved.number(Chord(0x31), in: .models))
        XCTAssertNil(moved.number(key, in: .question))
        XCTAssertEqual(moved.number(Chord(0x31), in: .question), 1)
        XCTAssertEqual(moved.proposal(key, for: .answerOption(3), send: .return), .ready)
        let both = moved.assigning(key, to: .answerOption(3), send: .return)
        XCTAssertEqual([both.number(key, in: .models), both.number(key, in: .question)], [1, 3])
        let swapped = table.assigning(Chord(0x32), to: .modelOption(1), send: .return, replacing: [.modelOption(2)])
        XCTAssertEqual([swapped.number(Chord(0x32), in: .models), swapped.number(Chord(0x32), in: .question)], [1, 2])
        let viewer = table.assigning(Chord(0x31), to: .imageFit, send: .return)
        XCTAssertEqual(table.proposal(Chord(0x31), for: .imageFit, send: .return), .ready)
        XCTAssertEqual([viewer.number(Chord(0x31), in: .models), viewer.number(Chord(0x31), in: .question)], [1, 1])
        XCTAssertEqual(viewer.chords(for: .imageFit), [Chord(0x31)])
    }

    func testEveryKeyTheTerminalKeepsForItselfIsListed() {
        func key(for action: TerminalKeys.Action?) -> WindowsFixedKey? {
            switch action {
            case .copy?: .terminalCopy
            case .paste?: .terminalPaste
            case .selectAll?: .terminalSelectAll
            case .scrollPages?, .scrollLines?, .scrollToEnd?: .terminalScroll
            case .send?, .attachSelection?, nil: nil
            }
        }
        var found: [WindowsFixedKey: Set<Chord>] = [:]
        for code in Int32(0x08)...0xDE {
            for flags in 0..<8 {
                let press = TerminalKeys.Press(key: code, control: flags & 1 != 0, shift: flags & 2 != 0, alt: flags & 4 != 0)
                let action = TerminalKeys.action(for: press, hasSelection: true, applicationCursor: false)
                if let key = key(for: action) { found[key, default: []].insert(Chord(press)) }
            }
        }
        for key in [WindowsFixedKey.terminalCopy, .terminalPaste, .terminalSelectAll, .terminalScroll] {
            XCTAssertEqual(found[key], Set(key.chords), key.rawValue)
        }
    }

    func testAFixedKeyOfTheSamePlaceIsNotFree() {
        let table = WindowsShortcutTable.standard
        let taken: [(Chord, WindowsShortcut)] = [
            (.letter("S"), .palette), (.letter("S"), .composerSend), (.letter("I"), .composerNewline),
            (.letter("C", shift: true), .attachSelection), (Chord(0x26, control: true, shift: true), .attachSelection)
        ]
        for (chord, command) in taken {
            guard case .refused = table.proposal(chord, for: command, send: .return) else {
                XCTFail("\(command.id) \(chord.displayText)")
                continue
            }
        }
        XCTAssertEqual(table.proposal(.letter("E"), for: .palette, send: .return), .ready)
        XCTAssertEqual(table.proposal(.letter("B"), for: .toggleSidebar, send: .return), .ready)
        for command in WindowsShortcut.all {
            for chord in command.defaults() { XCTAssertNil(WindowsFixedKey.holding(chord, in: command.scope), command.id) }
        }
    }

    func testAFixedKeyIsListedOnlyWhileItWorks() {
        let table = WindowsShortcutTable.standard
        XCTAssertEqual(WindowsFixedKey.bold.keys(in: table), "Ctrl+B")
        XCTAssertNil(WindowsFixedKey.code.keys(in: table.assigning(.letter("E"), to: .palette, send: .return)))
        XCTAssertNil(WindowsFixedKey.saveFile.keys(in: WindowsShortcutTable(overrides: ["palette": "C:83"])))
        for command in [WindowsShortcut.palette, .previousFindMatch] {
            XCTAssertNil(WindowsFixedKey.replaceInFile.keys(in: table.assigning(.letter("H"), to: command, send: .return)), command.id)
        }
        for key in WindowsFixedKey.allCases {
            XCTAssertNotNil(key.keys(in: table), key.rawValue)
            XCTAssertFalse(key.keys(in: table)?.contains("?") == true, key.rawValue)
            XCTAssertTrue(FixedKeyRows.found(key.name, in: table).contains { $0.name == key.name }, key.rawValue)
        }
        XCTAssertEqual(FixedKeyRows.found("", in: table).count, WindowsFixedKey.allCases.count)
        XCTAssertTrue(FixedKeyRows.found("no such key", in: table).isEmpty)
    }

    func testACommandWithoutAKeyTakesOneAndGivesItBack() {
        let table = WindowsShortcutTable.standard, key = Chord.letter("P", shift: true)
        XCTAssertTrue(WindowsShortcut.all.contains(.togglePinTab))
        XCTAssertNil(table.allKeys(for: .togglePinTab, send: .return))
        XCTAssertFalse(table.isCustomized(.togglePinTab))
        XCTAssertEqual(table.proposal(key, for: .togglePinTab, send: .return), .ready)
        let chosen = table.assigning(key, to: .togglePinTab, send: .return)
        XCTAssertEqual(chosen.commands(for: key, in: .window), [.togglePinTab])
        XCTAssertTrue(chosen.actsOnce(key))
        XCTAssertTrue(chosen.assigning(nil, to: .togglePinTab, send: .return).overrides.isEmpty)
    }

    @MainActor
    func testRestoringACommandWithoutADefaultClearsItsKey() throws {
        let suite = "yardlet-shortcuts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let editor = WindowsShortcutEditor(preferences: WindowsShortcutPreferences(defaults: defaults))
        editor.send = { .return }
        editor.start(.togglePinTab)
        editor.record(.letter("P", shift: true))
        XCTAssertTrue(editor.preferences.table.isCustomized(.togglePinTab))
        editor.start(.togglePinTab)
        editor.restore(.togglePinTab)
        XCTAssertFalse(editor.preferences.table.isCustomized(.togglePinTab))
        XCTAssertNil(editor.selection)
    }

    func testTwoCommandsSavedOnOneKeyDontShareIt() {
        let table = WindowsShortcutTable(overrides: ["archive": "C:81", "palette": "C:81", "rename": "A:68"])
        XCTAssertEqual(table.commands(for: .letter("Q"), in: .window), [.palette])
        XCTAssertNil(table.displayText(for: .archive))
        XCTAssertEqual(table.chords(for: .browserAddress), [.letter("L")])
        let shared = WindowsShortcutTable(overrides: ["browserClose": "C:87"])
        XCTAssertEqual(shared.chords(for: .closeTab), WindowsShortcut.closeTab.defaults())
        let sending = WindowsShortcutTable(overrides: ["composerAlternate": "", "sendMail": "", "palette": "C:13"])
        XCTAssertEqual(sending.displayText(for: .composerSend, send: .commandReturn), "Ctrl+Enter")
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

    func testAHeldKeyClosesOpensOrSplitsOnce() {
        let table = WindowsShortcutTable.standard
        for chord in [Chord.letter("W"), Chord(0x73, control: true), .letter("A", shift: true), .letter("N", shift: true),
                      .letter("D", shift: true), .letter("D", shift: true, alt: true)] {
            XCTAssertTrue(table.actsOnce(chord), chord.displayText)
        }
        for command in [WindowsShortcut.help, .newTab, .togglePinned, .rename, .markUnread, .toggleSidebar, .toggleSidePanel, .toggleTerminal, .sendMail] {
            XCTAssertFalse(table.chords(for: command).isEmpty, command.id)
            for chord in table.chords(for: command) { XCTAssertTrue(table.actsOnce(chord), chord.displayText) }
        }
        for chord in [Chord(0xBB, control: true), Chord(Chord.tab, control: true), Chord(0x25, alt: true)] {
            XCTAssertFalse(table.actsOnce(chord), chord.displayText)
        }
        let chosen = table.assigning(.letter("Q"), to: .archive, send: .return)
        XCTAssertTrue(chosen.actsOnce(.letter("Q")))
        XCTAssertFalse(chosen.actsOnce(.letter("A", shift: true)))
    }

    func testTheTabKeysGoThroughTheTasksWhileNoTabsAreShown() {
        XCTAssertEqual(WindowsShortcut.nextTab.standing(canSelectTab: true), .nextTab)
        XCTAssertEqual(WindowsShortcut.previousTab.standing(canSelectTab: true), .previousTab)
        XCTAssertEqual(WindowsShortcut.nextTab.standing(canSelectTab: false), .nextTask)
        XCTAssertEqual(WindowsShortcut.previousTab.standing(canSelectTab: false), .previousTask)
        for command in WindowsShortcut.all where command != .nextTab && command != .previousTab {
            XCTAssertEqual(command.standing(canSelectTab: false), command, command.id)
        }
        let table = WindowsShortcutTable.standard
        for command in [WindowsShortcut.nextTab, .previousTab, .nextTask, .previousTask] {
            for chord in table.chords(for: command) { XCTAssertFalse(table.actsOnce(chord), chord.displayText) }
        }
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

    func testAChosenSendKeySendsOnceWhileHeld() {
        XCTAssertFalse(ComposerReturnKey.send.skips(.letter("Q"), isHeld: false))
        XCTAssertTrue(ComposerReturnKey.send.skips(.letter("Q"), isHeld: true))
        XCTAssertTrue(ComposerReturnKey.alternate.skips(.letter("Q"), isHeld: true))
        XCTAssertFalse(ComposerReturnKey.newline.skips(.letter("Q"), isHeld: true))
        XCTAssertFalse(ComposerReturnKey.send.skips(Chord(Chord.enter), isHeld: true), "An input method sends Enter again")
    }

    func testTheImageViewerTakesAKeyAlone() {
        let table = WindowsShortcutTable.standard
        let plain: [Chord] = [Chord(0x4A), Chord(0x22), Chord(0x25, control: true)]
        for chord in plain {
            XCTAssertEqual(table.proposal(chord, for: .imageNext, send: .return), .ready, chord.displayText)
            for command in [WindowsShortcut.paletteNext, .sendMail, .previousFindMatch, .nextSuggestion] {
                guard case .refused = table.proposal(chord, for: command, send: .return) else {
                    XCTFail("\(command.id) \(chord.displayText)")
                    continue
                }
            }
        }
        guard case .refused = table.proposal(Chord(0x73, alt: true), for: .imageNext, send: .return) else {
            return XCTFail("Windows closes a window with it")
        }
        let next = table.assigning(Chord(0x4A), to: .imageNext, send: .return)
        XCTAssertEqual(next.commands(for: Chord(0x4A), in: .images), [.imageNext])
        XCTAssertTrue(next.commands(for: Chord(0x27), in: .images).isEmpty)
    }

    func testAPlacesKeysAreItsOwn() {
        let table = WindowsShortcutTable.standard
        let send = Chord(Chord.enter, control: true), back = Chord(Chord.enter, shift: true)
        XCTAssertEqual(table.commands(for: send, in: .mail), [.sendMail])
        XCTAssertEqual(table.commands(for: send, in: .composer), [.composerAlternate])
        XCTAssertEqual(table.commands(for: back, in: .findBar), [.previousFindMatch])
        XCTAssertEqual(table.commands(for: .letter("0"), in: .images), [.imageFit])
        XCTAssertEqual(table.commands(for: .letter("0"), in: .window), [.actualSize])
        XCTAssertEqual(table.commands(for: Chord(0x6B, control: true), in: .images), [.imageZoomIn])
        XCTAssertEqual(table.proposal(send, for: .sendMail, send: .return), .ready)
        XCTAssertEqual(table.proposal(send, for: .palette, send: .return), .conflicts([.composerAlternate, .sendMail]))
    }

    func testAListFollowsTheTable() {
        let up = Chord(0x26), down = Chord(0x28), other = Chord.letter("J", alt: true)
        for scope in [WindowsShortcut.Scope.composer, .palette] {
            XCTAssertEqual(ComposerListKey(up, in: scope), .previous)
            XCTAssertEqual(ComposerListKey(down, in: scope), .next)
            XCTAssertEqual(ComposerListKey(Chord(Chord.enter), in: scope), .choose)
            XCTAssertEqual(ComposerListKey(Chord(Chord.escape), in: scope), .dismiss)
            XCTAssertNil(ComposerListKey(Chord(Chord.enter, shift: true), in: scope))
            XCTAssertNil(ComposerListKey(Chord(0x41), in: scope))
        }
        XCTAssertEqual(ComposerListKey(Chord(Chord.tab), in: .composer), .complete)
        XCTAssertNil(ComposerListKey(Chord(Chord.tab), in: .palette))
        let table = WindowsShortcutTable.standard.assigning(other, to: .nextSuggestion, send: .return)
        XCTAssertEqual(ComposerListKey(other, in: .composer, table: table), .next)
        XCTAssertNil(ComposerListKey(down, in: .composer, table: table))
        XCTAssertEqual(ComposerListKey(down, in: .palette, table: table), .next)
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

    func testASendButtonNamesTheKeyThatSends() {
        for keys in [SendShortcut.return, .commandReturn] where !keys.sendSymbol.isEmpty {
            XCTAssertEqual(ComposerParts.help("Send", sending: keys), "Send (\(keys.sendSymbol))")
        }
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
