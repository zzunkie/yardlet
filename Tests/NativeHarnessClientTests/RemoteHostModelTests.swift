import AppKit
@preconcurrency import SwiftTerm
import SwiftUI
import Foundation
import Network
import Observation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote
@testable import YardletRemoteFixtureSupport

/// A host's window model (`RemoteHostModel`) following the fixture host on loopback: pairing by its link,
/// the task list, a conversation read into the app's conversation model, an approval answered with the
/// host card's own answer, a line's output read when it opens, a long conversation changed in proportion to
/// the change, and what a window showed shown again when it reopens.
@MainActor
final class RemoteHostModelTests: XCTestCase {
    /// The windows that show the host's usage follow its accounts once among them, and the last to close ends that,
    /// also before its first read has run: the read is cancelled and the accounts' watch is not left counted.
    func testFollowingTheHostsSummaryEndsWhereItStarted() {
        let host = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                   clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        host.followHostSummary()
        host.followHostSummary()
        XCTAssertEqual(host.watchingHostAccountsCount, 1)
        let firstRead = host.hostSummaryFollowTask
        host.unfollowHostSummary()
        XCTAssertEqual(host.watchingHostAccountsCount, 1, "Another window still follows")
        XCTAssertFalse(firstRead?.isCancelled ?? true)
        host.unfollowHostSummary()
        XCTAssertEqual(host.watchingHostAccountsCount, 0)
        XCTAssertTrue(firstRead?.isCancelled ?? false, "The read on its way is cancelled")
        XCTAssertNil(host.hostSummaryFollowTask)
        host.unfollowHostSummary()
        XCTAssertEqual(host.watchingHostAccountsCount, 0, "An unfollow without a follow changes nothing")
        // The connection ending cancels the reads as well.
        host.followHostSummary()
        let read = host.hostSummaryFollowTask
        host.stop()
        XCTAssertTrue(read?.isCancelled ?? false)
        host.unfollowHostSummary()
        XCTAssertEqual(host.watchingHostAccountsCount, 0)
    }

    func testRemoteFileCardLinksStayTaskRelative() throws {
        let url = try XCTUnwrap(RemoteConversationFileLink.url("Sources/A file.swift"))
        XCTAssertFalse(url.isFileURL)
        XCTAssertEqual(RemoteConversationFileLink.path(url), "Sources/A file.swift")
        XCTAssertNil(RemoteConversationFileLink.url("../secret"))
        XCTAssertNil(RemoteConversationFileLink.url("/outside/task"))
        XCTAssertNil(RemoteConversationFileLink.path(URL(filePath: "/outside/task")))
    }

