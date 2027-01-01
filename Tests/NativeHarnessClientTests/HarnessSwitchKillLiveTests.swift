import Darwin
import Foundation
import XCTest
@testable import NativeHarnessClient

final class HarnessSwitchKillLiveTests: XCTestCase {
    private enum Moment: String, CaseIterable {
        case beforeSend
        case rightAfterSend
        case onceSaved
        case afterTurn
    }

    private struct Outcome {
        let moment: Moment
        let verdict: SwitchDeliveryVerdict
        let copiesBeforeResend: Int
        let copiesAfter: Int
        let resent: Bool
    }

    private var created: [(HarnessKind, String)] = []
    private var root: URL!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["NHC_SWITCH_KILL_LIVE"] == "1" else {
            throw XCTSkip("Set NHC_SWITCH_KILL_LIVE=1 to kill real provider processes in the middle of a send")
        }
        root = URL(filePath: "/private/tmp/yardlet-switch-kill-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        guard let root else { return }
        Self.kill(Self.descendants())
        let ids = created
        print("NHC_SWITCH_KILL_CREATED \(ids.map { "\($0.0.rawValue)=\($0.1)" })")
        try? FileManager.default.removeItem(at: root)
    }

    func testClaudeCode() async throws { try await run(.claudeCode, binary: "claude") }
    func testCodex() async throws { try await run(.codex, binary: "codex") }
    func testAntigravity() async throws { try await run(.antigravityCLI, binary: "agy") }

    private func run(_ harness: HarnessKind, binary: String) async throws {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .map { URL(filePath: String($0)).appending(path: binary) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
        guard let executable = path else { throw XCTSkip("\(binary) is not on PATH") }
        var outcomes: [Outcome] = []
        for moment in Moment.allCases {
            outcomes.append(try await scenario(harness, executable: executable, moment: moment))
        }
        for outcome in outcomes {
            print("NHC_SWITCH_KILL \(harness.rawValue) \(outcome.moment.rawValue) verdict=\(outcome.verdict.rawValue) "
                  + "copiesBeforeResend=\(outcome.copiesBeforeResend) resent=\(outcome.resent) copiesAfter=\(outcome.copiesAfter)")
            XCTAssertEqual(outcome.copiesAfter, 1, "\(harness) \(outcome.moment)")
            XCTAssertEqual(outcome.verdict == .notDelivered, outcome.copiesBeforeResend == 0, "\(harness) \(outcome.moment)")
            XCTAssertNotEqual(outcome.verdict, .uncertain, "\(harness) \(outcome.moment)")
        }
        XCTAssertEqual(outcomes.first?.verdict, .notDelivered)
        XCTAssertEqual(outcomes.last?.verdict, .replied)
    }

    private func adapter(_ harness: HarnessKind, _ executable: URL) -> any HarnessAdapter {
        switch harness {
        case .claudeCode: ClaudeAdapter(executableURL: executable)
        case .codex: CodexAdapter(executableURL: executable)
        default: ACPAdapter(kind: harness, executableURL: executable,
                            launchArguments: ACPLaunchConfiguration.arguments(for: harness, connection: nil),
                            conversationStore: .live)
        }
    }

    private func scenario(_ harness: HarnessKind, executable: URL, moment: Moment) async throws -> Outcome {
        let workspace = root.appending(path: "\(harness.rawValue)-\(moment.rawValue)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let marker = "ref-\(UUID().uuidString.prefix(8).lowercased())"
        let context = YardletContextEnvelope(source: HarnessSwitchContext.source, sections: [
            .init(id: "handoff", title: "The conversation so far", body: "The person asked for short answers.")])
        let text = context.text + "\n\nReply with only the word pong. (\(marker))"
        let before = Self.descendants()
        let live = adapter(harness, executable)
        let handle = try await live.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: workspace, initialPrompt: nil))
        let sessionID = try XCTUnwrap(handle.providerSessionID)
        created.append((harness, sessionID))

        let record0 = SessionRecord(harness: harness == .claudeCode ? .codex : .claudeCode, workspaceURL: workspace,
                                    runtimeExecutableURL: executable, title: "Kill", providerSessionID: "origin")
        var record = record0
        var chain = TaskSessionChain.starting(from: record, device: TaskSessionChain.thisDevice, at: Date())
        _ = try chain.prepareSwitch(
            to: HarnessSwitchTarget(harness: harness, runtimeExecutableURL: executable), workspaceURL: workspace,
            options: nil, boundary: .start, context: "", device: TaskSessionChain.thisDevice, originContext: nil, at: Date())
        let send = PendingSwitchSend(
            targetHarness: harness, targetProviderSessionID: sessionID,
            targetStorageLocation: TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: executable,
                                                       workspaceURL: workspace),
            clientMessageUUID: UUID().uuidString.lowercased(), promptFingerprint: SwitchDeliveryCheck.fingerprint(text),
            startedAt: Date(), receivedFirstReply: false, messageText: text)
        chain.markSent(send)
        chain.noteTargetSession(sessionID)
        record.sessionChain = chain
        let database = workspace.appending(path: "sessions.sqlite3")
        try await SQLiteSessionRepository(databaseURL: database).upsert(record)

