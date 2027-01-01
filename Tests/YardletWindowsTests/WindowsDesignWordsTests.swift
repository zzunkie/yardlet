import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class WindowsDesignWordsTests: XCTestCase {
    func testAThoughtHasOneTitleInTheNewDesignAndTwoBefore() {
        let new = [true, false].map { ConversationLineWording.thoughtTitle(isStreaming: $0, newDesign: true) }
        XCTAssertEqual(new, Array(repeating: L10n.string("conversation.thinking"), count: 2))
        XCTAssertEqual(ConversationLineWording.thoughtTitle(isStreaming: true, newDesign: false), L10n.string("Thinking"))
        XCTAssertEqual(ConversationLineWording.thoughtTitle(isStreaming: false, newDesign: false), L10n.string("Thought process"))
    }

    func testALongMessageFoldsOnlyOnceItIsKnownToBeTaller() {
        let clip = ConversationMessageClip(lineCount: 4)
        XCTAssertFalse(clip.clips(isWhole: true, height: 200, heightAtLineCount: 0))
        XCTAssertFalse(clip.clips(isWhole: true, height: 61, heightAtLineCount: 60))
        XCTAssertTrue(clip.clips(isWhole: true, height: 62, heightAtLineCount: 60))
        XCTAssertTrue(clip.clips(isWhole: false, height: 0, heightAtLineCount: 0))
    }

    func testTheMarkOfAnotherTaskIsShorterAndTheActiveOneStandsOut() {
        func mark(_ kind: ConversationMark.Kind) -> ConversationMark {
            ConversationMark(id: "m", rowID: "r", kind: kind, text: "Hi")
        }
        XCTAssertEqual([.person, .scheduled, .task].map { ConversationMarkDash.width(of: mark($0), isActive: false) }, [12, 12, 7])
        XCTAssertEqual([.person, .scheduled, .task].map { ConversationMarkDash.width(of: mark($0), isActive: true) }, [18, 18, 18])
        XCTAssertEqual([false, true].map { ConversationMarkDash.thickness(isActive: $0) }, [2, 3])
    }

    func testEveryOtherModeOfAPlanIsOfferedByItsName() throws {
        let modes = try XCTUnwrap(ConversationPlanProceed.offered(by: .claudeCode)).modes
        for mode in modes {
            XCTAssertEqual(mode.proceedTitle, L10n.format("Proceed with “%@”", mode.name))
            XCTAssertTrue(mode.proceedTitle.contains(mode.name), mode.proceedTitle)
        }
        XCTAssertEqual(Set(modes.map(\.proceedTitle)).count, modes.count)
    }

    func testTheHintSaysWhatSendingDoesToTheWaitingRequest() {
        let hints: [ApprovalWaitSend: String] = [
            .declinesAndSteers: "Sending denies the waiting request and adds this message to the turn",
            .declinesAndDeliversNextStep: "Sending denies the waiting request and gives this message at the next step",
            .declinesAndStopsTurn: "Sending denies the waiting request, stops this turn and starts a new one with this message",
            .mustAnswerFirst: "This message doesn’t answer the waiting request. Answer it above.",
        ]
        for (wait, key) in hints { XCTAssertEqual(wait.hint, L10n.string(key)) }
        XCTAssertEqual(Set(hints.keys.map(\.hint)).count, 4)
    }

    func testAFolderIsShownAsItsOwnSystemWritesIt() {
        func shown(_ path: String, _ rules: PathRules) -> String {
            RequestLocation.abbreviated(path, home: "/Users/dana", rules: rules)
        }
        XCTAssertEqual(shown("/Users/dana", .posix), "~")
        XCTAssertEqual(shown("/Users/dana/shop", .posix), "~/shop")
        XCTAssertEqual(shown("/Users/danas/shop", .posix), "/Users/danas/shop")
        XCTAssertEqual(shown("C:/Users/dana/shop", .windows), "C:\\Users\\dana\\shop")
        XCTAssertEqual(shown("/C:/work/shop", .windows), "C:\\work\\shop")
        XCTAssertEqual(shown("/home/dana/shop", .windows), "/home/dana/shop")
    }

    func testARewoundFilesNameStandsApartFromItsFolder() {
        for path in ["src/app/main.swift", "src\\app\\main.swift"] {
            let parts = FileRewindReview.nameAndFolder(path)
            XCTAssertEqual(parts.name, "main.swift")
            XCTAssertEqual(parts.folder, String(path.dropLast("/main.swift".count)))
        }
        for path in ["main.swift", "/main.swift"] {
            let parts = FileRewindReview.nameAndFolder(path)
            XCTAssertEqual(parts.name, path)
            XCTAssertNil(parts.folder)
        }
    }

    func testAFileThatIsNotTickedSaysWhyInsteadOfWhatWouldHappen() {
        func note(_ action: RewindFileAction, _ reason: RewindUnselectedReason? = nil) -> String {
            FileRewindReview.File(path: "a.txt", action: action, isSelectedByDefault: reason == nil, unselectedReason: reason).note
        }
        XCTAssertEqual(note(.restore), L10n.string("Modified"))
        XCTAssertEqual(note(.remove), L10n.string("Will be deleted"))
        XCTAssertEqual(note(.recreate), L10n.string("Will come back"))
        for action in [RewindFileAction.restore, .remove, .recreate] {
            XCTAssertEqual(note(action, .changedAfterward), L10n.string("Changed after this turn"))
            XCTAssertEqual(note(action, .anotherTaskRanAlongside), L10n.string("Another task worked here too"))
        }
    }

    func testAFileThatStaysSaysWhy() {
        let reasons: [RewindSkipReason] = [.symbolicLink, .outsideWorkspace, .tooLargeFile, .notAFile, .unreadable, .outOfReach,
                                           .harnessUnsupported]
        XCTAssertEqual(Set(reasons.map(\.words)).count, reasons.count)
        XCTAssertEqual(RewindSkipReason.tooLargeNewFile.words, RewindSkipReason.tooLargeFile.words)
        XCTAssertEqual(RewindSkipReason.outsideWorkspace.words, L10n.string("Outside the task folder"))
    }
}
