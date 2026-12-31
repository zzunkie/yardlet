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

    @MainActor
    func testADraftComesBackWithItsCaretAndANewOneWithTheCaretAtItsEnd() {
        let draft = TaskComposerDraft(), text = "가나\n\u{1F600} abc"
        draft.text = text
        XCTAssertEqual(ComposerCard.selection(in: text, remembered: draft.selection), NSRange(location: 9, length: 0))
        draft.rememberSelection(NSRange(location: 3, length: 2), in: "가나\n\u{1F600} abc")
        XCTAssertEqual(ComposerCard.selection(in: text, remembered: draft.selection), NSRange(location: 3, length: 2))
        draft.rememberSelection(NSRange(location: 1, length: 0), in: "other")
        XCTAssertEqual(ComposerCard.selection(in: text, remembered: draft.selection), NSRange(location: 3, length: 2))
        XCTAssertEqual(ComposerCard.selection(in: "", remembered: nil), NSRange(location: 0, length: 0))
    }

    @MainActor
    func testAnAttachedSelectionIsAddedBehindWhatWasTyped() {
        for typed in ["", "가나 \u{1F600}\n\u{D558}"] {
            let draft = TaskComposerDraft()
            draft.text = typed
            TerminalSelectionText.attach("swift build\nok", from: "PowerShell", to: draft)
            XCTAssertTrue(ComposerCard.adds(draft.text, to: typed))
            let edit = ComposerCard.edit(from: typed, to: draft.text)
            XCTAssertEqual(edit.range, NSRange(location: typed.utf16.count, length: 0))
            XCTAssertEqual(typed + edit.replacement, draft.text)
        }
        XCTAssertFalse(ComposerCard.adds("", to: "가나"))
        XCTAssertFalse(ComposerCard.adds("가나", to: "가나"))
        XCTAssertFalse(ComposerCard.adds("다른 말", to: "가나"))
    }

    func testAnEnterRightAfterAMessageWentDoesNotBringItBackIntoTheDraft() {
        let sent = "내일 일정은 어떻게 되지"
        XCTAssertEqual(ComposerCard.settled(box: sent, shared: sent, draft: ""), "")
        XCTAssertEqual(ComposerCard.settled(box: sent + "요", shared: sent, draft: ""), sent + "요")
        XCTAssertEqual(ComposerCard.settled(box: sent, shared: "내일 일정은 어떻게 되", draft: "내일 일정은 어떻게 되"), sent)
        XCTAssertEqual(ComposerCard.settled(box: "", shared: sent, draft: sent), "")
        XCTAssertEqual(ComposerCard.settled(box: "다른 작업의 말", shared: nil, draft: sent), sent)
    }

    func testAChosenCommandChangesOnlyItsOwnPlaceInTheDraft() {
        let review = ProviderComposerCommand(name: "review", description: "", argumentHint: "")
        func change(_ draft: String) -> (range: NSRange, replacement: String, result: String) {
            let text = ComposerCommands.inserting(review, in: draft), edit = ComposerCard.edit(from: draft, to: text)
            let result = (draft as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            XCTAssertEqual(result, text)
            return (edit.range, edit.replacement, result)
        }
        let draft = change("가나 \u{1F600}\rnext")
        XCTAssertEqual(draft.range, NSRange(location: 0, length: 0))
        XCTAssertEqual(draft.replacement, "/review ")
        XCTAssertEqual(draft.result, "/review 가나 \u{1F600}\rnext")
        XCTAssertEqual(change("/re").result, "/review ")
        XCTAssertEqual(change("/old \u{1F600} args").result, "/review \u{1F600} args")
        XCTAssertEqual(change("").result, "/review ")
        XCTAssertEqual(change("/tmp/file.swift").result, "/review /tmp/file.swift")
        XCTAssertEqual(ComposerCard.edit(from: "same", to: "same").replacement, "")
    }

    func testAPickedFileTakesOnlyItsOwnWordOutOfTheDraft() throws {
        let draft = "첫 줄\n보기 @메모 \u{1F600} 끝", place = (draft as NSString).range(of: "@메모")
        let token = ComposerMentionToken(location: place.location, length: place.length, query: "메모")
        let picked = try XCTUnwrap(ComposerMentions.removing(token, from: draft))
        let edit = ComposerCard.edit(from: draft, to: picked.text)
        XCTAssertEqual((draft as NSString).replacingCharacters(in: edit.range, with: edit.replacement), picked.text)
        XCTAssertEqual(picked.text, "첫 줄\n보기 \u{1F600} 끝")
        XCTAssertEqual(edit.range.length, 4)
        XCTAssertEqual(edit.replacement, "")
    }

    @MainActor
    func testAMessageLeavesTheBoxWithTheMacsLineEndsAndTheSamePlaces() {
        let typed = "가나\r- \u{1F600}\r\r@a", sent = YardletInstructionsSettings.normalizedNewlines(typed)
        XCTAssertEqual(sent, "가나\n- \u{1F600}\n\n@a")
        XCTAssertEqual((sent as NSString).range(of: "@a"), (typed as NSString).range(of: "@a"))
    }

    @MainActor
    func testTypedDraftsAreKeptWhileTheirComposerLives() {
        var kept: [String] = []
        let living = DraftTyping()
        living.keep = { kept.append("living") }
        var gone: DraftTyping? = DraftTyping()
        gone?.keep = { kept.append("gone") }
        gone = nil
        withExtendedLifetime(living) { DraftTyping.keepAll() }
        XCTAssertEqual(kept, ["living"])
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
    func testOnlyAnEmptyDraftAnswersAWaitingRequest() {
        XCTAssertTrue(ComposerKeys.answersRequest(text: "", draft: CodexComposerDraft()))
        XCTAssertTrue(ComposerKeys.answersRequest(text: "", draft: CodexComposerDraft(inputs: [.text("")])))
        XCTAssertFalse(ComposerKeys.answersRequest(text: "a", draft: CodexComposerDraft()))
        let picture = CodexUserInput.localImage(URL(fileURLWithPath: "C:/made-up/picture.png"))
        XCTAssertFalse(ComposerKeys.answersRequest(text: "", draft: CodexComposerDraft(inputs: [picture])))
    }

    func testAKeyStillHeldFromAnAnswerAnswersNothingElse() {
        var carried = CarriedKeyPress()
        XCTAssertFalse(carried.ignores(isHeld: true, answers: true))
        carried.fieldTookKeyboard(whileDown: true)
        XCTAssertTrue(carried.ignores(isHeld: true, answers: true))
        XCTAssertFalse(carried.ignores(isHeld: true, answers: false))
        XCTAssertTrue(carried.ignores(isHeld: true, answers: true))
        XCTAssertFalse(carried.ignores(isHeld: false, answers: true))
        XCTAssertFalse(carried.ignores(isHeld: true, answers: true))
        carried.fieldTookKeyboard(whileDown: false)
        XCTAssertFalse(carried.ignores(isHeld: true, answers: true))
        carried.didAct()
        XCTAssertTrue(carried.ignores(isHeld: true, answers: true))
        XCTAssertFalse(carried.ignores(isHeld: false, answers: true))
        carried.didAct()
        carried.wasReleased()
        XCTAssertFalse(carried.ignores(isHeld: true, answers: true))
    }

    func testASecondQuickEnterDoesNotAnswerWhereTheFirstLed() {
        let start = ContinuousClock.now
        var carried = CarriedKeyPress()
        func ignores(_ after: Int, isHeld: Bool = false, answers: Bool = true) -> Bool {
            carried.ignores(isHeld: isHeld, answers: answers, at: start + .milliseconds(after), within: .milliseconds(500))
        }
        carried.fieldTookKeyboard(whileDown: false, afterEnter: true, at: start)
        XCTAssertTrue(ignores(200))
        XCTAssertTrue(ignores(700, isHeld: true))
        carried.wasReleased()
        XCTAssertFalse(ignores(800))
        carried.fieldTookKeyboard(whileDown: false, afterEnter: true, at: start)
        XCTAssertFalse(ignores(100, answers: false))
        XCTAssertFalse(ignores(200))
        carried.fieldTookKeyboard(whileDown: false, at: start)
        XCTAssertFalse(ignores(100))
    }

    func testACodexCommandThatCannotRunNowIsNotSentAsWords() {
        let offered = CodexComposerCommands.catalog(.init(hasThread: true, isRunning: true)).map(\.name)
        XCTAssertFalse(offered.contains("init"))
        XCTAssertTrue(CodexComposerCommands.neverText.isSuperset(of: ["init", "review-mode", "side", "plan-mode"]))
        XCTAssertFalse(CodexComposerCommands.neverText.contains("compact"), "the agent takes it as words")
        XCTAssertFalse(CodexComposerCommands.neverText.contains("etc"))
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
        let steers = ComposerSendKeys.Choice.current(in: defaults)
        defaults.set(FollowUpMode.queue.rawValue, forKey: FollowUpMode.preferenceKey)
        XCTAssertNotEqual(ComposerSendKeys.Choice.current(in: defaults), steers)
    }
}
