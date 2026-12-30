import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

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
        XCTAssertEqual(sender(peerID, isBot: true).face, .bot(id: peerID.uuidString, look: nil))
        let look = BotFaceSource.creature(BotCreatureLook(style: .print, creature: .frog, tint: .sea))
        let lookup = TaskMessageSenderLookup(receiver: { .init() }, peer: { _ in nil },
                                             isBot: { [peerID] in $0 == peerID.uuidString }, botLook: { _ in look })
        let message = TaskMessage(senderID: peerID.uuidString, senderName: "Day", body: "Hi")
        XCTAssertEqual(lookup.sender(of: message, canOpen: false).face, .bot(id: peerID.uuidString, look: look))
        let task = TaskMessage(senderID: receiverID.uuidString, senderName: "Task", body: "Hi")
        XCTAssertEqual(lookup.sender(of: task, canOpen: false).face, .task, "A task is never drawn as a bot")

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

        let find = ConversationFindModel()
        find.debounce = .zero
        let (timeline, presentation) = conversation(text, find: find)
        defer { timeline.close() }
        timeline.settle(passes: 10)
        XCTAssertTrue(words(in: timeline).contains(L10n.string("Show more")))
        find.open()
        find.updateSource(.conversation(presentation))
        find.query = "fix-login"
        await find.waitForSearch()
        XCTAssertEqual(find.currentResult?.matches.count, 1)
        await timeline.settle(until: { self.words(in: timeline).contains(L10n.string("Show less")) }, timeout: 10)

        XCTAssertTrue(press(L10n.string("Show less"), in: timeline))
        timeline.settle(passes: 6)
        XCTAssertTrue(words(in: timeline).contains(L10n.string("Show more")))
        find.next()
        await timeline.settle(until: { self.words(in: timeline).contains(L10n.string("Show less")) }, timeout: 10)
    }

    func testFindOpensAWrappedParagraphThatIsDrawnAfterTheMatchWasChosen() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let text = Array(repeating: "The login copy now names the cause and the next step together.", count: 14)
            .joined(separator: " ") + " The commit is on fix-login."
        XCTAssertFalse(text.contains("\n"))
        let find = ConversationFindModel()
        find.debounce = .zero
        let (timeline, presentation) = conversation(text, find: find)
        defer { timeline.close() }
        find.open()
        find.updateSource(.conversation(presentation))
        find.query = "fix-login"
        await find.waitForSearch()
        XCTAssertEqual(find.currentResult?.matches.count, 1)
        timeline.settle(passes: 12)
        await timeline.settle(until: { self.words(in: timeline).contains(L10n.string("Show less")) }, timeout: 10)
    }

    func testALongTaskNameLeavesItsRelationInView() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let name = Array(repeating: "Polish the login copy", count: 8).joined(separator: " and ")
        for (device, width) in [("Mac Studio", CGFloat(440)), ("The 16-inch MacBook Pro on the office desk", 360)] {
            let lookup = TaskMessageSenderLookup(
                receiver: { [receiverID] in .init(id: receiverID, device: device) },
                peer: { [receiverID] _ in .init(title: name, harness: .claudeCode, startedFromTaskID: receiverID) })
            let host = WindowlessRender.Host(message("Done.", lookup: lookup).frame(width: width, height: 300, alignment: .top),
                                             size: NSSize(width: width, height: 300), appearance: .light)
            defer { host.close() }
            host.settle(passes: 10)
            let relation = L10n.string("Subtask") + " · " + device
            XCTAssertGreaterThan(try XCTUnwrap(self.width(of: relation, in: host)), 80, device)
            XCTAssertGreaterThan(try XCTUnwrap(self.width(of: name, in: host)), 80, device)
        }
    }

    func testAPanelShowsItsOwnConversationsSendersNotTheTasks() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let lookup = TaskMessageSenderLookup(receiver: { [childID] in .init(id: childID) }, peer: { _ in nil })
        for placement in [ConversationPlacement.task, .panel] {
            let (host, _) = conversation("Look at the login copy.", placement: placement, lookup: lookup)
            defer { host.close() }
            host.settle(passes: 10)
            XCTAssertEqual(words(in: host).contains(L10n.string("Scheduled task")), placement == .task, "\(placement)")
        }
    }

    func testAnArchivedSubtaskKeepsItsLogoAndRelation() async throws {
        let parent = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/told"),
                                   runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Fix the login delay")
        let child = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/told"),
                                  runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Polish the login copy",
                                  parentTaskID: parent.id)
        let store = SessionStore(repository: InMemorySessionRepository(sessions: [parent, child], archived: [child.id]))
        try await store.restore(readsArchive: false)
        XCTAssertNil(store.archivedSessions)
        let model = AppModel(store: store, runtimeSelections: RuntimeSelectionStore(),
                             preferences: try XCTUnwrap(UserDefaults(suiteName: "told-\(UUID().uuidString)")),
                             restoresIndexOnLaunch: false)
        let report = TaskMessage(senderID: child.id.uuidString, senderName: "Old name", body: "Done.")
        XCTAssertEqual(model.taskMessageSenders(for: parent).sender(of: report, canOpen: false),
                       TaskMessageSender(name: "Polish the login copy", face: .harness(.claudeCode), relation: .subtask))

        let host = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                   clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let lookup = host.taskMessageSenders(in: RemoteConversationModel(taskID: parent.id.uuidString, harness: .codex,
                                                                         hostName: "Host"))
        XCTAssertEqual(lookup.sender(of: report, canOpen: false).relation, TaskMessageSender.Relation.otherTask)
        host.archivedTasks = [ArchivedSessionRecord(session: child, archivedAt: nil, isProviderArchived: false)]
        XCTAssertEqual(lookup.sender(of: report, canOpen: false),
                       TaskMessageSender(name: "Polish the login copy", face: .harness(.claudeCode), relation: .subtask,
                                         device: host.name))
    }

    private func conversation(_ text: String, find: ConversationFindModel? = nil, placement: ConversationPlacement = .task,
                              lookup: TaskMessageSenderLookup? = nil)
        -> (WindowlessRender.Host<some View>, ConversationPresentation) {
        let envelope = TaskMessage(senderID: childID.uuidString, senderName: "Polish the login copy", body: text)
            .text(in: .yardlet)
        let entries = [TranscriptEntry(content: .user(text: envelope)),
                       TranscriptEntry(content: .assistant(text: "Thanks.", isStreaming: false))]
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .codex, status: .ready, latestTurnIsComplete: true)
        let host = WindowlessRender.Host(
            ConversationTimeline(source: .transcript(entries: entries, harness: .codex, status: .ready,
                                                     latestTurnIsComplete: true),
                                 placement: placement, actions: ConversationActions())
                .environment(\.conversationFind, find)
                .environment(\.taskMessageSenders, lookup ?? self.lookup)
                .frame(width: 760, height: 600),
            size: NSSize(width: 760, height: 600), appearance: .light)
        return (host, presentation)
    }

    private func words<Content: View>(in host: WindowlessRender.Host<Content>) -> [String] {
        host.accessibilityElements().flatMap { [$0.label, $0.value] }
    }

    private func element<Content: View>(_ words: String, in host: WindowlessRender.Host<Content>) -> AnyObject? {
        func visit(_ node: AnyObject) -> AnyObject? {
            for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                if (child.accessibilityLabel?() ?? nil) == words || (((child.accessibilityValue?() as Any??) ?? nil) as? String) == words {
                    return child
                }
                if let found = visit(child) { return found }
            }
            return nil
        }
        host.hosting.layoutSubtreeIfNeeded()
        return visit(host.hosting)
    }

    private func press<Content: View>(_ label: String, in host: WindowlessRender.Host<Content>) -> Bool {
        WindowlessRender.withAccessibilityTree { element(label, in: host)?.accessibilityPerformPress?() ?? false }
    }

    private func width<Content: View>(of words: String, in host: WindowlessRender.Host<Content>) -> CGFloat? {
        WindowlessRender.withAccessibilityTree { element(words, in: host)?.accessibilityFrame?().width }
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

    private var lookup: TaskMessageSenderLookup {
        TaskMessageSenderLookup(
            receiver: { [receiverID] in .init(id: receiverID) },
            peer: { [childID, receiverID] id in
                id == childID ? .init(title: "Polish the login copy", harness: .claudeCode, startedFromTaskID: receiverID)
                    : nil
            })
    }

    private func message(_ text: String, lookup: TaskMessageSenderLookup? = nil) -> some View {
        let taskActions = TaskSuggestionActions(resolution: { _ in nil }, start: { _ in }, dismiss: { _ in },
                                                openTask: { _ in }, canOpenTask: { _ in true })
        return ConversationSentMessage(itemID: "told", text: text, images: [],
                                       sentFromTask: TaskMessage(senderID: childID.uuidString,
                                                                 senderName: "Polish the login copy", body: text))
            .environment(\.taskSuggestionActions, taskActions)
            .environment(\.taskMessageSenders, lookup ?? self.lookup)
            .padding(24)
            .background(ParityTheme.canvas)
    }
}
