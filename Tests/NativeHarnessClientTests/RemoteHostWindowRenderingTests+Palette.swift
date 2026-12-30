import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

extension RemoteHostWindowRenderingTests {
    func testCommandPaletteListsTheHostsTasksAndCommands() async throws {
        let folder = URL(filePath: "/tmp/remote-palette-render")
        let shown = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                  title: "Migrate the session index")
        let other = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                  title: "Review the release notes", previousTitles: ["Draft the changelog"])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemotePaletteRender")))
        let host = AppModel(store: SessionStore(sessions: [shown, other], repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        _ = host.projects.ensureProject(forRoot: folder)
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host))
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
            name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let hosts = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        let paired = try await hosts.pair(link: link.absoluteString)
        defer { hosts.close(paired.id) }
        let model = try XCTUnwrap(hosts.model(for: paired.id))
        try await waitUntil { model.hasSnapshot && model.taskActions && model.sidebar.sessions.count == 2 }
        model.select(.task(shown.id.uuidString))

        var commands = YardletTaskCommandSet()
        commands.shownTaskID = shown.id
        commands.newTask = {}
        commands.stop = {}
        commands.panels = .init()
        commands.showArchivedTasks = {}
        let palette = RemoteCommandPalette(model: model, commands: commands, showsRail: true)
        XCTAssertEqual(palette.tasks.map(\.title), ["Review the release notes"])
        let titles = palette.items.map(\.title)
        for title in ["New task", "Hide session rail", "Show side panel", "Archived tasks", "Stop", "Mark task as read"] {
            XCTAssertTrue(titles.contains(L10n.string(title)), "\(title) in \(titles)")
        }
        for title in ["Import conversation…", "Harnesses", "Task Resource Usage", "Show in Finder"] {
            XCTAssertFalse(titles.contains(L10n.string(title)), "\(title) in \(titles)")
        }
        XCTAssertEqual(palette.taskSearch("changelog").map(\.title), ["Review the release notes"])
        XCTAssertEqual(palette.taskSearch("codex").map(\.title), ["Review the release notes"])
        XCTAssertEqual(Set(palette.taskSearch("remote-palette").map(\.title)),
                       ["Migrate the session index", "Review the release notes"])
        try await render("remote-palette", size: NSSize(width: 640, height: 560), titled: false) {
            CommandPaletteView(items: palette.items, tasks: palette.tasks, onSelect: { _ in })
                .background(ParityTheme.elevated)
        }
        await host.shutdown()
    }

    func testTheNewDesignHostWindowSearchesWalksBackAndRingsLikeTheLocalOne() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let tasks = ["Ship the sidebar", "Review the release notes"].enumerated().map { index, title in
            RemoteTask(id: UUID().uuidString, title: title, harness: HarnessKind.codex.rawValue, harnessName: "Codex",
                       projectId: nil, attention: .idle, lastActivityAt: Int64(10 - index))
        }
        let bridge = FakeBridge()
        await bridge.setSnapshot(RemoteSnapshot(projects: [], tasks: tasks))
        let stack = try await LoopbackStack(bridge: bridge)
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
            name: "Test Mac", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let hosts = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
            hello: RemoteHandshakeHello(name: "Client Mac", platform: "macos", appVersion: "test"))
        let paired = try await hosts.pair(link: link.absoluteString)
        defer { hosts.close(paired.id) }
        let model = try XCTUnwrap(hosts.model(for: paired.id))
        try await waitUntil { model.hasSnapshot && model.sidebar.sessions.count == 2 }
        let shell = RemoteHostShell()
        let host = WindowlessRender.Host(RemoteHostView(model: model, directory: hosts, shell: shell),
                                         size: NSSize(width: 1100, height: 720), titled: true)
        defer { host.close() }
        host.settle()
        let labels = host.accessibilityElements().map(\.label)
        for label in [L10n.string("Search"), L10n.string("View activity"), L10n.string("Back")] {
            XCTAssertTrue(labels.contains(label), "\(label) in \(labels)")
        }

        model.select(.task(tasks[0].id))
        try await waitUntil { host.settle(); return shell.history.back == [.tasks] }
        model.select(.task(tasks[1].id))
        try await waitUntil { host.settle(); return shell.history.back == [.tasks, .tasks] }
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
        try await waitUntil {
            host.settle()
            return model.selection == .task(tasks[0].id) && shell.history.back == [.tasks] && shell.history.forward == [.tasks]
        }

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Search")))
        try await waitUntil {
            host.settle()
            return host.accessibilityElements().contains { $0.label == L10n.string("Commands") }
        }
    }
}
