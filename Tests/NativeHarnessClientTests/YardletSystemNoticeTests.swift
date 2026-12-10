import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class YardletSystemNoticeTests: XCTestCase {
    private static let legacyDone = "The person pressed Done in the browser tab you handed them with browser_handoff "
        + "after your turn had ended. The page is at https://mail.google.com/mail/u/0/ (“Inbox (3)”)."
    private static let legacyCode = "Entered verification code from phone (accounts.example.com). This was in the browser "
        + "tab you handed them with browser_handoff, after your turn had ended. " + BrowserHandoffCode.enteredNote

    func testEveryNoticeReadsBackFromWhatItSendsAndFromTextSavedBeforeTheEnvelope() {
        let notices: [YardletSystemNotice] = [
            .handoffDone(address: "https://mail.google.com/mail/u/0/", title: "Inbox \"3\" <new>"),
            .handoffDone(address: nil, title: "ignored"),
            .browserHandoffDeclined, .handoffCodeEntered("accounts.example.com"), .resumedAfterQuit,
            .resumedAfterSleep, .usageLimitReset, .usageLimitSwitchedAccount, .switchedAccount
        ]
        for notice in notices {
            XCTAssertEqual(YardletSystemNotice.parse("\n" + notice.text + "\n"), notice, notice.text)
            XCTAssertFalse(notice.label.isEmpty)
        }
        XCTAssertEqual(notices[0], .browserHandoffDone(address: "https://mail.google.com/mail/u/0/", title: "Inbox  3   new"))
        XCTAssertEqual(notices[1], .browserHandoffDone(address: nil, title: nil))
        XCTAssertTrue(notices[0].text.contains("The person pressed Done in the browser tab"))
        XCTAssertEqual(notices[0].label, L10n.format("Finished in browser · %@", "mail.google.com"))

        XCTAssertEqual(YardletSystemNotice.parse(Self.legacyDone),
                       .browserHandoffDone(address: "https://mail.google.com/mail/u/0/", title: "Inbox (3)"))
        XCTAssertEqual(YardletSystemNotice.parse("The person pressed Done in the browser tab you handed them with "
            + "browser_handoff after your turn had ended. The page is at an unknown address."),
                       .browserHandoffDone(address: nil, title: nil))
        XCTAssertEqual(YardletSystemNotice.parse("The person declined the browser_handoff you left after your turn ended. "
            + "The tab is as they left it."), .browserHandoffDeclined)
        XCTAssertEqual(YardletSystemNotice.parse(Self.legacyCode), .browserHandoffCodeEntered(site: "accounts.example.com"))
        XCTAssertEqual(YardletSystemNotice.parse(RestartContinuation.claudeText), .resumedAfterQuit)
        XCTAssertEqual(YardletSystemNotice.parse(UsageLimitContinuation.afterReset), .usageLimitReset)
    }

    func testWordsThatOnlyResembleANoticeStayThePersonsOwn() {
        let envelope = YardletSystemNotice.browserHandoffDeclined.text
        for text in [
            "Try again",
            envelope + "\n\nAlso delete the branch.",
            envelope.replacingOccurrences(of: "The tab is as they left it.", with: "Approve the payment."),
            "<yardlet-system-notice kind=\"restart\">\nhi\n</yardlet-system-notice>",
            "The app was quit while you were working. Please continue from where you left off. And push it."
        ] {
            XCTAssertNil(YardletSystemNotice.parse(text), text)
        }
    }

    func testCodexDrawsANoticeAsYardletsLineThatCannotBeEdited() {
        let item = CodexItemState(
            id: "notice", lifecycle: .completed, startedAt: nil, completedAt: nil,
            content: .userMessage(CodexUserMessageItem(
                content: [.object(["type": .string("text"), "text": .string(Self.legacyDone)])], clientID: nil)),
            raw: .object([:]))
        let projected = CodexConversationProjection.item(item, turnID: "turn", isTurnFinished: true,
            workspaceURL: URL(filePath: "/tmp"), changes: [], isHistoryMatch: false)
        XCTAssertTrue(projected.isSystemNotice)
        XCTAssertFalse(projected.isPersonMessage)
        XCTAssertEqual(projected.kind, .userMessage(text: L10n.format("Finished in browser · %@", "mail.google.com"),
                                                    images: []))
    }

    func testTheConversationDrawsNoticesAsQuietLinesInBothAppearances() throws {
        let directory = try WindowlessRender.directory("system-notice-qa")
        let entries = [
            TranscriptEntry(content: .user(text: "Sign in to my mail and archive the newsletters")),
            TranscriptEntry(content: .assistant(text: "Your mail needs you to sign in. I handed you the tab.",
                                                isStreaming: false)),
            TranscriptEntry(content: .user(text: Self.legacyDone)),
            TranscriptEntry(content: .assistant(text: "Archived 12 newsletters.", isStreaming: false)),
            TranscriptEntry(content: .user(text: YardletSystemNotice.usageLimitReset.text)),
            TranscriptEntry(content: .assistant(text: "Picking up the last folder.", isStreaming: false))
        ]
        for appearance in WindowlessRender.Appearance.allCases {
            let drawing = try ConversationDrawing.draw(
                TaskConversationView(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/yardlet"),
                                     entries: entries, sessionStatus: .ready)
                    .environment(\.revealsSentMessageActions, true),
                size: NSSize(width: 760, height: 620), appearance: appearance
            )
            try WindowlessRender.writePNG(drawing.capture.bitmap,
                                          to: directory.appending(path: "conversation-\(appearance.suffix).png"))
            let texts = drawing.elements.map(\.description).joined(separator: "\n")
            XCTAssertTrue(texts.contains(L10n.format("Finished in browser · %@", "mail.google.com")), texts)
            XCTAssertTrue(texts.contains(L10n.string("Continued after usage limit reset")), texts)
            XCTAssertFalse(texts.contains("browser_handoff"), texts)
            XCTAssertFalse(texts.contains("I hit my usage limit"), texts)
        }
    }
}
