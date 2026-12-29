import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationDesignTaskMessageTests: XCTestCase {
    private let receiverID = UUID()
    private let parentID = UUID()
    private let childID = UUID()
    private let peerID = UUID()

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testTheSenderIsNamedWithItsRelationAndDevice() {
        let receiver = TaskMessageSender.Receiver(id: receiverID, startedFromTaskID: parentID, device: "Studio")
        func sender(_ id: UUID, _ relation: TaskMessage.Relation = .task, peer: TaskMessageSender.Peer? = nil,
                    isBot: Bool = false, canOpen: Bool = true) -> TaskMessageSender {
            TaskMessageSender.resolve(TaskMessage(senderID: id.uuidString, senderName: "Sent name", body: "Hi",
                                                  relation: relation),
                                      receiver: receiver, peer: peer, isBot: isBot, canOpen: canOpen)
        }

        let child = sender(childID, peer: .init(title: "Polish the login copy", harness: .claudeCode,
                                                startedFromTaskID: receiverID))
        XCTAssertEqual(child, TaskMessageSender(name: "Polish the login copy", face: .harness(.claudeCode),
                                                relation: .subtask, device: "Studio", openableTaskID: childID))
        XCTAssertEqual(child.detail, L10n.string("Subtask") + " · Studio")

        XCTAssertEqual(sender(parentID).relation, .parentTask)
        XCTAssertEqual(sender(peerID, .parent).relation, .parentTask)
        let peer = sender(peerID, peer: .init(title: nil, harness: .codex, startedFromTaskID: nil), canOpen: false)
        XCTAssertEqual(peer.relation, .otherTask)
        XCTAssertEqual(peer.name, "Sent name")
        XCTAssertNil(peer.openableTaskID)
        XCTAssertEqual(sender(receiverID).relation, .itself)
        XCTAssertNil(sender(receiverID).openableTaskID)
        XCTAssertEqual(sender(peerID, isBot: true).face, .bot(id: peerID.uuidString))

        let gone = TaskMessageSender.resolve(TaskMessage(senderID: peerID.uuidString, senderName: " ", body: "Hi"),
                                             receiver: .init(), peer: nil, canOpen: false)
        XCTAssertEqual(gone, TaskMessageSender(name: L10n.string("Another task"), face: .task, relation: .otherTask))
        XCTAssertNil(gone.detail)

        let external = TaskMessageSender.resolve(
            TaskMessage(senderID: "external-agent-1", senderName: "Helper", body: "Hi", relation: .external),
            receiver: receiver, peer: nil, canOpen: true)
        XCTAssertEqual(external.face, .externalAgent)
        XCTAssertEqual(external.relation, .externalAgent)
        XCTAssertNil(external.openableTaskID)
    }

    func testShowMoreAppearsOnlyPastThreeLines() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let paragraph = Array(repeating: "The login copy now names the cause and the next step together.", count: 12)
            .joined(separator: " ")
        let cases: [(String, Bool)] = [
            ("Fixed three places.", false),
            ("One\nTwo\nThree", false),
            ("One\nTwo\nThree\n\n", false),
            ("One\nTwo\nThree\nFour", true),
            (paragraph, true)
        ]
        for (text, folds) in cases {
            let host = WindowlessRender.Host(message(text).frame(width: 760, height: 400, alignment: .top),
                                             size: NSSize(width: 760, height: 400), appearance: .light)
            defer { host.close() }
            host.settle(passes: 10)
            let labels = host.accessibilityElements().map(\.label)
            XCTAssertEqual(labels.contains(L10n.string("Show more")), folds, "\(text): \(labels)")
            XCTAssertTrue(labels.contains("Polish the login copy"), "\(labels)")
        }
    }

    func testCopyAndFindReachTheWholeFoldedMessage() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let text = (1...8).map { "Line \($0) of the report." }.joined(separator: "\n") + "\nThe commit is on fix-login."
        let host = WindowlessRender.Host(message(text).frame(width: 760, height: 500, alignment: .top),
                                         size: NSSize(width: 760, height: 500), appearance: .light)
        defer { host.close() }
        host.settle(passes: 10)
        let menu = try contextMenu(in: host, at: NSPoint(x: 120, y: 90))
        let copy = try XCTUnwrap(menu.items.first { $0.title == L10n.string("Copy message") })
        _ = copy.target?.perform(copy.action, with: copy)
        XCTAssertEqual(TranscriptClipboard.pasteboard.string(forType: .string), text)

        let envelope = TaskMessage(senderID: childID.uuidString, senderName: "Polish the login copy", body: text)
            .text(in: .yardlet)
        let entries = [TranscriptEntry(content: .user(text: envelope)),
                       TranscriptEntry(content: .assistant(text: "Thanks.", isStreaming: false))]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .codex, status: .ready, latestTurnIsComplete: true)
        let find = ConversationFindModel()
        find.debounce = .zero
        let timeline = WindowlessRender.Host(
            ConversationTimeline(source: .transcript(entries: entries, harness: .codex, status: .ready,
                                                     latestTurnIsComplete: true),
                                 actions: ConversationActions())
                .environment(\.conversationFind, find)
                .frame(width: 760, height: 600),
            size: NSSize(width: 760, height: 600), appearance: .light)
        defer { timeline.close() }
        timeline.settle(passes: 10)
        XCTAssertTrue(timeline.accessibilityElements().map(\.label).contains(L10n.string("Show more")))
        find.open()
        find.updateSource(.conversation(presentation))
        find.query = "fix-login"
        await find.waitForSearch()
        XCTAssertEqual(find.currentResult?.matches.count, 1)
        await timeline.settle(until: { timeline.accessibilityElements().map(\.label).contains(L10n.string("Show less")) },
                              timeout: 10)
        XCTAssertTrue(timeline.accessibilityElements().map(\.label).contains(L10n.string("Show less")))
    }

    private func contextMenu<Content: View>(in host: WindowlessRender.Host<Content>, at point: NSPoint) throws -> NSMenu {
        let location = host.hosting.convert(point, to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        var target = host.hosting.hitTest(location)
        while let view = target {
            if let menu = view.menu(for: event) { return menu }
            target = view.superview
        }
        return try XCTUnwrap(nil, "No context menu at \(point)")
    }

    private func message(_ text: String) -> some View {
        let taskActions = TaskSuggestionActions(resolution: { _ in nil }, start: { _ in }, dismiss: { _ in },
                                                openTask: { _ in }, canOpenTask: { _ in true })
        let lookup = TaskMessageSenderLookup(
            receiver: .init(id: receiverID),
            peer: { [childID, receiverID] id in
                id == childID ? .init(title: "Polish the login copy", harness: .claudeCode, startedFromTaskID: receiverID)
                    : nil
            })
        return ConversationSentMessage(itemID: "told", text: text, images: [],
                                       sentFromTask: TaskMessage(senderID: childID.uuidString,
                                                                 senderName: "Polish the login copy", body: text))
            .environment(\.taskSuggestionActions, taskActions)
            .environment(\.taskMessageSenders, lookup)
            .padding(24)
            .background(ParityTheme.canvas)
    }
}