    func testFullFileRowsAndMCPBlocksKeepTheirOwnCards() throws {
        let record = ConversationItemSource.transcript(TranscriptEntry(id: UUID(), createdAt: .distantPast, content: .user(text: "")))
        let row = CodexFileChangeCardProjection.Row(id: "Sources/A.swift", change: .null, displayPath: "Sources/A.swift", fileName: "A.swift",
            kind: .update, state: .applied, lineCounts: .init(additions: 1, deletions: 0), preview: .available, fileURL: nil,
            precomputedPreview: .init(lines: [.init(id: 0, kind: .addition, number: 1, text: "let value = 1")], hiddenLineCount: 0, firstChangedLine: 1))
        let entry = ConversationItem(id: "file", kind: .fileChange(.init(rows: [row], handoffs: [])), phase: .completed, source: record)
        let wire = try XCTUnwrap(RemoteConversationProjection.item(entry, turnID: "turn", harness: .codex, workspaceURL: nil, inWork: false, full: .init()))
        let remote = try XCTUnwrap(RemoteTurnProjection.item(wire, details: [:], hostName: "Host"))
        guard case let .fileChange(change) = remote.kind else { return XCTFail("Expected the shared file card") }
        XCTAssertEqual(change.rows.first?.previewLines, row.previewLines)
        XCTAssertEqual(change.rows.first?.lineCounts, row.lineCounts)
        XCTAssertEqual(change.rows.first?.fileURL.flatMap(RemoteConversationFileLink.path), "Sources/A.swift")
        var tool = ConversationTool(kind: .mcp, name: "preview")
        tool.input = "PRIVATE_INPUT_MUST_STAY_ON_HOST"
        tool.output = "Latest tool output"
        tool.mcpResult = CodexMCPResultProjection(result: .array([
            .object(["type": .string("text"), "text": .string("Result body")]),
            .object(["type": .string("resource_link"), "uri": .string("file:///outside/task/secret"), "name": .string("Secret")])
        ]))
        let call = ConversationItem(id: "mcp", kind: .tool(tool), phase: .completed, source: record)
        let projected = try XCTUnwrap(RemoteConversationProjection.item(call, turnID: "turn", harness: .codex, workspaceURL: nil, inWork: false, full: .init()))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(projected), as: UTF8.self).contains("PRIVATE_INPUT_MUST_STAY_ON_HOST"))
        XCTAssertEqual(projected.body?.mcp?.count, 1)
        guard case let .tool(remoteTool)? = RemoteTurnProjection.item(projected, details: [:], hostName: "Host")?.kind else { return XCTFail("Expected MCP tool") }
        XCTAssertEqual(remoteTool.mcpResult?.textBlockCount, 1)
        guard case let .tool(updated)? = RemoteTurnProjection.item(projected,
            details: [projected.id: RemoteItemDetail(output: "An earlier opened detail")], hostName: "Host")?.kind else {
            return XCTFail("Expected updated tool")
        }
        XCTAssertEqual(updated.output, "Latest tool output", "A cached detail must not replace a newer streamed body")
        XCTAssertGreaterThan(RemoteConversationWindow.estimatedBytes(projected), 160)
    }

    /// A tool's file link and picture reach a client only from the task's folder, with their links resolved, and a task
    /// in the home folder has none to give.
    func testAToolsFilesReachAClientOnlyFromTheTasksFolder() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        try FileManager.default.createSymbolicLink(atPath: files.folder + "/away", withDestinationPath: "../outside")
        let urls = [files.folder + "/docs/report.md", files.root + "/outside/secret.txt", files.folder + "/away/secret.txt",
                    files.folder + "/escape.txt", NSHomeDirectory() + "/no-such-file.png"].map { URL(filePath: $0) }
        var tool = ConversationTool(kind: .mcp, name: "preview")
        tool.images = Array(urls.prefix(4)).map(TranscriptImageAttachment.init(url:))
        tool.mcpResult = CodexMCPResultProjection(result: .array(urls.map {
            .object(["type": .string("resource_link"), "uri": .string($0.absoluteString), "name": .string("File")])
        }))
        let record = ConversationItemSource.transcript(TranscriptEntry(id: UUID(), createdAt: .distantPast, content: .user(text: "")))
        let item = ConversationItem(id: "mcp", kind: .tool(tool), phase: .completed, source: record)
        let folder = URL(filePath: files.folder, directoryHint: .isDirectory)
        XCTAssertEqual(RemoteConversationProjection.bodyImages(item, workspaceURL: folder), [urls[0]])
        XCTAssertEqual(RemoteConversationProjection.body(item, full: .init(), workspaceURL: folder)?.mcp?.compactMap(\.uri),
                       [try XCTUnwrap(RemoteConversationFileLink.url("docs/report.md")).absoluteString])

        tool.images = [TranscriptImageAttachment(url: urls[4])]
        let inHome = ConversationItem(id: "home", kind: .tool(tool), phase: .completed, source: record)
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        XCTAssertEqual(RemoteConversationProjection.bodyImages(inHome, workspaceURL: home), [])
        XCTAssertEqual(RemoteConversationProjection.body(inHome, full: .init(), workspaceURL: home)?.mcp?.count, 0)
    }

    func testFullBodiesRoundTripThroughTheSharedCards() throws {
        let record = ConversationItemSource.transcript(TranscriptEntry(id: UUID(), createdAt: .distantPast, content: .user(text: "")))
        let output = String(repeating: "h", count: CodexLiveCommandOutput.headLimit)
            + CodexLiveCommandOutput.truncationLine
            + String(repeating: "t", count: CodexLiveCommandOutput.tailLimit - 6) + "LATEST"
        XCTAssertGreaterThan(output.count, RemoteItemDetail.outputLimit)
        let command = ConversationCommand(command: "swift test", workingDirectory: nil, status: "running", output: output,
                                          exitCode: nil, durationMilliseconds: nil, liveOutputHeadByteCount: CodexLiveCommandOutput.headLimit)
        let entries = [
            ConversationItem(id: "cmd", kind: .command(command), phase: .running, source: record),
            ConversationItem(id: "thought", kind: .reasoning(summary: "Checking", detail: "The full reasoning body", isStreaming: false), phase: .completed, source: record),
            ConversationItem(id: "shell", kind: .shellCommand(.init(command: "pwd", output: "workspace", hasOutput: true), entryID: UUID()), phase: .completed, source: record)
        ]
        for entry in entries {
            let basic = try XCTUnwrap(RemoteConversationProjection.item(entry, turnID: "turn", harness: .codex, workspaceURL: nil, inWork: false))
            XCTAssertNil(basic.body)
            let wire = try XCTUnwrap(RemoteConversationProjection.item(entry, turnID: "turn", harness: .codex, workspaceURL: nil, inWork: false, full: .init()))
            let decoded = try JSONDecoder().decode(RemoteItem.self, from: JSONEncoder().encode(wire))
            let converted = try XCTUnwrap(RemoteTurnProjection.item(decoded, details: [:], hostName: "Host"))
            switch (entry.kind, converted.kind) {
            case let (.command(before), .command(after)):
                XCTAssertEqual(after.output, before.output)
                XCTAssertTrue(after.output?.hasSuffix("LATEST") == true)
                XCTAssertEqual(after.liveOutputHeadByteCount, before.liveOutputHeadByteCount)
                XCTAssertEqual(ConversationLineWording.command(before, phase: .running, harness: .codex),
                               ConversationLineWording.command(after, phase: .running, harness: .codex))
            case let (.reasoning(_, before, _), .reasoning(_, after, _)): XCTAssertEqual(before, after)
            case let (.shellCommand(before, _), .shellCommand(after, _)): XCTAssertEqual(before, after)
            default: XCTFail("The remote card changed kind")
            }
        }
    }

    /// A real host PTY belongs to its normal workspace, yet runs before either panel has a view.
    func testRemoteTerminalUsesTheHostsSessionAndEndsWhenPermissionIsRemoved() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-terminal-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteTerminal")))
        let host = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry { _, _ in FakeHarnessAdapter(kind: .claudeCode) }, restoresIndexOnLaunch: false)
        let created = await host.createSession(harness: .claudeCode, workspaceURL: folder,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Run in terminal")
        let task = try XCTUnwrap(created)
        let bridge = AppModelRemoteBridge(model: host)
        bridge.terminals.launch = .isolatedZsh(in: folder)
        let stack = try await LoopbackStack(bridge: bridge, port: 47876)
        defer { stack.stop() }
        // The client reaches the host through a proxy that can drop the connection.
        let proxy = try CuttableProxy(to: try XCTUnwrap(NWEndpoint.Port(rawValue: stack.port)))
        defer { proxy.stop() }
        try await waitUntil { (proxy.port ?? 0) != 0 }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
            name: "Host", hosts: ["127.0.0.1:\(try XCTUnwrap(proxy.port))"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
            hello: RemoteHandshakeHello(name: "Client", platform: "macos", appVersion: "test"))
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        defer { directory.close(paired.id) }
        try await waitUntil(message: client.waitingForList) { client.hasSnapshot }
        XCTAssertTrue(client.offersTerminals)
        let stream = client.terminals.makeStream(taskID: task.id.uuidString)
        let denied = NativeTerminalSession(workspaceURL: folder, hosting: RemoteTerminalHosting(stream: stream))
        denied.start()
        try await waitUntil { if case .failed = stream.phase { return true }; return false }
        XCTAssertFalse(denied.isRunning)
        denied.end()
        XCTAssertTrue(bridge.terminals.sessions.isEmpty)
        try await stack.server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(client.host.deviceID))
        weak var abandoned: RemoteTerminalStream?
        do {
            let closing = client.terminals.makeStream(taskID: task.id.uuidString)
            abandoned = closing
            closing.start()
            closing.stop()
        }
        XCTAssertNil(abandoned)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            client.requestInOrder(.ping) { _ in continuation.resume() }
        }
        try await waitUntil { bridge.terminals.sessions.isEmpty }
        let pane = RemoteTerminalPane(model: client, taskID: task.id.uuidString, isInSidePanel: true, onClose: {})
        let workspace = pane.workspace
        func newRemote() -> NativeTerminalSession {
            let pane = RemoteTerminalPane(model: client, taskID: task.id.uuidString, isInSidePanel: true, onClose: {})
            return pane.workspace.terminal(in: pane.workspaceURL, launch: .isolatedZsh(in: folder), taskID: nil)
        }
        var remote = newRemote()
        defer { remote.end() }
        func shells() -> String {
            "remote running \(remote.isRunning), host shells \(bridge.terminals.sessions.count), \(client.waitingForList)"
        }
        remote.start()
        remote.resize(columns: 100, rows: 30)
        try await waitUntil(message: shells()) { remote.isRunning && bridge.terminals.sessions.count == 1 }
        let local = try XCTUnwrap(host.taskWorkspaces.loadedState(for: task.id)?.terminals.first)
        XCTAssertTrue(local.isRunning)
        try await waitUntil { Project.isSamePath(remote.workspaceURL, folder) }
        XCTAssertEqual(TerminalTabTitle.defaultTitle(of: remote), TerminalTabTitle.defaultTitle(of: local))
        var clipboardReads = 0, clipboardWrites = 0
        local.clipboard = TerminalClipboard(read: { clipboardReads += 1; return Data("test-only".utf8) },
            write: { _ in clipboardWrites += 1 })
        XCTAssertFalse(local.allowsClipboard)
        try await waitUntil { local.isAtPrompt && remote.bufferText.contains("%") }
        let sent = await remote.runWhenReady("printf 'REMOTE_%s\\n' READY; stty size")
        XCTAssertTrue(sent, "Readiness is checked on the host")
        try await waitUntil { local.bufferText.contains("REMOTE_READY") && remote.bufferText.contains("30 100") }
        XCTAssertTrue(remote.bufferText.contains("REMOTE_READY"))
        let terminalRead = host.readTerminal(.object([:]), caller: SessionToolCaller(
            id: task.id, hostTaskID: task.id, harness: .claudeCode, workspaceURL: folder, roots: [folder],
            projectID: nil, title: "Read terminal", agentDepth: 0, permission: .standard, deadline: .now.advanced(by: .seconds(5))))
        XCTAssertTrue(terminalRead.text.contains("REMOTE_READY"))
        // Creating a tab must mount/start its new renderer, not keep TerminalPane's old @State session.
        func shownSessions(in view: NSView) -> [NativeTerminalSession] {
            let own = (view as? NativeTerminalView)?.session.map { [$0] } ?? []
            return own + view.subviews.flatMap { shownSessions(in: $0) }
        }
        let tabsRender = WindowlessRender.Host(pane.frame(width: 520, height: 400),
            size: NSSize(width: 520, height: 400), appearance: .light)
        tabsRender.settle()
        let second = workspace.openTerminalTab(in: folder, launch: .isolatedZsh(in: folder), taskID: nil)
        try await waitUntil {
            tabsRender.settle(passes: 1)
            return second.isRunning && shownSessions(in: tabsRender.hosting).contains { $0 === second }
        }
        workspace.showTerminalTab(remote)
        try await waitUntil {
            tabsRender.settle(passes: 1)
            return shownSessions(in: tabsRender.hosting).contains { $0 === remote }
        }
        workspace.showTerminalTab(second)
        workspace.splitTerminal(in: folder, launch: .isolatedZsh(in: folder), taskID: nil)
        let split = try XCTUnwrap(workspace.splitTerminal)
        try await waitUntil {
            tabsRender.settle(passes: 1)
            return bridge.terminals.sessions.count == 3 && split.isRunning
        }
        second.end(); split.end()
        workspace.showTerminalTab(remote)
        try await waitUntil {
            tabsRender.settle(passes: 1)
            return bridge.terminals.sessions.count == 1 && shownSessions(in: tabsRender.hosting).contains { $0 === remote }
        }
        XCTAssertEqual(workspace.terminals.count, 1)
        tabsRender.close()
        let output = try WindowlessRender.directory("remote-terminal-qa")
        for appearance in WindowlessRender.Appearance.allCases {
            let view = HStack(spacing: 1) {
                TerminalPane(session: local, tabs: TerminalTabsContext(workspace: host.taskWorkspaces.state(for: task.id),
                    folder: folder, launch: .isolatedZsh(in: folder), taskID: task.id),
                    isInSidePanel: true, onClose: {}).frame(width: 520)
                pane.frame(width: 520)
            }.environment(\.colorScheme, appearance.colorScheme)
            let rendered = WindowlessRender.Host(view, size: NSSize(width: 1041, height: 400), appearance: appearance)
            rendered.settle(passes: 8)
            let localView = local.view { TerminalView(frame: .zero) }
            XCTAssertNil(local.clipboardRead(source: localView))
            local.clipboardCopy(source: localView, content: Data("test-only".utf8))
            XCTAssertEqual(clipboardReads, 0)
            XCTAssertEqual(clipboardWrites, 0)
            let remoteView = remote.view { TerminalView(frame: .zero) }
            remote.onOpenLink = nil
            remote.requestOpenLink(source: remoteView, link: "file:///host-only/workspace/source.swift", params: [:])
            XCTAssertNotNil(remote.actionError, "A host file never falls back to opening a client file")
            var openedLinks: [URL] = []
            remote.onOpenLink = { openedLinks.append($0) }
            remote.requestOpenLink(source: remoteView, link: "http://localhost:3000", params: [:])
            remote.requestOpenLink(source: remoteView, link: "file:///host-only/workspace/source.swift", params: [:])
            XCTAssertEqual(openedLinks.map(\.absoluteString), ["http://localhost:3000", "file:///host-only/workspace/source.swift"])
            remote.requestOpenLink(source: remoteView, link: "custom-run://command", params: [:])
            local.onOpenLink = { openedLinks.append($0) }
            local.requestOpenLink(source: localView, link: "custom-run://command", params: [:])
            XCTAssertEqual(openedLinks.count, 2, "Remote-origin links cannot launch an unrelated app on either Mac")
            let marker = "QUERY_" + appearance.suffix.uppercased()
            // The probe reads the first answer whenever it comes (the host's renderer answers in its own time, on a busy
            // Mac later than a second, and an answer after the probe ended went to the shell as typed keys), then counts
            // what else comes in a second's quiet: a second renderer answering too.
            let query = #"python3 -c 'import os,tty,termios,select; old=termios.tcgetattr(0); tty.setraw(0); os.write(1,b"\x1b[6n"); data=b""; r=b"R"; exec("while r not in data and select.select([0],[],[],15)[0]:\n data+=os.read(0,1024)\nwhile select.select([0],[],[],1)[0]:\n data+=os.read(0,1024)"); termios.tcsetattr(0,termios.TCSANOW,old); print("\#(marker)="+str(data.count(b"R")))'"#
            let queried = await remote.runWhenReady(query)
            XCTAssertTrue(queried)
            try await waitUntil(message: "the remote shows \(remote.bufferText.suffix(160).debugDescription)") {
                remote.bufferText.contains(marker + "=1") || !remote.isRunning
            }
            guard remote.isRunning else {
                XCTFail("Terminal closed: \((remote.hosting as? RemoteTerminalHosting)?.stream.closeReason ?? "unknown")")
                await host.shutdown()
                return
            }
            XCTAssertFalse(remote.bufferText.contains(marker + "=2"), "Only the host answers DSR with both renderers mounted")
            try WindowlessRender.writePNG(TerminalCommandHandoffTests.asShown(rendered, appearance: appearance),
                to: output.appending(path: "terminal-local-remote-\(appearance.suffix).png"))
            rendered.close()
        }
        // One shell has one size (§15.29): the renderer typed in last sets it, and the other reads the output at that
        // size from its top left rather than at its own, so neither screen loses a line when the two panels differ.
        func grid(_ session: NativeTerminalSession) -> TerminalGrid {
            let emulator = session.view { TerminalView(frame: .zero) }.getTerminal()
            return TerminalGrid(columns: emulator.cols, rows: emulator.rows)
        }
        func sharedRender(_ appearance: WindowlessRender.Appearance) -> WindowlessRender.Host<some View> {
            WindowlessRender.Host(HStack(spacing: 1) {
                TerminalPane(session: local, tabs: TerminalTabsContext(workspace: host.taskWorkspaces.state(for: task.id),
                    folder: folder, launch: .isolatedZsh(in: folder), taskID: task.id),
                    isInSidePanel: true, onClose: {}).frame(width: 520)
                pane.frame(width: 880)
            }.environment(\.colorScheme, appearance.colorScheme), size: NSSize(width: 1401, height: 400), appearance: appearance)
        }
        let shared = sharedRender(.light)
        shared.settle(passes: 4)
        local.send(source: local.view { TerminalView(frame: .zero) }, data: Array("echo HOST_SIZED\r".utf8)[...])
        try await waitUntil {
            shared.settle(passes: 1)
            return remote.bufferText.components(separatedBy: "HOST_SIZED").count == 3 && grid(remote) == local.size
        }
        let hostSized = local.size
        XCTAssertEqual(grid(local), hostSized)
        let typed = await remote.runWhenReady("echo REMOTE_SIZED")
        XCTAssertTrue(typed)
        try await waitUntil {
            shared.settle(passes: 1)
            return remote.bufferText.components(separatedBy: "REMOTE_SIZED").count == 3 && grid(remote) == local.size
        }
        XCTAssertNotEqual(local.size, hostSized, "The wider remote panel took the shell")
        XCTAssertEqual(grid(local), local.size)
        for marker in ["HOST_SIZED", "REMOTE_SIZED"] {
            XCTAssertEqual(local.bufferText.components(separatedBy: marker).count, 3, marker)
            XCTAssertEqual(remote.bufferText.components(separatedBy: marker).count, 3, marker)
        }
        try await waitUntil {
            shared.settle(passes: 1)
            return remote.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%")
        }
        try WindowlessRender.writePNG(TerminalCommandHandoffTests.asShown(shared, appearance: .light),
            to: output.appending(path: "terminal-shared-size-light.png"))
        shared.close()
        let sharedDark = sharedRender(.dark)
        sharedDark.settle(passes: 4)
        XCTAssertEqual(grid(remote), local.size, "Laid out again, neither panel takes the shell")
        try WindowlessRender.writePNG(TerminalCommandHandoffTests.asShown(sharedDark, appearance: .dark),
            to: output.appending(path: "terminal-shared-size-dark.png"))
        sharedDark.close()
        // Below the conversation both use only the terminal-tab strip, without the side-panel header.
        let belowPane = RemoteTerminalPane(model: client, taskID: task.id.uuidString, onClose: {})
        for appearance in WindowlessRender.Appearance.allCases {
            let below = WindowlessRender.Host(HStack(spacing: 1) {
                TerminalPane(session: local, tabs: TerminalTabsContext(workspace: host.taskWorkspaces.state(for: task.id),
                    folder: folder, launch: .isolatedZsh(in: folder), taskID: task.id), onClose: {}).frame(width: 520)
                belowPane.frame(width: 520)
            }.environment(\.colorScheme, appearance.colorScheme), size: NSSize(width: 1041, height: 400), appearance: appearance)
            below.settle(passes: 4)
            try WindowlessRender.writePNG(TerminalCommandHandoffTests.asShown(below, appearance: appearance),
                to: output.appending(path: "terminal-below-local-remote-\(appearance.suffix).png"))
            below.close()
        }
        let exitRender = WindowlessRender.Host(HStack(spacing: 1) {
            TerminalPane(session: local, tabs: TerminalTabsContext(workspace: host.taskWorkspaces.state(for: task.id),
                folder: folder, launch: .isolatedZsh(in: folder), taskID: task.id),
                isInSidePanel: true, onClose: {}).frame(width: 520)
            pane.frame(width: 520)
        }.environment(\.colorScheme, .dark), size: NSSize(width: 1041, height: 400), appearance: .dark)
        exitRender.settle(passes: 4)
        remote.send("exit 7\r")
        try await waitUntil { remote.exitCode == 7 && bridge.terminals.sessions.isEmpty }
        XCTAssertNil(remote.terminationSignal)
        XCTAssertFalse(local.hasEnded, "A visible exited host tab keeps its output")
        XCTAssertFalse(remote.hasEnded, "A visible exited client tab keeps its output")
        exitRender.settle(passes: 4)
        try WindowlessRender.writePNG(TerminalCommandHandoffTests.asShown(exitRender, appearance: .dark),
            to: output.appending(path: "terminal-exit-local-remote-dark.png"))
        exitRender.close()
        try await waitUntil { local.hasEnded && remote.hasEnded }
        // Repeated ordinary host-side closes must release server slots even without backpressure. A tab no panel shows
        // ends after its shell exits, in a turn of its own, and until then the workspace still hands it out: each new
        // remote waits for the last to have ended.
        for _ in 0..<5 {
            remote = newRemote(); remote.start()
            try await waitUntil { remote.isRunning || remote.hasEnded }
            XCTAssertTrue(remote.isRunning, "A previous host close must not retain a connection slot")
            let closing = try XCTUnwrap(bridge.terminals.sessions.values.first?.session)
            closing.end()
            remote.send("x")
            try await waitUntil { remote.hasEnded && bridge.terminals.sessions.isEmpty }
            XCTAssertEqual((remote.hosting as? RemoteTerminalHosting)?.stream.closeReason, "closed")
        }
        remote = newRemote(); remote.start()
        try await waitUntil(message: shells()) { remote.isRunning && bridge.terminals.sessions.count == 1 }
        let revokedLocal = try XCTUnwrap(host.taskWorkspaces.loadedState(for: task.id)?.terminals.first)
        try await stack.server.setPermission(.terminal, allowed: false, for: try XCTUnwrap(client.host.deviceID))
        try await waitUntil { remote.hasEnded && revokedLocal.hasEnded && bridge.terminals.sessions.isEmpty }
        XCTAssertTrue(host.taskWorkspaces.loadedState(for: task.id)?.terminals.isEmpty == true)
        // Re-enabling requires an explicit new open.
        try await stack.server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(client.host.deviceID))
        remote = newRemote(); remote.start()
        try await waitUntil(message: shells()) { remote.isRunning && bridge.terminals.sessions.count == 1 }
        XCTAssertTrue(client.offersTerminalReattach)
        let kept = try XCTUnwrap(bridge.terminals.sessions.values.first?.session)
        let sentBefore = await remote.runWhenReady("printf 'BEFORE_%s\\n' DROP")
        XCTAssertTrue(sentBefore)
        try await waitUntil { remote.bufferText.contains("BEFORE_DROP") }
        // A dropped connection leaves the shell running on the host, and the tab attaches to it again: what the shell
        // printed meanwhile reaches the tab only through the repaint, since output with no connection is not queued.
        proxy.cut()
        try await waitUntil { !client.isConnected }
        kept.send("printf 'WHILE_%s\\n' AWAY\r")
        try await waitUntil { kept.bufferText.contains("WHILE_AWAY") }
        XCTAssertTrue(kept.isRunning)
        client.reconnectNow()
        try await waitUntil { client.isConnected && remote.isRunning && remote.bufferText.contains("WHILE_AWAY") }
        XCTAssertEqual(bridge.terminals.sessions.count, 1)
        XCTAssertTrue(bridge.terminals.sessions.values.first?.session === kept, "The same shell, not a new one")
        let sentAfter = await remote.runWhenReady("printf 'AFTER_%s\\n' DROP")
        XCTAssertTrue(sentAfter, "Input reaches the shell again after the attach")
        try await waitUntil { kept.bufferText.contains("AFTER_DROP") && remote.bufferText.contains("AFTER_DROP") }
        // Closing the window keeps its shells for this device's next window, whose first terminal for the task takes them
        // back, one tab each and no more.
        let clientTabs = try XCTUnwrap(client.terminals.workspaces[task.id.uuidString])
        let otherTabs = (0..<2).map { _ in clientTabs.openTerminalTab(in: folder, launch: .isolatedZsh(in: folder), taskID: nil) }
        for tab in otherTabs { tab.start() }
        try await waitUntil { otherTabs.allSatisfy(\.isRunning) && bridge.terminals.sessions.count == 3 }
        directory.close(paired.id)
        try await waitUntil { bridge.terminals.sessions.values.allSatisfy { $0.permit == nil } }
        XCTAssertTrue(kept.isRunning)
        kept.send("printf 'WINDOW_%s\\n' CLOSED\r")
        try await waitUntil { kept.bufferText.contains("WINDOW_CLOSED") }
        let reopened = try XCTUnwrap(directory.model(for: paired.id))
        try await waitUntil { reopened.hasSnapshot }
        let resumedPane = RemoteTerminalPane(model: reopened, taskID: task.id.uuidString, isInSidePanel: true, onClose: {})
        let resumed = resumedPane.workspace.terminal(in: resumedPane.workspaceURL, launch: .isolatedZsh(in: folder), taskID: nil)
        resumed.start()
        try await waitUntil { resumed.isRunning && resumed.bufferText.contains("WINDOW_CLOSED") }
        XCTAssertTrue(resumed.bufferText.contains("AFTER_DROP"))
        try await waitUntil {
            resumedPane.workspace.terminals.count == 3 && resumedPane.workspace.terminals.allSatisfy(\.isRunning)
                && bridge.terminals.sessions.values.allSatisfy { $0.permit != nil }
        }
        XCTAssertEqual(bridge.terminals.sessions.count, 3, "Each kept shell came back once; none was opened anew")
        XCTAssertEqual(resumedPane.workspace.terminals.count, 3)
        XCTAssertTrue(resumedPane.workspace.shownTerminal === resumed)
        // Closing their tabs ends the shells, as before.
        resumedPane.workspace.endTerminal()
        try await waitUntil { bridge.terminals.sessions.isEmpty && kept.hasEnded }
        directory.close(paired.id)
        await host.shutdown()
    }

    /// The client uses the same Files panel over the encrypted loopback: it reads a real host workspace, and saves to it as
    /// the local panel saves, over the bytes it read, only while the device has Write files. Nothing outside the folder
    /// the panel lists, through a link or into what is not a regular file is written. Drawn into `.build/remote-files-qa`,
    /// in the language the run draws in (`-AppleLanguages '(ko)'` for Korean), light and dark, local beside remote:
    /// `list`, `source`, `edited` (Save offered on both) and `not-allowed` (the remote save refused without Write files).
    func testWorkspaceFilesReadRenderAndSaveTheHostsFiles() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appending(path: "remote-files-\(UUID())")
        let root = base.appending(path: "workspace")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: base.appending(path: "outside"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let text = "import Foundation\n\nstruct Greeting {\n    let message = \"Hello from the host\"\n}\n"
        let file = root.appending(path: "Greeting.swift")
        try Data(text.utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path(percentEncoded: false))
        // Beside it, what no save reaches: a file outside, a link to it, a folder linked out and a FIFO.
        let secret = base.appending(path: "outside/secret.txt")
        try Data("secret".utf8).write(to: secret)
        try manager.createSymbolicLink(atPath: root.appending(path: "escape.swift").path(percentEncoded: false),
                                       withDestinationPath: "../outside/secret.txt")
        try manager.createSymbolicLink(atPath: root.appending(path: "away").path(percentEncoded: false),
                                       withDestinationPath: "../outside")
        XCTAssertEqual(mkfifo(root.appending(path: "pipe").path(percentEncoded: false), 0o600), 0)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHostFiles")))
        let host = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry { _, _ in FakeHarnessAdapter(kind: .claudeCode) }, restoresIndexOnLaunch: false)
        _ = host.projects.ensureProject(forRoot: root)
        let created = await host.createSession(harness: .claudeCode, workspaceURL: root,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Read the workspace")
        let session = try XCTUnwrap(created)
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host), port: 47876)
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
            name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let caches = base.appending(path: "caches")
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
            hello: RemoteHandshakeHello(name: "Client", platform: "macos", appVersion: "test"), cacheRoot: caches)
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        defer { directory.close(paired.id) }
        try await waitUntil(message: client.waitingForList) { client.hasSnapshot }
        XCTAssertTrue(client.offersWorkspaceFiles)
        XCTAssertTrue(client.offersWorkspaceFileWrites)
        let deviceID = try XCTUnwrap(client.host.deviceID)
        var remote = client.filesPanel(for: session.id.uuidString)
        let clientWorkspace = URL(filePath: "/remote-host/Workspace")
        let local = WorkspaceFilesState()
        await remote.loadIndex(in: clientWorkspace)
        await local.loadIndex(in: root)
        XCTAssertTrue(Project.isSamePath(try XCTUnwrap(remote.resolvedWorkspace), root))
        XCTAssertEqual(remote.index.paths, local.index.paths)
        XCTAssertEqual(remote.index.paths, ["Greeting.swift"])
        let directoryURL = try WindowlessRender.directory("remote-files-qa")
        let language = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        func render(_ name: String, check: ([WindowlessRender.AccessibilityElement]) -> Void = { _ in }) throws {
            for appearance in WindowlessRender.Appearance.allCases {
                let view = HStack(spacing: 1) {
                    FilesPane(workspaceURL: root, state: local, onClose: {}).frame(width: 520)
                    // As `RemoteFilesPane` gives it: the host's folder once listed, never read on this Mac.
                    FilesPane(workspaceURL: remote.resolvedWorkspace ?? clientWorkspace, state: remote, onClose: {})
                        .frame(width: 520)
                }.environment(\.colorScheme, appearance.colorScheme)
                let rendered = WindowlessRender.Host(view, size: NSSize(width: 1041, height: 520), appearance: appearance)
                defer { rendered.close() }
                rendered.settle(passes: 8)
                check(WindowlessRender.accessibilityElements(in: rendered.hosting))
                try WindowlessRender.writePNG(rendered.capture().bitmap,
                    to: directoryURL.appending(path: "\(name)-local-remote-\(language)-\(appearance.suffix).png"))
            }
        }
        try render("list")
        remote.open(.init(relativePath: "Greeting.swift"), in: clientWorkspace)
        local.open(.init(relativePath: "Greeting.swift"), in: root)
        try await waitUntil { !remote.isLoading && !local.isLoading }
        XCTAssertEqual(remote.document?.text, text)
        XCTAssertEqual(remote.document?.text, local.document?.text)
        XCTAssertEqual(remote.document?.tokens, local.document?.tokens)
        XCTAssertTrue(remote.canEdit)
        XCTAssertEqual(remote.document?.isEditable, true)
        XCTAssertEqual(remote.document?.sourceDigest, local.document?.sourceDigest, "The copy's digest is the host file's")
        try render("source")

        // Without the device's Write files the host refuses, the edit stays and the file is as it was.
        let changed = text.replacingOccurrences(of: "Hello from the host", with: "Hello from the client")
        remote.edit(changed)
        local.edit(changed)
        XCTAssertTrue(remote.isDirty)
        try render("edited") { elements in
            XCTAssertEqual(elements.filter { $0.role == "AXButton" && $0.label == L10n.string("Save") }.count, 2,
                           "Save on both panels: \(elements)")
        }
        await remote.save(in: clientWorkspace)
        XCTAssertEqual(remote.saveError, L10n.format(
            "To change files from here, allow Write files for this device in Settings › Remote › Paired devices on %@.", client.name))
        XCTAssertTrue(remote.isDirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        try render("not-allowed")

        // With it, the file is saved whole in its own place and keeps its permissions.
        try await stack.server.setPermission(.fileWrites, allowed: true, for: deviceID)
        await remote.save(in: clientWorkspace)
        XCTAssertNil(remote.saveError)
        XCTAssertFalse(remote.isDirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), changed)
        let attributes = try manager.attributesOfItem(atPath: file.path(percentEncoded: false))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path(percentEncoded: false)).sorted(),
                       ["Greeting.swift", "away", "escape.swift", "pipe"], "No temporary file is left")

        // A file changed on the host since it was read is not overwritten, and the edit stays.
        try Data("edited on the host\n".utf8).write(to: file)
        remote.edit(changed + "// and again\n")
        await remote.save(in: clientWorkspace)
        XCTAssertEqual(remote.saveError, WorkspaceFileError.changedOnDisk.localizedDescription)
        XCTAssertTrue(remote.isDirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "edited on the host\n")

        // A link in the file's place or on the way to it, and what is not a regular file, are refused and nothing is
        // written (the rest of the boundary: `RemoteBridgeTests`). Each save is a command, of which a device sends ten at
        // once.
        let secretDigest = WorkspaceFileService.digest(Data("secret".utf8))
        for path in ["escape.swift", "away/secret.txt", "pipe"] {
            let answer = await client.response(to: .writeFile(taskID: session.id.uuidString, path: path,
                                                              data: Data("written".utf8), sha256: secretDigest))
            XCTAssertEqual(answer.error?.code, .notAllowed, path)
            XCTAssertNil(answer.error?.reason, path)
            XCTAssertFalse(answer.error?.message.contains("secret") ?? true, path)
        }
        XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), "secret")
        let unknownTask = await client.response(to: .writeFile(taskID: UUID().uuidString, path: "Greeting.swift",
                                                               data: Data(), sha256: secretDigest))
        XCTAssertEqual(unknownTask.error?.code, .notFound)

        // Turning Write files off again refuses the next save at once.
        try await stack.server.setPermission(.fileWrites, allowed: false, for: deviceID)
        remote.discard(in: clientWorkspace)
        try await waitUntil { !remote.isLoading }
        remote.edit("after the permission went\n")
        await remote.save(in: clientWorkspace)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "edited on the host\n")
        XCTAssertEqual(remote.saveError, L10n.format(
            "To change files from here, allow Write files for this device in Settings › Remote › Paired devices on %@.", client.name))

        let outside = await client.response(to: .readFile(taskID: session.id.uuidString, path: "../outside.txt", offset: 0))
        XCTAssertEqual(outside.error?.code, .notFound)
        let project = try XCTUnwrap(client.projects.first { $0.id != "chats" })
        let projectFiles = await client.response(to: .projectWorkspaceFiles(projectID: project.id))
        XCTAssertTrue(projectFiles.ok)
        XCTAssertEqual(projectFiles.filePaths, ["Greeting.swift"])
        let chatFiles = await client.response(to: .projectWorkspaceFiles(projectID: "chats"))
        XCTAssertEqual(chatFiles.error?.code, .notAllowed)
        let unknownProject = await client.response(to: .projectWorkspaceFiles(projectID: UUID().uuidString))
        XCTAssertEqual(unknownProject.error?.code, .notFound)
        let missing = await client.response(to: .workspaceFiles(taskID: UUID().uuidString))
        XCTAssertEqual(missing.error?.code, .notFound)

        // A host without `workspaceFileWrites` (an older Yardlet) is asked nothing: Save says to update it.
        let older = RemoteHostModel(host: RemoteSavedHost(name: "Older", hostKey: Data(repeating: 7, count: 32), direct: []),
            clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        XCTAssertFalse(older.offersWorkspaceFileWrites)
        do {
            _ = try await RemoteWorkspaceFiles(model: older, taskID: session.id.uuidString).save(path: "Greeting.swift",
                text: changed, expectedDigest: secretDigest, encoding: .utf8, in: clientWorkspace)
            XCTFail("An older host saves nothing")
        } catch {
            XCTAssertEqual(error.localizedDescription, L10n.string("Update Yardlet on the host to use this panel."))
        }

        // The edit not saved outlasts the window, in the host's own folder on this Mac and readable only by the person.
        // The window opened again shows it over the host's file, and says so once that file changed, as the local panel
        // does; no other task's panel shows it.
        directory.close(paired.id)
        StateFileWriter.shared.flush()
        let hostFolder = try XCTUnwrap(RemoteHostCache.folder(in: caches, hostID: paired.id))
        let kept = hostFolder.appending(path: "files.json")
        let keptAttributes = try manager.attributesOfItem(atPath: kept.path(percentEncoded: false))
        XCTAssertEqual((keptAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let reopened = try XCTUnwrap(directory.model(for: paired.id))
        try await waitUntil { reopened.hasSnapshot }
        XCTAssertNil(reopened.files.panel(for: UUID().uuidString).drafts)
        remote = reopened.filesPanel(for: session.id.uuidString)
        await remote.loadIndex(in: clientWorkspace)
        remote.restore(in: clientWorkspace)
        try await waitUntil { !remote.isLoading && remote.document != nil }
        XCTAssertEqual(remote.document?.text, "after the permission went\n")
        XCTAssertTrue(remote.isDirty)
        XCTAssertNil(remote.saveError)
        try render("restored")
        try Data("changed on the host again\n".utf8).write(to: file)
        remote.open(.init(relativePath: "Greeting.swift"), in: clientWorkspace, refresh: true)
        try await waitUntil { !remote.isLoading }
        XCTAssertEqual(remote.document?.text, "after the permission went\n")
        XCTAssertEqual(remote.saveError, WorkspaceFileError.changedOnDisk.localizedDescription)
        // Discarded, the edit is kept no more; removing the host removes its folder.
        remote.discard(in: clientWorkspace)
        reopened.files.savePanels()
        StateFileWriter.shared.flush()
        XCTAssertFalse(manager.fileExists(atPath: kept.path(percentEncoded: false)))
        try await waitUntil { !remote.isLoading }
        remote.edit("kept until the host goes\n")
        XCTAssertTrue(remote.isDirty)
        await directory.forget(paired.id)
        RemoteHostCache.disk.sync {}
        XCTAssertFalse(manager.fileExists(atPath: hostFolder.path(percentEncoded: false)))
        await host.shutdown()
    }

    func testAWindowPairsFollowsATaskAndAnswersItsApprovalAsTheHostsCard() async throws {
        let stack = try await LoopbackStack()
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Loopback", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let keys = RemoteMemoryClientKeys()
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: keys,
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        do {
            _ = try await directory.pair(link: "yardlet-remote://pair?v=2")
            XCTFail("A link without a key paired")
        } catch let failure as RemoteHostDirectory.PairingFailure {
            XCTAssertEqual(failure, .notALink)
        }
        let host = try await directory.pair(link: link.absoluteString)
        XCTAssertEqual(directory.hosts.map(\.name), ["Loopback"])
        XCTAssertNotNil(keys.load(hostID: host.id))
        let model = try XCTUnwrap(directory.model(for: host.id))
        try await waitUntil { model.hasSnapshot }
        XCTAssertEqual(model.connection, .connected(.direct("127.0.0.1:\(stack.port)")))
        XCTAssertEqual(model.projects.map(\.kind), [.project, .project, .chats])
        XCTAssertEqual(model.task(RemoteFixtureBridge.ID.child)?.parentTaskId, RemoteFixtureBridge.ID.idle)

        // The waiting task's conversation draws its request with the host card's answers, in its order.
        model.select(.task(RemoteFixtureBridge.ID.approval))
        let conversation = try XCTUnwrap(model.conversations[RemoteFixtureBridge.ID.approval])
        try await waitUntil { conversation.isLoaded }
        let request = try XCTUnwrap(conversation.presentation.turns.last?.requests.first)
        XCTAssertEqual(request.responses.map(\.title),
                       ["Deny", "Always allow in this project (saved to .claude/settings.local.json)", "Allow for session", "Allow"])
        XCTAssertEqual(request.responses.map(\.role), [.destructive, .secondary, .secondary, .primary])
        XCTAssertEqual(request.command, "swift test --filter Migration")
        XCTAssertTrue(conversation.presentation.pendingRequestIDs.contains(request.id))
        guard case let .providerAction(standing)? = request.responses.dropFirst().first?.route else { return XCTFail() }
        XCTAssertEqual(standing.kind, RemoteTurnProjection.Route.standing)

        // "Allow" is the host's own answer: the request moves into the work as allowed and the answer streams.
        model.respond(taskID: RemoteFixtureBridge.ID.approval, requestID: request.id, route: try XCTUnwrap(request.responses.last?.route))
        try await waitUntil {
            let turn = conversation.presentation.turns.last
            return turn?.requests.isEmpty == true && turn?.status == .completed
                && turn?.answers.contains { if case let .answer(text, false) = $0.kind { text.contains("migration tests pass") } else { false } } == true
        }
        let answered = conversation.presentation.turns.last?.work.compactMap { item -> ConversationRequest? in
            if case let .request(request) = item.kind { return request }
            return nil
        }
        XCTAssertEqual(answered?.first?.state, .allowed)

        // A command's line reads its output once opened, a file change's line its diff.
        let lines = conversation.presentation.turns.flatMap(\.work).filter { item in
            if case let .tool(tool) = item.kind { return tool.loadsDetailOnOpen }
            return false
        }
        XCTAssertEqual(lines.count, 2)
        for line in lines { model.loadDetail(RemoteFixtureBridge.ID.approval, itemID: line.id) }
        try await waitUntil {
            let tools = conversation.presentation.turns.flatMap(\.work).compactMap { item -> ConversationTool? in
                guard lines.contains(where: { $0.id == item.id }), case let .tool(tool) = item.kind else { return nil }
                return tool
            }
            return tools.contains { $0.output?.isEmpty == false } && tools.contains { !$0.diffs.isEmpty }
        }

        // Removing the host asks it to forget this Mac, and leaves nothing here.
        let deviceID = try XCTUnwrap(model.host.deviceID)
        await directory.forget(host.id)
        let device = await stack.devices.device(deviceID)
        XCTAssertNil(device)
        XCTAssertTrue(directory.hosts.isEmpty)
        XCTAssertNil(keys.load(hostID: host.id))
    }

    /// A host task's browser in the window's panel (§15.25): the handoff's card shows the handed tab, its pictures come
    /// one after another as the window takes each, and a click, typing, Tab and the trackpad reach the page in the order
    /// made, the trackpad's movements added up. The password field's focus reaches the panel, and the handoff's bar
    /// answers the host. Closing the panel lets the tab go.
    func testAHostTasksBrowserShowsItsTabAndTakesInput() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: RemoteFixtureBridge(speed: 25))
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        // This Mac's clipboard, kept here.
        var clipboard: [String] = []
        directory.copyText = { clipboard.append($0) }
        let paired = try await directory.pair(link: link.absoluteString)
        let model = try XCTUnwrap(directory.model(for: paired.id))
        defer { directory.close(paired.id) }
        try await waitUntil { model.hasSnapshot }
        XCTAssertTrue(model.offersBrowser)
        XCTAssertTrue(model.browser.copiesFromPage)

        model.select(.task(ID.handoff))
        let conversation = try XCTUnwrap(model.conversations[ID.handoff])
        try await waitUntil { conversation.presentation.turns.last?.requests.isEmpty == false }
        let request = try XCTUnwrap(conversation.presentation.turns.last?.requests.first)
        XCTAssertEqual(request.responses.map(\.title), ["Decline", "Show Tab", "I'm done"].map(L10n.string))
        let show = try XCTUnwrap(request.responses.first { $0.title == L10n.string("Show Tab") })
        model.respond(taskID: ID.handoff, requestID: request.id, route: show.route)
        let browser = model.browser
        XCTAssertEqual(browser.taskID, ID.handoff)
        try await waitUntil { browser.frame != nil && browser.isListed }
        XCTAssertEqual(browser.tabID, RemoteFixtureTabs.signInTab)
        XCTAssertEqual(browser.tabs.count, 2)
        XCTAssertEqual(browser.watchedTab?.requestId, request.id, "the tab carries the handoff the bar answers")
        let first = try XCTUnwrap(browser.frame)

        // A frame changes the panel's picture only: the conversation and what shows the panel are not drawn again.
        let redrawn = SignalRecorder()
        withObservationTracking {
            _ = conversation.presentation
            _ = browser.taskID
        } onChange: { redrawn.record(.tasks) }

        // Drawn 320 points wide, the picture's point (100, 72) is the page's (200, 144): the username field.
        let field = try XCTUnwrap(browser.pagePoint(x: 100, y: 72.5, drawnWidth: 320))
        XCTAssertEqual(field.x, 200)
        browser.input(.click(x: field.x, y: field.y))
        browser.input(.text("octo"))
        browser.input(.text("cat"))
        // ⌘C copies the field's text onto this Mac's clipboard, through the host's page.
        browser.copy()
        try await waitUntil { clipboard == ["octocat"] }
        browser.input(.key("Tab"))
        try await waitUntil { browser.watchedTab?.passwordField == true }
        // Each frame follows the one the window took.
        try await waitUntil { (browser.frame?.number ?? 0) > first.number }
        XCTAssertTrue(redrawn.changes.isEmpty, "frames and the list redraw only the browser panel")
        // A movement under a whole pixel sends nothing: the host would refuse a scroll of nothing.
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 0.3)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(browser.refusal)
        for _ in 0..<5 { browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 30) }
        browser.input(.text("hunter2"))
        // The password field copies nothing.
        browser.copy()
        browser.input(.key("Enter"))
        try await waitUntil { browser.watchedTab?.title == "New release · acme/web" }
        XCTAssertNil(browser.refusal)
        XCTAssertEqual(clipboard, ["octocat"])

        // The bar's I'm done answers the handoff on the host.
        model.send(.answerHandoff(taskID: ID.handoff, requestID: request.id, answer: .done))
        try await waitUntil { browser.watchedTab?.requestId == nil }
        try await waitUntil { conversation.presentation.turns.last?.requests.isEmpty == true }

        // The other tab's site asks for the camera and microphone: the panel's bar names the host, and Allow answers
        // there; the bar goes at once and stays down.
        XCTAssertTrue(browser.answersPermissions)
        browser.select(RemoteFixtureTabs.docsTab)
        try await waitUntil { browser.tabID == RemoteFixtureTabs.docsTab && browser.shownPermission != nil }
        let asked = try XCTUnwrap(browser.shownPermission)
        let prompt = BrowserPermissionPrompt(id: asked.prompt, origin: asked.origin, permissions: asked.permissions)
        XCTAssertEqual(BrowserPermissionBar.text(prompt, host: model.name),
                       L10n.format("On %1$@, %2$@ wants to: %3$@", "Mac Studio", "docs.github.com",
                                   [L10n.string("Use your camera"), L10n.string("Use your microphone")].joined(separator: ", ")))
        browser.answerPermission(.allow)
        XCTAssertNil(browser.shownPermission, "the bar goes at once")
        try await waitUntil { browser.watchedTab?.permission == nil }
        XCTAssertNil(browser.refusal)

        browser.hide()
        XCTAssertNil(browser.taskID)
        XCTAssertNil(browser.frame)
    }

    /// Two Yardlets on loopback: the host is the app's own model behind the remote server
    /// (`AppModelRemoteBridge`, on a fake adapter so no provider runs), the client a host window's model.
    /// A message goes through the host's composer, and the request card's answer through the host's card.
    func testTwoYardletsOnLoopbackSendAndAnswerThroughTheHostsOwnPaths() async throws {
        let adapter = FakeHarnessAdapter(kind: .claudeCode)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHostModelTests")))
        let host = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                            registry: HarnessRegistry { _, _ in adapter }, restoresIndexOnLaunch: false)
        let created = await host.createSession(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-desktop-e2e"),
                                               runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Migrate the index")
        let session = try XCTUnwrap(created)
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host))
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        let taskID = session.id.uuidString
        try await waitUntil { client.task(taskID)?.title == "Migrate the index" }
        XCTAssertEqual(client.name, "Mac Studio")

        // Typed in the client's composer: the host sends it as its own composer would.
        client.select(.task(taskID))
        let conversation = try XCTUnwrap(client.conversations[taskID])
        try await waitUntil { conversation.isLoaded }
        let sent = await client.perform(.sendMessage(taskID: taskID, text: "Run the migration tests"))
        XCTAssertTrue(sent)
        try await waitUntil { await adapter.sentPrompts == ["Run the migration tests"] }

        // The host's request reaches the client's card with the host card's answers; the client's answer is the card's.
        let permission = PermissionRequest(id: "bash-1", title: "Bash", detail: "Run the migration tests",
                                           command: "swift test --filter Migration")
        await adapter.emit(.permissionRequested(permission), for: session.id, sequence: 1)
        await adapter.emit(.sessionStatusChanged(.waitingForApproval), for: session.id, sequence: 2)
        try await waitUntil { conversation.presentation.turns.last?.requests.first?.id == "bash-1" }
        try await waitUntil { client.task(taskID)?.indicator == .awaitingApproval }
        let request = try XCTUnwrap(conversation.presentation.turns.last?.requests.first)
        XCTAssertEqual(request.command, "swift test --filter Migration")
        let allow = try XCTUnwrap(request.responses.first { $0.role == .primary })
        client.respond(taskID: taskID, requestID: "bash-1", route: allow.route)
        try await waitUntil { await adapter.permissionDecisions["bash-1"] == .allow }
        try await waitUntil {
            conversation.presentation.turns.last?.requests.isEmpty == true
                && conversation.presentation.turns.last?.work.contains { item in
                    if case let .request(answered) = item.kind { return answered.id == "bash-1" && answered.state == .allowed }
                    return false
                } == true
        }
        XCTAssertTrue(host.transcriptBySessionID[session.id]?.contains { $0.content == .permission(permission, state: .allowed) } == true)
        directory.close(paired.id)
        await host.shutdown()
    }

    /// The disk can be slower than the host: a window closed before its first read of the cache came back still keeps
    /// what it showed.
    func testAWindowClosedBeforeItsCacheIsReadKeepsWhatItShowed() async throws {
        let stack = try await LoopbackStack(bridge: RemoteFixtureBridge(speed: 0.01))
        defer { stack.stop() }
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Loopback", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"),
                                            cacheRoot: root, discovery: FakeDiscovery().discovery)
        let host = try await directory.pair(link: link.absoluteString)
        let disk = DispatchSemaphore(value: 0)
        RemoteHostCache.disk.async { disk.wait() }
        let window = try XCTUnwrap(directory.model(for: host.id))
        try await waitUntil { window.hasSnapshot }
        // Nothing suspends between these: the read can't have reached this actor when the window closes.
        disk.signal()
        directory.close(host.id)
        let list = root.appending(path: host.id, directoryHint: .isDirectory).appending(path: "list.json")
        try await waitUntil { FileManager.default.fileExists(atPath: list.path) }
    }

    /// What a window last showed stays for its next opening (docs/REMOTE_PROTOCOL.md §18): the list and an open
    /// conversation show before the host is reached, the host's own replace them once it is, here found on a
    /// new port by a stand-in for Bonjour, and removing the host removes them.
    func testAReopenedWindowShowsWhatItLastShowedUntilTheHostAnswers() async throws {
        // The fixture's release task stays in its first turn, so the badge counts the same tasks at every step.
        let stack = try await LoopbackStack(bridge: RemoteFixtureBridge(speed: 0.01))
        defer { stack.stop() }
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let finder = FakeDiscovery()
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Loopback", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"),
                                            cacheRoot: root, discovery: finder.discovery)
        var withdrawnTaskIDs: [String] = []
        directory.onWithdrawTaskNotification = { _, taskID in withdrawnTaskIDs.append(taskID) }
        let host = try await directory.pair(link: link.absoluteString)
        let idle = RemoteFixtureBridge.ID.idle
        func prompt(_ conversation: RemoteConversationModel) -> String? {
            conversation.presentation.turns.flatMap(\.prompt).lazy.compactMap { item -> String? in
                if case let .userMessage(text, _) = item.kind { return text }
                return nil
            }.first
        }

        let first = try XCTUnwrap(directory.model(for: host.id))
        XCTAssertEqual(finder.watched, [RemoteIdentity.discoveryID(for: stack.identity.noise.publicKey)])
        try await waitUntil { first.hasSnapshot }
        let approval = RemoteFixtureBridge.ID.approval
        first.select(.task(approval))
        try await waitUntil { first.conversations[approval]?.isLoaded == true }
        first.select(.task(idle))
        let read = try XCTUnwrap(first.conversations[idle])
        try await waitUntil { read.isLoaded }
        XCTAssertEqual(prompt(read), "Find the footer links that 404")
        // Written as the window closes, in a folder only this user can read.
        directory.close(host.id)
        XCTAssertFalse(finder.isWatching)
        let folder = root.appending(path: host.id, directoryHint: .isDirectory)
        let listFile = folder.appending(path: "list.json")
        let pageFile = folder.appending(path: "conversation-\(RemoteEncoding.base64url(Data(idle.utf8))).json")
        try await waitUntil { FileManager.default.fileExists(atPath: listFile.path) }
        func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(listFile), 0o600)
        XCTAssertEqual(try mode(pageFile), 0o600)

        // Marked here, so the test tells what the cache shows from what the host sends.
        var list = try JSONDecoder().decode(RemoteHostCache.List.self, from: Data(contentsOf: listFile))
        XCTAssertEqual(Set(list.conversations), [idle, approval])
        let index = try XCTUnwrap(list.tasks.firstIndex { $0.id == idle })
        list.tasks[index].title = "Fix the footer links (cached)"
        try JSONEncoder().encode(list).write(to: listFile)
        var page = try JSONDecoder().decode(RemoteHostCache.Page.self, from: Data(contentsOf: pageFile))
        let user = try XCTUnwrap(page.items.firstIndex { $0.kind == .user })
        page.items[user].text = "Find the footer links (cached)"
        try JSONEncoder().encode(page).write(to: pageFile)

        // The host can't be reached where it was: the window shows what it last showed, at once, without
        // counting cached tasks toward the Dock badge before connecting.
        stack.listener.stop()
        let second = try XCTUnwrap(directory.model(for: host.id))
        try await waitUntil { second.task(idle)?.title == "Fix the footer links (cached)" }
        XCTAssertFalse(second.hasSnapshot)
        XCTAssertFalse(second.isConnected)
        XCTAssertEqual(second.attentionBadgeCount, 0)
        XCTAssertEqual(directory.attentionBadgeCount, 0)
        second.select(.task(idle))
        let shown = try XCTUnwrap(second.conversations[idle])
        XCTAssertTrue(shown.isLoaded)
        XCTAssertEqual(prompt(shown), "Find the footer links (cached)")
        // A line opened while the host is away reads nothing, and asks again once it is back.
        second.select(.task(approval))
        let cached = try XCTUnwrap(second.conversations[approval])
        let line = try XCTUnwrap(cached.presentation.turns.flatMap(\.work).first { item in
            if case let .tool(tool) = item.kind { return tool.loadsDetailOnOpen }
            return false
        })
        second.loadDetail(approval, itemID: line.id)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(cached.details[line.id], "Nothing kept for a read the host never answered")
        second.select(.task(idle))

        // Found on the network on another port: the host's own list and page replace them, the badge counts
        // the live tasks, and the found address is not saved as one the host named.
        let moved = RemoteSecureListener(server: stack.server, staticKey: stack.identity.noise, port: 0, advertisement: nil,
                                         loopbackOnly: true)
        moved.start()
        defer { moved.stop() }
        let address = "127.0.0.1:\(try await RemoteSecureTests.waitForPort(moved))"
        finder.report([address])
        try await waitUntil { second.hasSnapshot && second.task(idle)?.title == "Fix the footer links" }
        XCTAssertEqual(second.connection, .connected(.direct(address)))
        let connectedBadgeCount = second.attentionBadgeCount
        XCTAssertGreaterThan(connectedBadgeCount, 0)
        XCTAssertEqual(directory.attentionBadgeCount, connectedBadgeCount)
        try await waitUntil { prompt(shown) == "Find the footer links that 404" }
        second.select(.task(approval))
        let live = try XCTUnwrap(second.conversations[approval])
        try await waitUntil { live.presentation.turns.flatMap(\.work).contains { $0.id == line.id } }
        second.loadDetail(approval, itemID: line.id)
        try await waitUntil { live.details[line.id]?.output != nil || live.details[line.id]?.diffs.isEmpty == false }
        XCTAssertFalse(directory.host(host.id)?.direct.contains(address) ?? true)

        // When the host disconnects (unreachable), its tasks stop counting and its notifications are withdrawn;
        // reconnecting and resyncing counts them again.
        withdrawnTaskIDs.removeAll()
        moved.stop()
        try await waitUntil {
            if case .unreachable = second.connection { return true }
            return false
        }
        XCTAssertEqual(second.attentionBadgeCount, 0)
        XCTAssertEqual(directory.attentionBadgeCount, 0)
        XCTAssertTrue(withdrawnTaskIDs.contains(approval))

        let reconnected = RemoteSecureListener(server: stack.server, staticKey: stack.identity.noise, port: 0,
                                               advertisement: nil, loopbackOnly: true)
        reconnected.start()
        defer { reconnected.stop() }
        let reconnectedAddress = "127.0.0.1:\(try await RemoteSecureTests.waitForPort(reconnected))"
        finder.report([reconnectedAddress])
        try await waitUntil { second.isConnected && second.attentionBadgeCount == connectedBadgeCount }
        XCTAssertEqual(directory.attentionBadgeCount, connectedBadgeCount)

        // When the host removes this Mac, its tasks are cleared and its notifications are withdrawn.
        withdrawnTaskIDs.removeAll()
        let deviceID = try XCTUnwrap(directory.host(host.id)?.deviceID)
        try await stack.server.revoke(deviceID)
        try await waitUntil { second.connection == .removed }
        XCTAssertEqual(second.attentionBadgeCount, 0)
        XCTAssertEqual(directory.attentionBadgeCount, 0)
        XCTAssertTrue(withdrawnTaskIDs.contains(approval))

        // Removing the host removes what it showed, and the folder of all hosts with its last one.
        await directory.forget(host.id)
        try await waitUntil { !FileManager.default.fileExists(atPath: root.path) }
    }

    /// What phase one left to the host, now done in the window through the host's own paths: an MCP form
    /// filled in on the card and sent with the host's Submit, a suggested task started there, "Allow once"
    /// from a notification, the host's scheduled tasks run and resumed, and a task's outputs and the files its
    /// conversation names read into a private copy here, which goes with the window.
    func testAWindowFillsAFormStartsASuggestionAllowsOnceAndReadsTheHostsSchedulesAndFiles() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let stack = try await LoopbackStack()
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Loopback", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        let host = try await directory.pair(link: link.absoluteString)
        let model = try XCTUnwrap(directory.model(for: host.id))
        try await waitUntil { model.hasSnapshot }
        XCTAssertTrue(model.offersSchedules)
        XCTAssertTrue(model.offersTaskFiles)

        // The form draws as the card's own, checks its fields as the card does, and Submit sends the values.
        model.select(.task(ID.form))
        let form = try XCTUnwrap(model.conversations[ID.form])
        try await waitUntil { form.isLoaded }
        let request = try XCTUnwrap(form.presentation.turns.last?.requests.first)
        guard case let .mcpForm(fields)? = request.form else { return XCTFail("No form: \(String(describing: request.form))") }
        XCTAssertEqual(fields.fields.map(\.id), ["repo", "private", "team"])
        XCTAssertEqual(fields.fields.first?.isRequired, true)
        XCTAssertEqual(request.responses.map(\.title), ["Decline", "Submit"])
        let submit = try XCTUnwrap(request.responses.last)
        XCTAssertNil(request.route(for: submit, input: ConversationRequestFormInput()), "Submit without the required field")
        var input = ConversationRequestFormInput()
        input.fields = ["repo": .text("acme/billing"), "team": .picked(["web"])]
        model.respond(taskID: ID.form, requestID: request.id, route: try XCTUnwrap(request.route(for: submit, input: input)))
        try await waitUntil {
            form.presentation.turns.last?.requests.isEmpty == true && form.presentation.turns.last?.answers.contains {
                if case let .answer(text, _) = $0.kind { text.contains("**acme/billing** (private)") } else { false }
            } == true
        }

        // The suggested task's chip reads what became of it from the host, and its Options starts it there with what
        // they show (§15.9): the host's choices for the chip, read again after each pick.
        model.select(.task(ID.idle))
        let idle = try XCTUnwrap(model.conversations[ID.idle])
        try await waitUntil { idle.isLoaded }
        let chip = idle.presentation.turns.flatMap { $0.work + $0.answers }.first { item in
            if case .taskSuggestion = item.kind { true } else { false }
        }
        guard case let .taskSuggestion(suggestion)? = chip?.kind else { return XCTFail("No suggestion chip") }
        XCTAssertEqual(suggestion.title, "Add a link checker to CI")
        XCTAssertNil(idle.suggestions[suggestion.id].flatMap(RemoteSuggestionState.resolution))
        XCTAssertTrue(model.offersSuggestionOptions)
        let options = RemoteSuggestionOptions(host: model, taskID: ID.idle, suggestion: suggestion)
        await options.read()
        XCTAssertEqual(options.menus().harness, .claudeCode, "The task's own harness")
        XCTAssertEqual(options.menus().place.title, "Website")
        options.menus().chooseHarness(.codex)
        try await waitUntil { options.menus().harness == .codex && options.menus().canStart }
        options.menus().pick(.providerOption(id: "model", value: "gpt-6-astra"))
        try await waitUntil { options.menus().options.model?.menu.model?.currentValue == "gpt-6-astra" && options.menus().canStart }
        options.menus().start(false)
        try await waitUntil { idle.suggestions[suggestion.id].flatMap(RemoteSuggestionState.resolution)?.outcome == .started }
        let started = try XCTUnwrap(idle.suggestions[suggestion.id].flatMap(RemoteSuggestionState.resolution)?.startedTaskID)
        try await waitUntil { model.task(started.uuidString)?.parentTaskId == ID.idle }
        XCTAssertEqual(model.task(started.uuidString)?.harness, HarnessKind.codex.rawValue, "Started with the choices shown")

        // An approval's notification offers "Allow once", the host card's narrowest allow, and says which request.
        model.select(.task(ID.approval))
        let approval = try XCTUnwrap(model.conversations[ID.approval])
        try await waitUntil { approval.isLoaded }
        var waiting = RemoteEvent(.attention)
        waiting.taskId = ID.approval
        waiting.title = "Approve the index migration"
        waiting.state = .waiting
        waiting.pendingRequest = .approval
        waiting.requestId = "toolu_fixture_1"
        XCTAssertTrue(model.offersAllowOnce(waiting))
        let notice = try XCTUnwrap(RemoteAttentionNotice.notification(hostID: host.id, hostName: model.name, event: waiting,
                                                                      offersAllowOnce: model.offersAllowOnce(waiting)))
        XCTAssertTrue(notice.offersAllowOnce)
        XCTAssertEqual(SystemNotificationTarget(userInfo: notice.target.userInfo), notice.target)
        XCTAssertEqual(notice.target.requestID, "toolu_fixture_1")
        XCTAssertTrue(notice.showsWhileActive, "A wait shows while Yardlet is in front, as a local task's does")
        // A finish the host keeps quiet about posts nothing and takes the wait's notification back, as the host's do.
        var finished = waiting
        finished.previousState = .waiting
        finished.state = .unread
        let finish = RemoteAttentionNotice.notification(hostID: host.id, hostName: model.name, event: finished)
        XCTAssertEqual(finish?.showsWhileActive, false)
        XCTAssertNil(RemoteAttentionNotice.withdrawn(hostID: host.id, event: finished))
        finished.announces = false
        XCTAssertNil(RemoteAttentionNotice.notification(hostID: host.id, hostName: model.name, event: finished))
        XCTAssertEqual(RemoteAttentionNotice.withdrawn(hostID: host.id, event: finished), notice.identifier)
        var question = waiting
        question.taskId = ID.question
        question.pendingRequest = .input
        XCTAssertFalse(model.offersAllowOnce(question))
        let allowed = await directory.allowOnce(hostID: host.id, taskID: ID.approval, requestID: "toolu_fixture_1")
        XCTAssertTrue(allowed)
        try await waitUntil { approval.presentation.turns.last?.requests.isEmpty == true }
        let again = await directory.allowOnce(hostID: host.id, taskID: ID.approval, requestID: "toolu_fixture_1")
        XCTAssertFalse(again, "An answered request is not answered twice")

        // The host's schedules in its list's groups; Resume and Run now act there, and the list follows.
        model.schedules.load()
        try await waitUntil { model.schedules.list?.count == 4 }
        XCTAssertEqual(model.schedules.list?.map(\.id), [ID.morningSchedule, ID.footerSchedule, ID.screenshotsSchedule,
                                                         ID.reminderSchedule])
        XCTAssertEqual(model.schedules.list?.map(\.section), [.upcoming, .off, .off, .finished])
        model.schedules.setEnabled(ID.footerSchedule, true)
        try await waitUntil { model.schedules.schedule(ID.footerSchedule)?.enabled == true }
        let lastRun = model.schedules.schedule(ID.morningSchedule)?.lastRun?.at
        model.schedules.runNow(ID.morningSchedule)
        try await waitUntil { model.schedules.schedule(ID.morningSchedule)?.lastRun?.at != lastRun }

        // Editing uses the host's schedules and leaves its full history available to the shared detail.
        XCTAssertTrue(model.schedules.canEdit)
        XCTAssertFalse(model.schedules.actions.canImport)
        let original = try XCTUnwrap(model.schedules.schedule(ID.morningSchedule)?.localDefinition)
        XCTAssertFalse(original.prompt.isEmpty)
        XCTAssertFalse(original.state.runs.isEmpty)
        model.schedules.actions.edit(original.id)
        XCTAssertEqual(model.schedules.window.editor?.existing?.id, original.id)
        model.schedules.window.editor = nil

        let created = ScheduledTask(name: "Remote editor test", prompt: "Review the latest changes.",
                                    trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: original.destination, createdAt: Date())
        let saved = await model.response(to: .saveScheduledTask(scheduleID: nil,
            definition: try JSONEncoder().encode(created), settings: [:], confirmed: false))
        XCTAssertTrue(saved.ok)
        let createdID = try XCTUnwrap(saved.scheduleId)
        model.schedules.load()
        try await waitUntil { model.schedules.schedule(createdID)?.localDefinition != nil }
        var edited = try XCTUnwrap(model.schedules.schedule(createdID)?.localDefinition)
        edited.name = "Edited on the remote Mac"
        let changed = await model.response(to: .saveScheduledTask(scheduleID: createdID,
            definition: try JSONEncoder().encode(edited), settings: [:], confirmed: false))
        XCTAssertTrue(changed.ok)
        model.schedules.load()
        try await waitUntil { model.schedules.schedule(createdID)?.name == edited.name }
        // An account change refreshes the host's choices and is persisted only by the host.
        let accountOptions = await model.response(to: .scheduledTaskOptions(
            projectID: edited.destination.projectID?.uuidString, harness: edited.destination.harness.rawValue,
            settings: [:], scheduleID: createdID))
        XCTAssertTrue(accountOptions.ok)
        let otherAccount = try XCTUnwrap(accountOptions.accounts?.first { $0.available == true && $0.id != accountOptions.accountId })
        let otherOptions = await model.response(to: .scheduledTaskOptions(
            projectID: edited.destination.projectID?.uuidString, harness: edited.destination.harness.rawValue,
            settings: [:], scheduleID: createdID, accountID: otherAccount.id))
        XCTAssertTrue(otherOptions.ok)
        XCTAssertEqual(otherOptions.accountId, otherAccount.id)
        edited.destination.accountID = otherAccount.id
        let reassigned = await model.response(to: .saveScheduledTask(scheduleID: createdID,
            definition: try JSONEncoder().encode(edited), settings: [:], confirmed: false))
        XCTAssertTrue(reassigned.ok)
        let retainedAccount = await model.response(to: .scheduledTaskOptions(
            projectID: edited.destination.projectID?.uuidString, harness: edited.destination.harness.rawValue,
            settings: [:], scheduleID: createdID))
        XCTAssertEqual(retainedAccount.accountId, otherAccount.id)

        let unconfirmed = await model.response(to: .deleteScheduledTasks(scheduleIDs: [createdID], confirmed: false))
        XCTAssertFalse(unconfirmed.ok)
        XCTAssertNotNil(model.schedules.schedule(createdID))
        model.schedules.delete([try XCTUnwrap(UUID(uuidString: createdID))], completedOnly: false)
        try await waitUntil { model.schedules.schedule(createdID) == nil }

        // A task's outputs, read as the host's card lists them, and its files copied here, privately.
        model.files.loadOutputs(ID.history)
        try await waitUntil { model.files.outputs[ID.history]?.count == 2 }
        let summary = try XCTUnwrap(model.files.outputs[ID.history]?.first)
        XCTAssertEqual(summary.name, "crash-summary.pdf")
        let copy = try await model.files.copy(taskID: ID.history, path: summary.path).get()
        XCTAssertEqual(copy.lastPathComponent, "crash-summary.pdf")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: URL(filePath: summary.path)))
        let permissions = try FileManager.default.attributesOfItem(atPath: copy.path(percentEncoded: false))[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        // A path as the conversation writes it, with a line, relative to the task's folder.
        let notes = try await model.files.copy(taskID: ID.history, path: "reports/crash-notes.txt:12").get()
        XCTAssertEqual(notes.lastPathComponent, "crash-notes.txt")
        let outside = await model.files.copy(taskID: ID.history, path: "../Desktop/private-notes.txt")
        XCTAssertEqual(outside, .failure(.notServed))
        // A file beside the task's folder that its answer links.
        let timeline = try await model.files.copy(taskID: ID.history, path: RemoteFixtureBridge.crashTimeline).get()
        XCTAssertEqual(timeline.lastPathComponent, "crash-timeline.md")
        directory.close(host.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path(percentEncoded: false)))
    }

    /// A host task's "Allow once" goes to its host; where the host does not take it, the task opens instead.
    func testAHostTasksAllowOnceAnswersThereOrOpensTheTask() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHostModelTests.allowOnce")))
        let app = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                           runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        var answered: [String] = []
        var opened: [String] = []
        var takes = true
        app.allowRemoteOnce = { _, taskID, requestID in
            answered.append("\(taskID)/\(requestID)")
            return takes
        }
        app.openRemoteTask = { _, taskID in opened.append(taskID) }
        let target = SystemNotificationTarget(remoteTask: RemoteTaskReveal(hostID: "H", taskID: "T"), requestID: "R")
        await app.handleNotificationResponse(SystemNotificationResponse(target: target, action: .allowOnce))
        XCTAssertEqual(answered, ["T/R"])
        XCTAssertEqual(opened, [])
        takes = false
        await app.handleNotificationResponse(SystemNotificationResponse(target: target, action: .allowOnce))
        XCTAssertEqual(opened, ["T"])
        await app.handleNotificationResponse(SystemNotificationResponse(target: target, action: .open))
        XCTAssertEqual(answered.count, 2)
        XCTAssertEqual(opened, ["T", "T"])
        await app.shutdown()
    }

    func testALongConversationProjectsOnlyTheTurnsAChangeTouches() throws {
        let conversation = RemoteConversationModel(taskID: "T", harness: .claudeCode, hostName: "Mac Studio")
        var page: [RemoteItem] = []
        for turn in 0..<300 {
            let turnID = "t\(turn)"
            var user = RemoteItem(id: "u\(turn)", turnId: turnID, kind: .user)
            user.text = "Message \(turn)"
            var header = RemoteItem(id: "turn:\(turnID)", turnId: turnID, kind: .turn)
            header.status = "completed"
            header.durationMs = 1000
            page += [user, header]
            for step in 0..<7 {
                var line = RemoteItem(id: "l\(turn)-\(step)", turnId: turnID, kind: .activity)
                line.activity = "command"
                line.title = "Ran step \(step)"
                line.status = "completed"
                line.inWork = true
                page.append(line)
            }
            var answer = RemoteItem(id: "a\(turn)", turnId: turnID, kind: .assistant)
            answer.role = "answer"
            answer.text = "Done \(turn)"
            page.append(answer)
        }
        XCTAssertEqual(page.count, 3000)
        conversation.load(page, cursor: nil, hasOlder: false)
        XCTAssertEqual(conversation.projectedTurnCount, 300)
        let before = conversation.presentation

        final class Count: @unchecked Sendable { var value = 0 }
        let publications = Count()
        func observe() {
            withObservationTracking { _ = conversation.presentation } onChange: { publications.value += 1 }
        }
        // The last answer streams: each event projects the one turn it changed and publishes once.
        for index in 0..<200 {
            observe()
            var streaming = RemoteItem(id: "a299", turnId: "t299", kind: .assistant)
            streaming.role = "answer"
            streaming.text = "Done 299" + String(repeating: " word", count: index)
            streaming.streaming = true
            XCTAssertTrue(conversation.apply([.upsert(streaming, after: "l299-6")]))
        }
        XCTAssertEqual(publications.value, 200)
        XCTAssertEqual(conversation.projectedTurnCount, 500)
        let after = conversation.presentation
        XCTAssertEqual(after.turns.count, 300)
        for index in 0..<299 { XCTAssertTrue(after.turns[index].isUnchanged(from: before.turns[index])) }

        // A new turn after the last: one more turn projected.
        var user = RemoteItem(id: "u300", turnId: "t300", kind: .user)
        user.text = "Next"
        XCTAssertTrue(conversation.apply([.upsert(user, after: "a299")]))
        XCTAssertEqual(conversation.projectedTurnCount, 501)
        XCTAssertEqual(conversation.presentation.turns.map(\.id).suffix(2), ["t299", "t300"])

        // A change after an item not held: out of step, nothing guessed.
        var stray = RemoteItem(id: "x", turnId: "t300", kind: .notice)
        stray.text = "?"
        XCTAssertFalse(conversation.apply([.upsert(stray, after: "missing")]))
    }

    /// The host's lists read by this Mac's own sidebar: each task under its project or in Chats, nested as the host
    /// nests it, and drawn with the mark the host's row shows.
    func testTheHostsListsDrawWithTheHostsMarksInTheLocalSidebar() throws {
        let project = UUID().uuidString
        func task(_ number: Int, _ attention: RemoteAttention, _ indicator: RemoteIndicator?, projectID: String? = nil,
                  unread: Bool = false, running: Bool = false, parent: Int? = nil, kind: String? = nil) -> RemoteTask {
            var task = RemoteTask(id: Self.taskID(number), title: "Task \(number)", harness: "claude-code", harnessName: "Claude Code",
                                  projectId: projectID ?? project, attention: attention, indicator: indicator, unread: unread,
                                  running: running, lastActivityAt: Int64(1_000_000 - number), parentTaskId: parent.map(Self.taskID))
            task.pendingKind = kind
            return task
        }
        var tasks = [
            task(1, .waiting, .awaitingApproval, running: true),
            task(2, .waiting, .needsInput, running: true),
            task(3, .waiting, .needsInput, running: true, kind: "browserHandoff"),
            task(4, .unread, .failed, unread: true),
            task(5, .idle, .usageLimit),
            task(6, .active, .running, running: true, parent: 1),
            task(7, .unread, .unread, projectID: RemoteTaskProjection.chatsProjectID, unread: true),
            task(8, .idle, nil),
            // The host's attention leaves a result its parent read idle; its mark stays.
            task(9, .idle, .unread, unread: true),
        ]
        tasks[7].completed = true
        tasks[7].answerLine = "The update is ready."
        tasks[7].latestTurnStartedAt = 900_000
        var pinnedProject = RemoteProject(id: project, name: "acme-web", kind: .project, canCreateTask: true)
        pinnedProject.pinned = true
        let mirror = RemoteSidebarMirror(hostID: "host", projects: [
            pinnedProject,
            RemoteProject(id: RemoteTaskProjection.chatsProjectID, name: "Chats", kind: .chats, canCreateTask: true),
        ], tasks: tasks)
        XCTAssertEqual(mirror.groups.map(\.displayName), ["acme-web"])
        XCTAssertEqual(mirror.projects.first?.isPinned, true)
        XCTAssertEqual(mirror.groups.first?.sessions.count, 8)
        XCTAssertEqual(mirror.chats.map(\.title), ["Task 7"])
        XCTAssertEqual(mirror.sessions.first { $0.title == "Task 6" }?.parentTaskID, UUID(uuidString: Self.taskID(1)))
        func status(_ number: Int) -> SidebarTaskStatus? {
            let session = try? XCTUnwrap(mirror.sessions.first { $0.id == UUID(uuidString: Self.taskID(number)) })
            return session.flatMap { SidebarTaskIndicatorProjection.status(of: $0, detail: mirror.details[$0.id]) }
        }
        XCTAssertEqual(status(1), .awaitingApproval)
        XCTAssertEqual(status(2), .needsInput)
        XCTAssertEqual(status(3), .waitingInBrowser)
        XCTAssertEqual(status(4), .failed(message: nil))
        XCTAssertEqual(status(5), .usageLimit(HarnessRateLimit(status: .rejected)))
        XCTAssertEqual(status(6), .running)
        XCTAssertEqual(status(7), .unread)
        XCTAssertNil(status(8))
        XCTAssertEqual(status(9), .unread)
        XCTAssertEqual(tasks.map(RemoteSidebarMirror.needsAttention), [true, true, true, true, false, false, true, false, false])
        let finishedID = try XCTUnwrap(UUID(uuidString: Self.taskID(8)))
        XCTAssertEqual(mirror.sessions.first { $0.id == finishedID }?.status, .completed)
        XCTAssertEqual(mirror.answerLines[finishedID], "The update is ready.")
        XCTAssertEqual(mirror.latestTurns[finishedID]?.startedAt, Date(timeIntervalSince1970: 900))
        let roundTrip = try JSONDecoder().decode(RemoteTask.self, from: JSONEncoder().encode(tasks[7]))
        XCTAssertEqual(roundTrip, tasks[7])
        // The folder stands only for the group: no Mac has it.
        let folder = try XCTUnwrap(mirror.groups.first?.workspaceURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    /// A window's unsent words outlast it, in the host's own folder and readable only by the person.
    func testDraftsOutlastTheWindowInTheHostsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-drafts-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: folder)
        drafts.draft(for: "4C1F").text = "Then update the changelog"
        drafts.newTask.text = "Add a dark mode toggle"
        let hostFile = WorkspaceFileMatch(root: URL(filePath: "/host/project"), relativePath: "docs/Release notes.md", isDirectory: false)
        drafts.draft(for: "4C1F").hostMentions = [hostFile]
        drafts.save()
        let file = folder.appending(path: "drafts.json")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions]
        XCTAssertEqual(permissions as? Int, 0o600)
        let reopened = RemoteComposerDrafts()
        reopened.restore(from: folder)
        XCTAssertEqual(reopened.draft(for: "4C1F").text, RemoteComposerMentionIndex.message("Then update the changelog", mentions: [hostFile]))
        XCTAssertTrue(reopened.draft(for: "4C1F").attachments.isEmpty)
        XCTAssertEqual(reopened.newTask.text, "Add a dark mode toggle")
        // A draft sent and emptied is no longer kept.
        reopened.draft(for: "4C1F").text = ""
        reopened.save()
        let again = RemoteComposerDrafts()
        again.restore(from: folder)
        XCTAssertEqual(again.draft(for: "4C1F").text, "")
    }

    private static func taskID(_ number: Int) -> String {
        String(format: "0F1E%04X-0000-4000-8000-%012X", number, number)
    }

    func testBrowserSelectionSurvivesDelayedNavigationReplies() {
        let browser = RemoteBrowserModel()
        browser.canControlTabs = true
        var pending: [(RemoteRequest, ((RemoteResponse) -> Void)?)] = []
        browser.send = { pending.append(($0, $1)) }
        browser.show(taskID: "task", tabID: "first")
        var initial = RemoteResponse(re: "initial")
        initial.tabId = "first"
        initial.tabs = [RemoteBrowserTab(tabId: "first")]
        pending[0].1?(initial)
        browser.hide()
        XCTAssertEqual(browser.tabs(for: "task").map(\.tabId), ["first"])
        browser.show(taskID: "task", tabID: "first")
        XCTAssertEqual(browser.tabs(for: "task").map(\.tabId), ["first"], "a pending refresh must not remove shared tabs")
        pending.last!.1?(initial)
        browser.openAddress("localhost:3000", inNewTab: true)
        let opened = pending.last!.1
        browser.select("chosen")
        var selected = RemoteResponse(re: "selected")
        selected.tabId = "chosen"
        pending.last!.1?(selected)
        var late = RemoteResponse(re: "late")
        late.tabId = "new"
        opened?(late)
        XCTAssertEqual(browser.tabID, "chosen", "a later selection wins over an earlier open request")
        // An older watch reply must not replace a newer selection either.
        browser.select("second")
        let earlierWatch = pending.last!.1
        browser.select("third")
        selected.tabId = "third"
        pending.last!.1?(selected)
        late.tabId = "second"
        earlierWatch?(late)
        XCTAssertEqual(browser.tabID, "third")
    }

    /// The first scroll is sent on the leading edge without waiting; further scrolls within the cooldown add up and flush
    /// once; the loop runs until a full idle cooldown with nothing to send; hide drops accumulated scrolls.
    func testScrollSendsOnTheLeadingEdgeThenFlushesCooldown() async throws {
        let browser = RemoteBrowserModel()
        var sent: [RemoteTabInput] = []
        var pending: [(RemoteRequest, ((RemoteResponse) -> Void)?)] = []
        browser.send = { pending.append(($0, $1)) }
        browser.show(taskID: "task", tabID: "tab")
        var initial = RemoteResponse(re: "w")
        initial.tabId = "tab"
        initial.tabs = [RemoteBrowserTab(tabId: "tab")]
        pending.last?.1?(initial)
        browser.send = { request, callback in
            if case let .tabInput(_, _, input) = request { sent.append(input) }
            callback?(RemoteResponse(re: "ok"))
        }
        // Give the browser a frame so scroll has somewhere to go.
        var frame = RemoteEvent(.tabFrame)
        frame.taskId = "task"
        frame.tabId = "tab"
        frame.frame = 1
        frame.image = Data("x".utf8)
        frame.width = 1280
        frame.height = 640
        frame.viewportWidth = 1280
        frame.viewportHeight = 640
        browser.receive(frame)

        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 100)
        XCTAssertEqual(sent.count, 1, "first scroll goes at once (leading edge)")
        XCTAssertEqual(sent[0].deltaY, 100)

        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 50)
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 25)
        XCTAssertEqual(sent.count, 1, "within cooldown nothing else goes yet")

        // Inject a callback that fires a scroll at the instant of the cooldown flush and checks the count
        // synchronously: if the leading edge double-fired, the count would already be higher.
        var countAtInjection = -1
        let previousSend = browser.send
        browser.send = { request, callback in
            previousSend(request, callback)
            if case let .tabInput(_, _, input) = request, input.kind == .scroll, countAtInjection < 0 {
                browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 999)
                countAtInjection = sent.count
            }
        }

        // Wait for the cooldown flush and the subsequent tick that sends 999.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThanOrEqual(countAtInjection, 0, "the flush callback ran")
        XCTAssertEqual(countAtInjection, 2, "at the moment of injection, only the leading edge and the flush had sent")
        XCTAssertEqual(sent[1].deltaY, 75, "50 + 25 added up")
        XCTAssertTrue(sent.contains { $0.deltaY == 999 }, "the scroll from flush time went on the next tick")

        // After the loop ended, the next scroll gets the leading edge again. Restore the simple send.
        browser.send = previousSend
        try await Task.sleep(for: .milliseconds(300))
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 200)
        XCTAssertTrue(sent.contains { $0.deltaY == 200 }, "leading edge after the loop's idle exit")

        // Hide drops the pending scroll and cancels the loop.
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 300)
        browser.hide()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(sent.contains { $0.deltaY == 300 }, "hide dropped the pending scroll")
    }

    /// Selecting a different tab drops accumulated scroll from the previous tab.
    func testSelectDropsScrollForPreviousTab() async throws {
        let browser = RemoteBrowserModel()
        var sent: [RemoteTabInput] = []
        var pending: [(RemoteRequest, ((RemoteResponse) -> Void)?)] = []
        browser.send = { pending.append(($0, $1)) }
        browser.show(taskID: "task", tabID: "tab1")
        var initial = RemoteResponse(re: "w")
        initial.tabId = "tab1"
        initial.tabs = [RemoteBrowserTab(tabId: "tab1"), RemoteBrowserTab(tabId: "tab2")]
        pending.last?.1?(initial)
        browser.send = { request, callback in
            if case let .tabInput(_, _, input) = request { sent.append(input) }
            callback?(RemoteResponse(re: "ok"))
        }

        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 100)
        XCTAssertEqual(sent.count, 1, "leading edge")
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 200)
        browser.select("tab2")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sent.filter { $0.kind == .scroll }.count, 1, "select dropped the pending scroll")
    }

    /// A sub-pixel first scroll (which rounds to zero) does not start the cooldown loop: it fires nothing and the next
    /// scroll with enough delta fires on the leading edge.
    func testSubPixelFirstScrollDoesNotStartCooldown() async throws {
        let browser = RemoteBrowserModel()
        var sent: [RemoteTabInput] = []
        var pending: [(RemoteRequest, ((RemoteResponse) -> Void)?)] = []
        browser.send = { pending.append(($0, $1)) }
        browser.show(taskID: "task", tabID: "tab")
        var initial = RemoteResponse(re: "w")
        initial.tabId = "tab"
        initial.tabs = [RemoteBrowserTab(tabId: "tab")]
        pending.last?.1?(initial)
        browser.send = { request, callback in
            if case let .tabInput(_, _, input) = request { sent.append(input) }
            callback?(RemoteResponse(re: "ok"))
        }

        // Sub-pixel scroll: rounds to zero, should not start cooldown or send anything.
        browser.scroll(x: 10, y: 10, deltaX: 0.3, deltaY: 0.4)
        XCTAssertEqual(sent.count, 0, "sub-pixel scroll rounds to zero and fires nothing")

        // A second scroll with enough delta fires on the leading edge, not after a cooldown.
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 100)
        XCTAssertEqual(sent.count, 1, "next scroll fires on the leading edge")
        XCTAssertEqual(sent[0].deltaY, 100)
    }

    /// Showing the same task with a different tab drops the pending scroll from the previous tab.
    func testShowSameTaskOtherTabDropsScroll() async throws {
        let browser = RemoteBrowserModel()
        var sent: [RemoteTabInput] = []
        var pending: [(RemoteRequest, ((RemoteResponse) -> Void)?)] = []
        browser.send = { pending.append(($0, $1)) }
        browser.show(taskID: "task", tabID: "tab1")
        var initial = RemoteResponse(re: "w")
        initial.tabId = "tab1"
        initial.tabs = [RemoteBrowserTab(tabId: "tab1"), RemoteBrowserTab(tabId: "tab2")]
        pending.last?.1?(initial)
        browser.send = { request, callback in
            if case let .tabInput(_, _, input) = request { sent.append(input) }
            callback?(RemoteResponse(re: "ok"))
        }

        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 100)
        XCTAssertEqual(sent.count, 1, "leading edge")
        browser.scroll(x: 10, y: 10, deltaX: 0, deltaY: 200)

        // Show the same task but a different tab: the pending scroll from tab1 is dropped.
        browser.show(taskID: "task", tabID: "tab2")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sent.filter { $0.kind == .scroll }.count, 1, "show(sameTask, otherTab) dropped the pending scroll")
    }

    /// The tab lays out at the panel's size, a desktop page at any width, and takes a new size once the panel rests.
    func testTheBrowserPanelAsksForItsOwnSize() async throws {
        let browser = RemoteBrowserModel()
        var viewports: [RemoteTabViewport?] = []
        browser.send = { request, _ in
            if case let .watchTab(_, _, _, _, viewport, _, _) = request { viewports.append(viewport) }
        }
        browser.setPanelSize(width: 0, height: 0, scale: 2)
        XCTAssertNil(browser.viewport, "empty transient layout must not produce a minimum-size viewport")
        browser.setPanelSize(width: 687, height: 827, scale: 2)
        browser.show(taskID: "task", tabID: "tab")
        let panel = RemoteTabViewport(width: 687, height: 827, mobile: false)
        XCTAssertEqual(viewports, [panel], "a size is no watch of its own before the panel watches")
        XCTAssertEqual(browser.pictureSize.width, 1_374)

        for width in stride(from: 700.0, to: 760, by: 10) { browser.setPanelSize(width: width, height: 827, scale: 2) }
        browser.setPanelSize(width: 3_000, height: 100, scale: 2)
        XCTAssertEqual(viewports.count, 1, "a panel on the move asks for nothing yet")
        try await waitUntil { viewports.count == 2 }
        XCTAssertEqual(viewports.last, RemoteTabViewport(width: 1_920, height: 200, mobile: false), "within what a host takes")

        browser.setPanelSize(width: 800, height: 600, scale: 2)
        browser.hide()
        try await Task.sleep(for: RemoteBrowserModel.panelRest * 2)
        XCTAssertEqual(viewports.count, 2, "a closed panel watches nothing")
    }

    func testRunsKeepTheHostsOrderThroughMovesAndRemovals() {
        func item(_ id: String, _ turn: String) -> RemoteItem { RemoteItem(id: id, turnId: turn, kind: .activity) }
        var items = RemoteConversationItems([item("a1", "A"), item("a2", "A"), item("b1", "B")])
        XCTAssertTrue(items.apply([.upsert(item("a3", "A"), after: "a2"), .remove("b1"), .upsert(item("b2", "B"), after: "a3")]))
        XCTAssertEqual(items.items.map(\.id), ["a1", "a2", "a3", "b2"])
        // An item of another turn placed inside a run splits it, and a removal joins it again.
        XCTAssertTrue(items.apply([.upsert(item("c1", "C"), after: "a1")]))
        XCTAssertEqual(items.runs.map(\.turnID), ["A", "C", "A", "B"])
        XCTAssertTrue(items.apply([.remove("c1")]))
        XCTAssertEqual(items.runs.map(\.turnID), ["A", "B"])
        XCTAssertEqual(items.items.map(\.id), ["a1", "a2", "a3", "b2"])
        // An existing item replaced in place under another turn stays where it was.
        XCTAssertTrue(items.apply([.upsert(item("a3", "B"), after: nil)]))
        XCTAssertEqual(items.items.map(\.id), ["a1", "a2", "a3", "b2"])
        XCTAssertEqual(items.runs.map(\.turnID), ["A", "B"])
        items.prepend([item("z1", "Z"), item("a0", "A")])
        XCTAssertEqual(items.items.map(\.id), ["z1", "a0", "a1", "a2", "a3", "b2"])
        XCTAssertEqual(items.runs.map(\.turnID), ["Z", "A", "B"])
    }

    func testHostSettingsSheetFollowsHostChangesAndUpdatesThroughTheHost() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-host-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHostModelSettings")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        let host = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                            runtimeSelections: runtimes, preferences: defaults, restoresIndexOnLaunch: false)
        let instructions = YardletInstructionsStore(directory: folder.appending(path: "instructions"), defaults: defaults)
        instructions.text = "Initial host instructions"
        host.yardletInstructions = instructions
        host.routingEvaluation = RoutingEvaluationStore(directory: folder.appending(path: "evaluation"), defaults: defaults)

        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host))
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        try await waitUntil(message: client.waitingForList) { client.hasSnapshot }
        XCTAssertTrue(client.offersHostSettings)

        // Opening the sheet reads host settings read-only until the host grants the settings permission.
        client.openSettings(section: SettingsSection.instructions.rawValue)
        XCTAssertTrue(client.showsSettings)
        try await waitUntil { client.hostSettings != nil }
        XCTAssertEqual(client.hostSettings?.writable, false)
        XCTAssertEqual(client.hostSettings?.instructions?.text, "Initial host instructions")

        // Granting the settings permission on the host updates the open sheet live.
        let devices = await stack.server.devicesForSettings()
        let deviceID = try XCTUnwrap(devices.first?.id)
        try await stack.server.setPermission(.settings, allowed: true, for: deviceID)
        try await waitUntil { client.hostSettings?.writable == true }

        // Changing a setting and saving instructions from the client updates the host.
        await client.setHostSetting("follow_up_behavior", value: "queue")
        try await waitUntil { client.hostSettings?.values["follow_up_behavior"] == "queue" }
        XCTAssertEqual(defaults.string(forKey: FollowUpMode.preferenceKey), "queue")

        await client.saveHostInstructions("Updated from client")
        try await waitUntil { instructions.text == "Updated from client" }
        XCTAssertEqual(client.hostSettings?.instructions?.text, "Updated from client")

        // A host-side change while the sheet is open pushes hostSettingsChanged to the client.
        defaults.set("steer", forKey: FollowUpMode.preferenceKey)
        try await waitUntil { client.hostSettings?.values["follow_up_behavior"] == "steer" }

        client.closeSettings()
        XCTAssertFalse(client.showsSettings)
        directory.close(paired.id)
    }

    func testRemoteHostModelFollowsAndMutatesHostAccountsHarnessesAndConnectorsWithSettingsPermission() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-host-accounts-\(UUID().uuidString)")
        let binDir = root.appending(path: "bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let firstExec = binDir.appending(path: "claude")
        let secondExec = binDir.appending(path: "claude-alt")
        for url in [firstExec, secondExec] {
            try Data("#!/bin/sh\necho 2.1.80\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHostAccounts")))
        let runtimeSelections = RuntimeSelectionStore(
            defaults: defaults,
            candidates: { $0 == .claudeCode ? [firstExec, secondExec] : [] }
        )
        let connections = ProviderConnectionStore(fileURL: nil, snapshotCacheURL: nil, defaults: defaults)
        let work = try connections.add(name: "Work", harness: .claudeCode, home: root.appending(path: "work"))
        let now = Date(timeIntervalSince1970: 1_792_158_000)
        connections.publishDefaults([
            HarnessAccountSnapshot(
                id: AccountSnapshotCache.defaultKey(for: .claudeCode),
                harness: .claudeCode,
                providerID: "anthropic",
                state: .signedIn,
                accountLabel: "default@example.com",
                accountOrganization: "Acme",
                accountPlan: "Claude Max",
                detail: "Default account",
                credentialOwner: "Claude Code credential store",
                checkedAt: now,
                usage: [],
                canLogin: true,
                canLogout: true
            )
        ])
        connections.publish(
            HarnessAccountSnapshot(
                id: work.id,
                harness: .claudeCode,
                providerID: "anthropic",
                state: .signedIn,
                accountLabel: "work@example.com",
                accountOrganization: "Acme",
                accountPlan: "Claude Max",
                detail: "Work account",
                credentialOwner: "Claude Code credential store",
                checkedAt: now,
                usage: [],
                canLogin: true,
                canLogout: true
            ),
            for: work
        )
        let githubID = UUID()
        let hostConnectors = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [
                ConnectorRecord(
                    id: githubID, name: "GitHub", slug: "github",
                    serverURL: URL(string: "https://api.githubcopilot.com/mcp/")!,
                    authorization: .oauth, status: .connected,
                    tools: [.object(["name": .string("get_me")])],
                    toolsUpdatedAt: now, presetID: "github"
                )
            ]),
            credentials: InMemoryConnectorCredentialStore(),
            http: URLSessionConnectorTransport(),
            userAgent: nil,
            sha256: { $0 },
            clientVersion: "test"
        ))

        let host = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: runtimeSelections,
            connections: connections,
            preferences: defaults,
            restoresIndexOnLaunch: false
        )
        host.connectorCenter = hostConnectors
        let bridge = AppModelRemoteBridge(model: host)
        let stack = try await LoopbackStack(bridge: bridge, port: 47879)
        defer { stack.stop() }
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(
            macKey: stack.identity.noise.publicKey, secret: ticket.secret,
            name: "Studio", hosts: ["127.0.0.1:\(stack.port)"]
        ).url)
        let directory = RemoteHostDirectory(
            store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
            hello: RemoteHandshakeHello(name: "Client", platform: "macos", appVersion: "test")
        )
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        defer { directory.close(paired.id) }
        try await waitUntil(message: client.waitingForList) { client.hasSnapshot }
        XCTAssertTrue(client.offersHostAccounts)

        await client.watchHostAccounts()
        XCTAssertFalse(client.canEditHostSettings)
        let connectionNames = client.remoteConnections.connections.map { $0.name }
        let connectorNames = client.remoteConnectorCenter.connectors.map { $0.name }
        let claudeInstalled = client.remoteRuntimeSelections.remoteRuntimes?[.claudeCode]?.installed
        XCTAssertEqual(connectionNames, ["Work"])
        XCTAssertEqual(connectorNames, ["GitHub"])
        XCTAssertEqual(claudeInstalled, true)

        let denied = await client.performHostAccountMutation(.setHostAccount(harness: "claude-code", accountID: work.id))
        XCTAssertFalse(denied)
        XCTAssertNotNil(client.commandError)
        let hostSelectionBefore = connections.selection[.claudeCode]
        XCTAssertNil(hostSelectionBefore)

        try await stack.server.setPermission(.settings, allowed: true, for: try XCTUnwrap(client.host.deviceID))
        try await waitUntil { client.canEditHostSettings }

        let workChoice = try XCTUnwrap(client.remoteConnections.choices(for: [.claudeCode]).first { $0.id == work.id })
        client.remoteConnections.choose(workChoice)
        try await waitUntil {
            let hostSelection = connections.selection[.claudeCode]
            let clientSelection = client.remoteConnections.selection[.claudeCode]
            return hostSelection == work.id && clientSelection == work.id
        }

        client.remoteRuntimeSelections.onSelectRemoteRuntime?(.claudeCode, "install:1")
        try await waitUntil { runtimeSelections.isChosen(.claudeCode) }

        client.remoteConnectorCenter.setConnector(githubID, on: false)
        try await waitUntil { !hostConnectors.isOn(githubID) && !client.remoteConnectorCenter.isOn(githubID) }

        client.unwatchHostAccounts()
        await host.shutdown()
    }
}

/// A stand-in for Bonjour: the test says when the host is found and where.
@MainActor
private final class FakeDiscovery {
    private(set) var watched: [String] = []
    private var found: RemoteHostDiscovery.Found?

    var isWatching: Bool { found != nil }

    var discovery: RemoteHostDiscovery {
        RemoteHostDiscovery { [self] discoveryID, found in
            watched.append(discoveryID)
            self.found = found
            return { [self] in self.found = nil }
        }
    }

    func report(_ addresses: [String]) {
        found?(addresses)
    }
}

extension RemoteHostModel {
    /// What a wait for the host's list saw instead: the connection and why its last attempt failed, how often the list
    /// was asked for on it, and the host's last refusal of it.
    var waitingForList: String {
        let refusal = snapshotRefusal.map { "\($0.code.rawValue) (\($0.message))" } ?? "none"
        return "connection \(connection) (last failure: \(connectionFailure ?? "none")), list asked \(snapshotRequests) time(s), "
            + "last refusal \(refusal)"
    }
}