        if moment != .beforeSend {
            let events = await live.events(for: handle)
            var input = HarnessUserInput(text: text)
            input.clientMessageID = send.clientMessageUUID
            try await live.send(input, to: handle)
            if moment == .onceSaved {
                try await waitUntil(timeout: .seconds(60)) {
                    try await copies(of: marker, harness: harness, sessionID: sessionID, executable: executable) > 0
                }
            }
            if moment == .afterTurn {
                for await event in events {
                    if case .turnCompleted = event.payload { break }
                    if case .turnStopped = event.payload { break }
                    if case .error(_, false, _) = event.payload { break }
                }
            }
        }
        let killed = Self.descendants().subtracting(before)
        Self.kill(killed)
        try await waitUntil { Self.descendants().isDisjoint(with: killed) }

        let restored = try await SQLiteSessionRepository(databaseURL: database).loadSessions()
        let journal = try XCTUnwrap(restored.first?.sessionChain?.pending?.send)
        let verdict = await probe(harness, executable).verdict(of: journal, sessionID: sessionID)
        let copiesBeforeResend = try await copies(of: marker, harness: harness, sessionID: sessionID, executable: executable)
        var resent = false
        if verdict == .notDelivered {
            resent = true
            let again = adapter(harness, executable)
            let fresh = try await again.createSession(CreateHarnessSessionRequest(
                localSessionID: UUID(), workspaceURL: workspace, initialPrompt: nil))
            let events = await again.events(for: fresh)
            try await again.send(HarnessUserInput(text: text), to: fresh)
            for await event in events {
                if case .turnCompleted = event.payload { break }
                if case .turnStopped = event.payload { break }
            }
            let freshID = try XCTUnwrap(fresh.providerSessionID)
            created.append((harness, freshID))
            await again.close(fresh)
            let after = try await copies(of: marker, harness: harness, sessionID: sessionID, executable: executable)
                + copies(of: marker, harness: harness, sessionID: freshID, executable: executable)
            return Outcome(moment: moment, verdict: verdict, copiesBeforeResend: copiesBeforeResend, copiesAfter: after,
                           resent: resent)
        }
        let after = try await copies(of: marker, harness: harness, sessionID: sessionID, executable: executable)
        return Outcome(moment: moment, verdict: verdict, copiesBeforeResend: copiesBeforeResend, copiesAfter: after,
                       resent: resent)
    }

    private func probe(_ harness: HarnessKind, _ executable: URL) -> SwitchDeliveryProbe {
        SwitchDeliveryProbe(
            claude: harness == .claudeCode ? ClaudeSubagentTranscriptReader(
                configDirectory: ClaudeSubagentTranscriptReader.configDirectory(connection: nil)) : nil,
            codex: harness == .codex ? CodexAdapter(executableURL: executable) : nil,
            antigravity: .live)
    }

    private func copies(of marker: String, harness: HarnessKind, sessionID: String, executable: URL) async throws -> Int {
        switch harness {
        case .claudeCode:
            let projects = ClaudeSubagentTranscriptReader.configDirectory(connection: nil).appending(path: "projects")
            guard let file = Self.file(under: projects, named: "\(sessionID).jsonl") else { return 0 }
            return Self.lines(in: file, containing: marker) { $0.contains(#""type":"user""#) }
        case .codex:
            let sessions = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/sessions")
            guard let file = Self.file(under: sessions, named: sessionID) else { return 0 }
            return Self.lines(in: file, containing: marker) {
                $0.contains(#""type":"response_item""#) && $0.contains(#""role":"user""#)
            }
        default:
            guard AntigravityConversationStore.live.transcriptURL(conversationID: sessionID) != nil else { return 0 }
            let read = try AntigravityConversationStore.live.readTranscript(conversationID: sessionID)
            return read.entries.filter { entry in
                if case let .user(text, _) = entry.content { return text.contains(marker) }
                return false
            }.count
        }
    }

    private static func lines(in file: URL, containing marker: String, where keep: (String) -> Bool) -> Int {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").filter { $0.contains(marker) && keep(String($0)) }.count
    }

    private static func file(under folder: URL, named part: String) -> URL? {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if file.lastPathComponent.contains(part), file.pathExtension == "jsonl" { return file }
        }
        return nil
    }

    private static func descendants() -> Set<pid_t> {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,ppid="]
        let output = Pipe()
        process.standardOutput = output
        try? process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var children: [pid_t: [pid_t]] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ").compactMap { pid_t($0) }
            if parts.count == 2 { children[parts[1], default: []].append(parts[0]) }
        }
        var found: Set<pid_t> = []
        var queue = [getpid()]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where found.insert(child).inserted { queue.append(child) }
        }
        return found
    }

    private static func kill(_ pids: Set<pid_t>) {
        for pid in pids { Darwin.kill(pid, SIGKILL) }
    }
}
