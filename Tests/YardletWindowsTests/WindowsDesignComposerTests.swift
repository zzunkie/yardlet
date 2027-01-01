import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignComposerTests: XCTestCase {
    private let today = ComposerLook(isDesign: false)
    private let design = ComposerLook(isDesign: true)

    private func selector(_ id: String, _ name: String) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(id: id, name: id, description: nil, category: id, currentValue: "chosen",
                                   choices: [.init(value: "chosen", name: name, description: nil)])
    }

    func testTodaysComposerKeepsItsNumbers() {
        XCTAssertEqual([today.radius, today.controlRadius, today.sendRadius], [14, 6, 6])
        XCTAssertEqual([today.stopSide, today.stopGlyph, today.stopMargin], [28, 11, 0])
        XCTAssertEqual(today.trayTuck, 22)
        let plain = ComposerControlLook(height: 24, side: 7, radius: 6, gap: 5, chevron: 8, detailMark: "· ")
        XCTAssertEqual(ComposerControlLook.plain(today), plain)
        XCTAssertEqual(ComposerControlLook.model(today), plain)
        XCTAssertEqual(ComposerControlLook.place(today), plain)
    }

    func testTheDesignsComposerHasItsNumbers() {
        XCTAssertEqual([design.radius, design.controlRadius, design.sendRadius], [24, 7, 14])
        XCTAssertEqual([design.stopSide, design.stopGlyph], [30, 10.5])
        XCTAssertEqual(ComposerControlLook.model(design),
                       ComposerControlLook(height: 28, side: 9, radius: 14, gap: 6, chevron: 8.5, detailMark: ""))
        XCTAssertEqual(ComposerControlLook.plain(design).height, 24)
        XCTAssertEqual(ComposerControlLook.place(design),
                       ComposerControlLook(height: 24, side: 7, radius: 7, gap: 5, chevron: 8, detailMark: ""))
        XCTAssertTrue(ComposerControlLook.model(design).isCapsule)
        XCTAssertFalse(ComposerControlLook.plain(design).isCapsule)
    }

    func testTheStopButtonTakesNoMoreRoomThanTheSendButton() {
        for look in [today, design] { XCTAssertEqual(look.stopSide + 2 * look.stopMargin, 28) }
    }

    func testATrayReachesBehindTheRoundCorner() {
        for look in [today, design] {
            let depth = ComposerLook.cornerDepth(radius: look.radius, at: ComposerLook.trayInset)
            XCTAssertGreaterThanOrEqual(look.trayTuck, ComposerLook.spaceAbove + depth)
        }
        XCTAssertEqual(ComposerLook.cornerDepth(radius: 24, at: 24), 0)
        XCTAssertEqual(ComposerLook.cornerDepth(radius: 24, at: 0), 24)
    }

    func testTheFocusedEdgeIsStrongerThanTheRestingOne() {
        XCTAssertEqual(ComposerLook.focusOpacity(over: 0), 0.22, accuracy: 0.001)
        XCTAssertEqual(ComposerLook.focusOpacity(over: 0.13), 0.3214, accuracy: 0.001)
    }

    func testTheModelChipSaysTheModelAndTheEffort() {
        let menu = ComposerModelMenu(model: selector("model", "Large"), effort: selector("effort", "High"))
        for isDesign in [false, true] {
            let words = ComposerModelWords(menu, isDesign: isDesign, isNewTask: false)
            XCTAssertEqual([words.title, words.detail, words.value], ["Large", "High", "Large, High"])
        }
    }

    func testAModelThatIsNotKnownIsNotReplacedByTheEffort() {
        let menu = ComposerModelMenu(effort: selector("effort", "High"))
        XCTAssertEqual(ComposerModelWords(menu, isDesign: false, isNewTask: true).title, "High")
        let words = ComposerModelWords(menu, isDesign: true, isNewTask: true)
        XCTAssertEqual([words.title, words.detail], [L10n.string("Default model"), "High"])
        XCTAssertEqual(ComposerModelWords(menu, isDesign: true, isNewTask: false).title, L10n.string("Model"))
        XCTAssertEqual(ComposerModelWords(ComposerModelMenu(), isDesign: true, isNewTask: true).value, L10n.string("Default model"))
    }

    func testTheWaitHintIsShownOnlyForAMessageToARunningTurn() {
        let waits: [ApprovalWaitSend] = [.declinesAndSteers, .declinesAndDeliversNextStep, .declinesAndStopsTurn, .mustAnswerFirst]
        for wait in waits {
            let shown = ComposerWaitWords(wait, isRunning: true, isShellMode: false, hasMessage: true)
            XCTAssertEqual(shown?.words, wait.hint)
            XCTAssertEqual(shown?.mustAnswerFirst, wait == .mustAnswerFirst)
            XCTAssertNil(ComposerWaitWords(wait, isRunning: true, isShellMode: false, hasMessage: false))
            XCTAssertNil(ComposerWaitWords(wait, isRunning: true, isShellMode: true, hasMessage: true))
            XCTAssertNil(ComposerWaitWords(wait, isRunning: false, isShellMode: false, hasMessage: true))
        }
        XCTAssertNil(ComposerWaitWords(nil, isRunning: true, isShellMode: false, hasMessage: true))
    }

    func testOnlyAPictureASoundOrAPDFSentAsAFileIsMarkedAsAPath() {
        func mention(_ path: String) -> CodexUserInput {
            .mention(name: "file", path: URL(fileURLWithPath: path))
        }
        for name in ["plan.PDF", "photo.png", "voice.m4a"] { XCTAssertTrue(mention("/shop/" + name).goesAsPath, name) }
        for name in ["main.swift", "notes"] { XCTAssertFalse(mention("/shop/" + name).goesAsPath, name) }
        XCTAssertFalse(CodexUserInput.localImage(URL(fileURLWithPath: "/shop/photo.png"), detail: .auto).goesAsPath)
        XCTAssertFalse(CodexUserInput.text("plan.pdf").goesAsPath)
    }
}
