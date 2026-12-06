#if DEBUG
import AppKit
import Darwin
import Foundation
import QuartzCore
import YardletAgentTools

enum PerfBenchFixture {
    static let argument = "--ui-fixture=perf"

    enum Scene: String, CaseIterable, Sendable {
        case launch
        case idleRunning = "idle-running"
        case streamClaude = "stream-claude"
        case streamCodex = "stream-codex"
        case codexHistory = "codex-history"
        case subagent
        case sidebar
        case browserTabs = "browser-tabs"
        case codexSwitch = "codex-switch"
        case memoryCycle = "memory-cycle"
        case composerInput = "composer-input"
        case home
        case conversationScroll = "conversation-scroll"
        case conversationJump = "conversation-jump"
        case simulatorScroll = "simulator-scroll"
    }

    static var isRequested: Bool { CommandLine.arguments.contains(argument) }
    static var scene: Scene? { value("ui-fixture-perf-scene").flatMap(Scene.init(rawValue:)) }
    static var directory: URL {
        value("ui-fixture-perf-dir").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.temporaryDirectory.appending(path: "yardlet-perf-bench", directoryHint: .isDirectory)
    }

    static let shownTaskID = UUID(uuidString: "0FA1B2C3-0000-4000-8000-00000000F001")!
    static let otherRunningTaskID = UUID(uuidString: "0FA1B2C3-0000-4000-8000-00000000F002")!
    static let claudeSessionID = "0fa1b2c3-0000-4000-8000-00000000c001"
    static let otherClaudeSessionID = "0fa1b2c3-0000-4000-8000-00000000c002"
    static let thirdRunningTaskID = UUID(uuidString: "0FA1B2C3-0000-4000-8000-00000000F003")!
    static let thirdClaudeSessionID = "0fa1b2c3-0000-4000-8000-00000000c003"
    static let codexThreadID = "perf-codex-thread"
    static let otherCodexThreadID = "perf-codex-other"
    static let switchTaskCount = 10
    static var cycleSeconds: Double {
        let value = Double(value("ui-fixture-perf-cycle-seconds") ?? "60") ?? 60
        return value.isFinite ? min(86_400, max(10, value)) : 60
    }
    static var cycleRestSeconds: Double {
        let seconds = Double(value("ui-fixture-perf-cycle-rest-seconds") ?? "15") ?? 15
        return seconds.isFinite ? min(3_600, max(15, seconds)) : 15
    }
    static var hangLogOverride: Bool? {
        switch value("ui-fixture-perf-hang-log") {
        case "on": true
        case "off": false
        default: nil
        }
    }
    static var eventPulseEnabled: Bool { !CommandLine.arguments.contains("--ui-fixture-perf-no-event-pulse") }
    static var picturesEnabled: Bool { CommandLine.arguments.contains("--ui-fixture-perf-pictures") }

    static func switchTaskID(_ index: Int) -> UUID {
        index == 0 ? shownTaskID : NameBasedUUID.make(namespace: shownTaskID, name: "switch|\(index)")
    }

    nonisolated(unsafe) static var scenarioBuiltAt: Date?
    nonisolated(unsafe) static var finishedLaunchingAt: Date?

    static func output(for scene: Scene) -> URL {
        directory.appending(path: "scenes/\(scene.rawValue)", directoryHint: .isDirectory)
    }

    static func applicationDidFinishLaunching() {
        guard isRequested, let scene else { return }
        finishedLaunchingAt = Date()
        let markers = output(for: scene).appending(path: "markers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try? Data().write(to: markers.appending(path: "launched"))
    }

    private static func value(_ name: String) -> String? {
        CommandLine.arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    static func scenario() -> VisualFixtureScenario {
        scenarioBuiltAt = Date()
        let scene = scene ?? .launch
        let fileManager = FileManager.default
        let names = ["parser", "web-app", "api", "design-system", "docs", "mobile", "infra", "data"]
        let projects = (0..<(scene == .sidebar || scene == .home ? 40 : names.count)).map { index in
            directory.appending(path: "projects/\(names[index % names.count])\(index < names.count ? "" : "-\(index / names.count)")",
                                directoryHint: .isDirectory)
        }
        for folder in projects {
            let git = folder.appending(path: ".git", directoryHint: .isDirectory)
            try? fileManager.createDirectory(at: git.appending(path: "refs/heads"), withIntermediateDirectories: true)
            try? fileManager.createDirectory(at: git.appending(path: "objects"), withIntermediateDirectories: true)
            try? Data("ref: refs/heads/bench\n".utf8).write(to: git.appending(path: "HEAD"))
            try? Data("[core]\nrepositoryformatversion = 0\nbare = false\n".utf8).write(to: git.appending(path: "config"))
        }
        let threads = directory.appending(path: "threads", directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: threads, withIntermediateDirectories: true)
        let codex = directory.appending(path: "bin/codex")
        let claude = directory.appending(path: "bin/claude")
        let none = URL(filePath: "/usr/bin/true")
        let now = Date()

        let backgroundCount = switch scene {
        case .sidebar, .home: 400
        case .launch: 200
        default: 40
        }
        let archivedCount = scene == .sidebar ? backgroundCount : 0
        func archivedID(_ index: Int) -> UUID { NameBasedUUID.make(namespace: shownTaskID, name: "archived|\(index)") }
        func backgroundID(_ index: Int) -> UUID { NameBasedUUID.make(namespace: shownTaskID, name: "background|\(index)") }
        var sessions: [SessionRecord] = (0..<backgroundCount).map { index in
            SessionRecord(
                id: backgroundID(index),
                harness: index.isMultiple(of: 3) ? .codex : .claudeCode, workspaceURL: projects[index % projects.count],
                runtimeExecutableURL: none, title: "Task \(index): " + titles[index % titles.count],
                titleOrigin: .automatic, status: .ready,
                createdAt: now.addingTimeInterval(-Double(index + 1) * 420 - 600),
                updatedAt: now.addingTimeInterval(-Double(index + 1) * 420),
                hasUnreadUpdate: index.isMultiple(of: 9), completionState: .completed,
                parentTaskID: archivedCount > 0 && index.isMultiple(of: 5) ? archivedID(index)
                    : (scene == .home && index % 4 == 3 ? backgroundID(index - 1) : nil))
        }
        let archived: [SessionRecord] = (0..<archivedCount).map { index in
            SessionRecord(
                id: archivedID(index), harness: index.isMultiple(of: 2) ? .codex : .claudeCode,
                workspaceURL: projects[index % projects.count], runtimeExecutableURL: none,
                title: "Archived \(index): " + titles[(index + 4) % titles.count], titleOrigin: .automatic, status: .ready,
                createdAt: now.addingTimeInterval(-Double(index + 1) * 3_600 - 86_400),
                updatedAt: now.addingTimeInterval(-Double(index + 1) * 3_600 - 80_000), completionState: .completed)
        }
        var transcripts: [UUID: [TranscriptEntry]] = [:]
        var savedCards: [UUID: [CodexPersistedTimelineItem]] = [:]

        func claudeTask(_ id: UUID, title: String, runtime: URL, sessionID: String, turns: Int,
                        links: Bool = false) -> SessionRecord {
            transcripts[id] = LongConversationFixture.claude(turns: turns, seed: "perf-\(id.uuidString.prefix(4))", links: links)
            return SessionRecord(id: id, harness: .claudeCode, workspaceURL: projects[0], runtimeExecutableURL: runtime,
                                 title: title, titleOrigin: .automatic, status: .ready, createdAt: now.addingTimeInterval(-3_600),
                                 updatedAt: now, providerSessionID: sessionID)
        }
        func codexTask(_ id: UUID, title: String, threadID: String, turns: [JSONValue]) -> SessionRecord {
            if let data = try? JSONEncoder().encode(turns) {
                try? data.write(to: threads.appending(path: "\(threadID).json"))
            }
            return SessionRecord(id: id, harness: .codex, workspaceURL: projects[0], runtimeExecutableURL: codex,
                                 title: title, titleOrigin: .automatic, status: .ready, createdAt: now.addingTimeInterval(-3_600),
                                 updatedAt: now, providerSessionID: threadID)
        }

        let shown: [SessionRecord]
        switch scene {
        case .launch:
            shown = [claudeTask(shownTaskID, title: "Fix the parser's empty input", runtime: none,
                                sessionID: claudeSessionID, turns: 60)]
        case .idleRunning:
            shown = [
                claudeTask(shownTaskID, title: "Fix the parser's empty input", runtime: claude,
                           sessionID: claudeSessionID, turns: 20),
                codexTask(otherRunningTaskID, title: "Tidy the lexer", threadID: otherCodexThreadID,
                          turns: (0..<10).map { LongConversationFixture.codexTurn($0) })
            ]
        case .streamClaude, .composerInput:
            shown = [
                claudeTask(shownTaskID, title: "Fix the parser's empty input", runtime: claude,
                           sessionID: claudeSessionID, turns: 60),
                claudeTask(otherRunningTaskID, title: "Tidy the lexer", runtime: none, sessionID: otherClaudeSessionID,
                           turns: 20)
            ]
        case .streamCodex:
            shown = [codexTask(shownTaskID, title: "Fix the parser's empty input", threadID: codexThreadID,
                               turns: (0..<60).map { LongConversationFixture.codexTurn($0) })]
        case .codexHistory:
            let turns = LongConversationFixture.codexCommandTurns([263, 237], outputLength: 5_000)
            savedCards[shownTaskID] = LongConversationFixture.savedCards(of: turns)
            shown = [codexTask(shownTaskID, title: "Build every module", threadID: codexThreadID, turns: turns)]
        case .subagent:
            shown = [claudeTask(shownTaskID, title: "Review the parser with a subagent", runtime: claude,
                                sessionID: claudeSessionID, turns: 20)]
        case .sidebar:
            shown = [codexTask(shownTaskID, title: "Fix the parser's empty input", threadID: codexThreadID,
                               turns: (0..<4).map { LongConversationFixture.codexTurn($0) })]
        case .conversationScroll, .conversationJump, .simulatorScroll:
            shown = [claudeTask(shownTaskID, title: "Fix the parser's empty input", runtime: claude,
                                sessionID: claudeSessionID, turns: 60, links: true)]
        case .browserTabs:
            shown = [claudeTask(shownTaskID, title: "Check the pages", runtime: none, sessionID: claudeSessionID, turns: 5)]
        case .home:
            shown = [
                claudeTask(shownTaskID, title: "Fix the parser's empty input", runtime: claude,
                           sessionID: claudeSessionID, turns: 20),
                claudeTask(otherRunningTaskID, title: "Tidy the lexer", runtime: claude,
                           sessionID: otherClaudeSessionID, turns: 20),
                claudeTask(thirdRunningTaskID, title: "Document the refunds endpoint", runtime: claude,
                           sessionID: thirdClaudeSessionID, turns: 20)
            ]
        case .codexSwitch, .memoryCycle:
            shown = (0..<switchTaskCount).map { index in
                let threadID = "\(codexThreadID)-\(index)"
                let turn = LongConversationFixture.streamedCodexTurn(id: "\(threadID)-turn", commands: 400, seconds: 400)
                savedCards[switchTaskID(index)] = LongConversationFixture.savedCards(of: [turn])
                return codexTask(switchTaskID(index), title: "Stream \(index): " + titles[index % titles.count],
                                 threadID: threadID, turns: [turn])
            }
        }
        sessions.insert(contentsOf: shown, at: 0)

        var scenario = VisualFixtureScenario(
            sessions: sessions, transcripts: transcripts, errors: [:], codexPresentation: [:], codexQueues: [:],
            codexCapabilities: [:], providerCapabilities: [:], providerUsage: [:], initialTaskSurface: nil,
            initialCodexCapabilitySection: nil, initialCodexHistoryQuery: nil, initialSettingsSection: nil,
            initialNotificationAuthorization: .authorized)
        scenario.projects = ProjectSnapshot(projects: projects.map { Project(name: $0.lastPathComponent, primaryRoot: $0) },
                                            didImportFolderPreferences: true)
        scenario.codexTimelineItems = savedCards
        scenario.archivedSessions = archived
        return scenario
    }

    private static let titles = [
        "look at the parser module", "fix the flaky checkout test", "document the refunds endpoint",
        "upgrade the Postgres driver", "check color tokens for contrast", "add a tooltip component",
        "rate-limit the search endpoint", "serve product images in AVIF", "split the settings sections"
    ]

    static func preferences() -> UserDefaults {
        let name = "NativeHarnessClient.PerfBench"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func timelineItemRepository() -> FileCodexTimelineItemRepository {
        let folder = directory.appending(path: "state/codex-timeline-items", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        return FileCodexTimelineItemRepository(directoryURL: folder)
    }

    @MainActor
    static func selectRuntimes(in selections: RuntimeSelectionStore) {
        selections.select(directory.appending(path: "bin/codex"), for: .codex)
        selections.select(directory.appending(path: "bin/claude"), for: .claudeCode)
    }

    @MainActor
    static func prepare(_ model: AppModel) {
        model.splits.activate(.session(shownTaskID))
        Task { try? await model.store.loadArchivedSessions() }
        EventCostLog.isEnabled = true
    }

    @MainActor private static var started = false

    @MainActor
    static func install(in model: AppModel) {
        guard isRequested, !started, let scene else { return }
        started = true
        guard !CommandLine.arguments.contains("--ui-fixture-perf-hold") else { return }
        let runner = PerfBenchRunner(model: model, scene: scene, output: output(for: scene))
        Task { @MainActor in await runner.run() }
    }
}

@MainActor
private final class PerfBenchRunner {
    let model: AppModel
    let scene: PerfBenchFixture.Scene
    let output: URL
    private var record: [String: Any] = [:]
    private var phases: [[String: Any]] = []
    private var problems: [String] = []
    private let steps = MainThreadSteps()
    private var window: NSWindow?

    init(model: AppModel, scene: PerfBenchFixture.Scene, output: URL) {
        self.model = model
        self.scene = scene
        self.output = output
    }

    func run() async {
        let installedAt = Date()
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? Data().write(to: output.appending(path: "markers/window"))
        note("window task")
        steps.start()
        record["scene"] = scene.rawValue
        record["pid"] = Int(getpid())
        record["diagnostics"] = ["hangLogEnabled": MainThreadHangLog.isEnabled, "memoryCensusEnabled": PerfMemoryCensus.isEnabled,
                                  "eventPulseEnabled": PerfBenchFixture.eventPulseEnabled,
                                  "picturesEnabled": PerfBenchFixture.picturesEnabled]
        let processStart = ProcessClock.startDate()
        guard await waitUntil(.seconds(20), { self.mainWindow() != nil }), let window = mainWindow() else {
            problems.append("no window")
            return finish()
        }
        self.window = window
        window.setContentSize(NSSize(width: 1440, height: 900))
        record["window"] = ["width": 1440, "height": 900]
        if let screen = NSScreen.main {
            record["screen"] = ["name": screen.localizedName, "maximumFramesPerSecond": screen.maximumFramesPerSecond,
                                "scale": screen.backingScaleFactor] as [String: Any]
        }

        window.contentView?.layoutSubtreeIfNeeded()
        let firstFrame = FrameProbe()
        firstFrame.start()
        _ = await waitUntil(.seconds(5), poll: .milliseconds(2)) { firstFrame.frames > 0 }
        let firstFrameAt = Date()
        firstFrame.stop()
        _ = await waitUntil(.seconds(30), poll: .milliseconds(50)) { self.steps.quiet(for: 1) }
        let settledAt = Date().addingTimeInterval(-1)
        var launch: [String: Any] = [
            "processStartToWindowMs": milliseconds(installedAt, since: processStart),
            "processStartToFirstFrameMs": milliseconds(firstFrameAt, since: processStart),
            "processStartToSettledMs": milliseconds(settledAt, since: processStart)
        ]
        if let built = PerfBenchFixture.scenarioBuiltAt {
            launch["processStartToModelMs"] = milliseconds(built, since: processStart)
        }
        if let launched = PerfBenchFixture.finishedLaunchingAt {
            launch["processStartToFinishedLaunchingMs"] = milliseconds(launched, since: processStart)
        }
        record["launch"] = launch
        note("launch measured")

        switch scene {
        case .launch:
            await phase("settled", seconds: 10)
        case .idleRunning:
            await phase("idle", seconds: 15)
            await send("perf hold", to: PerfBenchFixture.shownTaskID)
            await send("perf hold", to: PerfBenchFixture.otherRunningTaskID)
            let running = await waitUntil(.seconds(20)) {
                self.isRunning(PerfBenchFixture.shownTaskID) && self.isRunning(PerfBenchFixture.otherRunningTaskID)
            }
            if !running { problems.append("the tasks did not start running") }
            note("tasks running: \(running)")
            try? await Task.sleep(for: .seconds(3))
            await phase("idle-running", seconds: 15)
        case .streamClaude:
            await stream(into: PerfBenchFixture.shownTaskID, seconds: 20, streamingFor: 50)
            model.splits.activate(.session(PerfBenchFixture.otherRunningTaskID))
            try? await Task.sleep(for: .seconds(2))
            await phase("streaming-elsewhere", seconds: 10, frames: true)
        case .streamCodex:
            await stream(into: PerfBenchFixture.shownTaskID, seconds: 20)
        case .codexHistory:
            await stream(into: PerfBenchFixture.shownTaskID, seconds: 20) {
                let loaded = await self.waitUntil(.seconds(30)) { self.codexItems(PerfBenchFixture.shownTaskID) >= 500 }
                if !loaded {
                    self.problems.append("the saved thread did not load: \(self.codexItems(PerfBenchFixture.shownTaskID)) items")
                }
                self.note("saved thread loaded: \(loaded)")
            }
        case .subagent:
            await runSubagent()
        case .sidebar:
            await scrollSidebar()
        case .browserTabs:
            await openBrowserTabs()
        case .codexSwitch:
            await switchTasks()
        case .memoryCycle:
            await memoryCycles()
        case .composerInput:
            await composerInput()
        case .home:
            await homeViews()
        case .conversationScroll:
            await scrollConversation()
        case .conversationJump:
            await jumpConversation()
        case .simulatorScroll:
            await scrollBesideSimulator()
        }
        finish()
    }

    private func homeViews() async {
        UserDefaults.yardlet.set(NewTaskHomeView.projects.rawValue, forKey: NewTaskHomeView.key)
        defer { UserDefaults.yardlet.removeObject(forKey: NewTaskHomeView.key) }
        model.splits.activate(.home)
        let published = model.publicationCounts
        let streaming = [PerfBenchFixture.shownTaskID, PerfBenchFixture.otherRunningTaskID, PerfBenchFixture.thirdRunningTaskID]
        for task in streaming { await send("perf stream 60", to: task) }
        let started = await waitUntil(.seconds(20)) {
            self.model.publicationCounts.transcripts > published.transcripts + 30
        }
        if !started { problems.append("nothing streamed into the tasks") }
        note("streaming started: \(started)")
        try? await Task.sleep(for: .seconds(3))
        await phase("projects", seconds: 15, frames: true)
        UserDefaults.yardlet.set(NewTaskHomeView.now.rawValue, forKey: NewTaskHomeView.key)
        try? await Task.sleep(for: .seconds(10))
        await phase("desk", seconds: 15, frames: true)
    }

    private func stream(into task: UUID, seconds: Double, streamingFor: Int? = nil,
                        beforeMeasuring: (() async -> Void)? = nil) async {
        let published = model.publicationCounts
        await send("perf stream \(streamingFor ?? Int(seconds) + 20)", to: task)
        let started = await waitUntil(.seconds(20)) {
            let counts = self.model.publicationCounts
            return counts.transcripts + counts.codexStates > published.transcripts + published.codexStates + 10
        }
        if !started { problems.append("nothing streamed into the task") }
        note("streaming started: \(started)")
        await beforeMeasuring?()
        try? await Task.sleep(for: .seconds(3))
        await phase("streaming", seconds: seconds, frames: true)
    }

    private func runSubagent() async {
        await send("perf hold", to: PerfBenchFixture.shownTaskID)
        _ = await waitUntil(.seconds(20)) { self.isRunning(PerfBenchFixture.shownTaskID) }
        guard let task = model.store.sessions.first(where: { $0.id == PerfBenchFixture.shownTaskID }) else { return }
        let caller = SessionToolCaller(
            id: task.id, hostTaskID: task.id, harness: task.harness, workspaceURL: task.workspaceURL,
            roots: [task.workspaceURL], projectID: model.projects.project(for: task)?.id, title: task.title, agentDepth: 0,
            permission: .standard, deadline: .now + .seconds(600))
        note("run_agent")
        let answer = await model.runAgent(.object([
            "harness": .string("codex"), "prompt": .string("perf stream 45 400"), "background": .bool(true)
        ]), caller: caller)
        let text = answer.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: " ")
        note("run_agent answered: \(text.prefix(160))")
        if answer.isError { problems.append("run_agent: \(text.prefix(160))") }
        let started = await waitUntil(.seconds(30)) {
            (EventCostLog.summary()["agentRunState"] as? [String: Any])?["events"] as? Int ?? 0 > 50
        }
        if !started { problems.append("the subagent sent no states") }
        try? await Task.sleep(for: .seconds(3))
        await phase("streaming", seconds: 20, frames: true)
    }

    private func scrollSidebar() async {
        guard let window, let scroll = sidebarScrollView(in: window) else {
            problems.append("no sidebar scroll view")
            return
        }
        let bottom = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        record["sidebar"] = ["listHeight": scroll.documentView?.frame.height ?? 0, "visibleHeight": scroll.contentView.bounds.height]
        if bottom < 2_000 { problems.append("the sidebar scrolls only \(Int(bottom)) pt") }
        var offset: CGFloat = 0
        var direction: CGFloat = 1
        let move: (CADisplayLink) -> Void = { _ in
            offset += direction * 20
            if offset >= bottom { offset = bottom; direction = -1 }
            if offset <= 0 { offset = 0; direction = 1 }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        await phase("scroll", seconds: 10, frames: true, onFrame: move)
        let published = model.publicationCounts
        await send("perf stream 30", to: PerfBenchFixture.shownTaskID)
        let started = await waitUntil(.seconds(20)) { self.model.publicationCounts.codexStates > published.codexStates + 10 }
        if !started { problems.append("nothing streamed into the task") }
        try? await Task.sleep(for: .seconds(2))
        await phase("scroll-streaming", seconds: 10, frames: true, onFrame: move)
    }

    private func scrollConversation(simulator: PerfBenchSimulatorFrames? = nil) async {
        guard let window, let scroll = conversationScrollView(in: window) else {
            problems.append("no conversation scroll view")
            return
        }
        func metrics() -> (top: CGFloat, bottom: CGFloat) { Self.edges(of: scroll) }
        record["conversation"] = ["listHeight": scroll.documentView?.frame.height ?? 0,
                                  "visibleHeight": scroll.contentView.bounds.height]
        if metrics().top < 2_000 { problems.append("the conversation scrolls only \(Int(metrics().top)) pt") }
        var upward = true
        var reversals = 0
        var gesture: CGScrollPhase = .began
        var moved: CGFloat = 0
        var jumps = 0
        var farthestFromEnd: CGFloat = 0
        var nearestToTop = CGFloat.greatestFiniteMagnitude
        var lastTop: CGFloat?
        func traveled(from height: CGFloat) -> [String: Any] {
            ["movedPoints": Int(moved), "jumps": jumps, "reversals": reversals,
             "farthestFromEndPoints": Int(farthestFromEnd),
             "nearestToTopPoints": Self.points(nearestToTop),
             "listHeightStart": Int(height), "listHeightEnd": Int(scroll.documentView?.frame.height ?? 0)]
        }
        func resetTravel() {
            (moved, jumps, farthestFromEnd, nearestToTop, lastTop) = (0, 0, 0, .greatestFiniteMagnitude, nil)
        }
        let move: (CADisplayLink) -> Void = { _ in
            let edges = metrics()
            if let lastTop {
                let step = abs(edges.top - lastTop)
                if step > 100 { jumps += 1 } else { moved += step }
            }
            lastTop = edges.top
            farthestFromEnd = max(farthestFromEnd, edges.bottom)
            nearestToTop = min(nearestToTop, edges.top)
            if upward, edges.top <= 1 {
                upward = false
                reversals += 1
                Self.scrollWheel(scroll, by: 0, phase: .ended)
                gesture = .began
            } else if !upward, edges.bottom <= 1 {
                upward = true
                reversals += 1
                Self.scrollWheel(scroll, by: 0, phase: .ended)
                gesture = .began
            }
            Self.scrollWheel(scroll, by: upward ? 20 : -20, phase: gesture)
            gesture = .changed
        }
        let scrollHeight = scroll.documentView?.frame.height ?? 0
        if let simulator {
            await phase("scroll-still", seconds: 10, frames: true, onFrame: move)
            Self.scrollWheel(scroll, by: 0, phase: .ended)
            let still = traveled(from: scrollHeight)
            upward = true
            reversals = 0
            gesture = .began
            resetTravel()
            simulator.start()
            await phase("scroll", seconds: 10, frames: true, onFrame: move)
            simulator.stop()
            Self.scrollWheel(scroll, by: 0, phase: .ended)
            if moved < 2_000 { problems.append("the conversation scrolled only \(Int(moved)) pt (is the display asleep?)") }
            record["conversation"] = ["visibleHeight": scroll.contentView.bounds.height, "scroll-still": still,
                                      "scroll": traveled(from: scrollHeight)]
            record["simulator"] = simulator.record
            return
        }
        await phase("scroll", seconds: 10, frames: true, onFrame: move)
        Self.scrollWheel(scroll, by: 0, phase: .ended)
        let scrolled = traveled(from: scrollHeight)
        if moved < 2_000 { problems.append("the conversation scrolled only \(Int(moved)) pt (is the display asleep?)") }
        let published = model.publicationCounts
        await send("perf stream 30", to: PerfBenchFixture.shownTaskID)
        let started = await waitUntil(.seconds(20)) { self.model.publicationCounts.transcripts > published.transcripts + 10 }
        if !started { problems.append("nothing streamed into the task") }
        try? await Task.sleep(for: .seconds(2))
        upward = true
        reversals = 0
        gesture = .began
        resetTravel()
        let streamingHeight = scroll.documentView?.frame.height ?? 0
        await phase("scroll-streaming", seconds: 10, frames: true, onFrame: move)
        Self.scrollWheel(scroll, by: 0, phase: .ended)
        record["conversation"] = ["visibleHeight": scroll.contentView.bounds.height,
                                  "scroll": scrolled, "scroll-streaming": traveled(from: streamingHeight)]
    }

    private func scrollBesideSimulator() async {
        let device = PerfBenchSimulatorBackend.device
        model.simulators = SimulatorCenter(backends: [PerfBenchSimulatorBackend()])
        await model.simulators.setEnabled(true)
        let tab = UUID()
        _ = await model.simulators.attach(.iOSSimulator(udid: device.uuidString), to: PerfBenchFixture.shownTaskID,
                                          tab: tab, by: .person)
        MacSimulatorScreens.shared.attachWithoutHelper(.iOSSimulator(udid: device.uuidString),
                                                       screen: PerfBenchSimulatorBackend.screen,
                                                       toolchain: PerfBenchSimulatorBackend.toolchain)
        let workspace = model.taskWorkspaces.state(for: PerfBenchFixture.shownTaskID)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.simulatorTabID(tab),
                                                                    in: workspace.panels))
        let shown = await waitUntil(.seconds(20)) {
            self.window.flatMap(Self.simulatorScreen(in:))?.screenPixelSize != nil
        }
        guard shown, let view = window.flatMap(Self.simulatorScreen(in:)), let size = view.screenPixelSize,
              let frames = PerfBenchSimulatorFrames(display: view.frameDisplay, pixelWidth: size.width,
                                                    pixelHeight: size.height) else {
            problems.append("the Simulator tab did not show the device")
            return
        }
        try? await Task.sleep(for: .seconds(2))
        await scrollConversation(simulator: frames)
    }

    private static func simulatorScreen(in window: NSWindow) -> SimulatorScreenView? {
        func find(_ view: NSView) -> SimulatorScreenView? {
            if let screen = view as? SimulatorScreenView { return screen }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    private static func scrollWheel(_ scroll: NSScrollView, by points: Int32, phase: CGScrollPhase) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: points, wheel2: 0, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(points))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(points))
        if let window = scroll.window {
            let center = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            event.location = window.convertPoint(toScreen: center)
        }
        guard let wheel = NSEvent(cgEvent: event) else { return }
        scroll.scrollWheel(with: wheel)
    }

    private static func points(_ value: CGFloat) -> Int {
        value.isFinite && abs(value) < 1e9 ? Int(value) : -1
    }

    private static func edges(of scroll: NSScrollView) -> (top: CGFloat, bottom: CGFloat) {
        let visible = scroll.documentVisibleRect
        let height = scroll.documentView?.frame.height ?? 0
        let flipped = scroll.documentView?.isFlipped ?? true
        return flipped ? (visible.minY, height - visible.maxY) : (height - visible.maxY, visible.minY)
    }

    private enum ScrollKey: String {
        case pageUp, pageDown, home, end

        var isUpward: Bool { self == .home || self == .pageUp }
    }

    private func jumpConversation() async {
        guard let window, let scroll = conversationScrollView(in: window), let document = scroll.documentView else {
            problems.append("no conversation scroll view")
            return
        }
        let clip = scroll.contentView
        func height() -> CGFloat { document.frame.height }
        if Self.edges(of: scroll).top < 2_000 {
            problems.append("the conversation scrolls only \(Int(Self.edges(of: scroll).top)) pt")
        }
        func move(upward: Bool, by points: CGFloat) {
            var bounds = clip.bounds
            bounds.origin.y += upward == document.isFlipped ? -points : points
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
        var moved: CGFloat = 0
        var arrivals = 0
        var reversals = 0
        var nearestToTop = CGFloat.greatestFiniteMagnitude
        var nearestToEnd = CGFloat.greatestFiniteMagnitude
        var lastHeight: CGFloat?
        func observe(_ edges: (top: CGFloat, bottom: CGFloat)) {
            nearestToTop = min(nearestToTop, edges.top)
            nearestToEnd = min(nearestToEnd, edges.bottom)
            let height = height()
            if let lastHeight, lastHeight != height { arrivals += 1 }
            lastHeight = height
        }
        func traveled(from start: CGFloat) -> [String: Any] {
            ["movedPoints": Int(moved), "arrivals": arrivals, "reversals": reversals,
             "nearestToTopPoints": Self.points(nearestToTop),
             "nearestToEndPoints": Self.points(nearestToEnd),
             "listHeightStart": Int(start), "listHeightEnd": Int(height())]
        }
        func restart() {
            (moved, arrivals, reversals, lastHeight) = (0, 0, 0, nil)
            (nearestToTop, nearestToEnd) = (.greatestFiniteMagnitude, .greatestFiniteMagnitude)
        }
        let center = NotificationCenter.default

        let step = clip.bounds.height
        let regrabFrames = 15
        var upward = true
        var dragging = false
        var drags = 0
        var jumps = 0
        var waiting = 0
        var placed: CGFloat?
        let drag: (CADisplayLink) -> Void = { _ in
            let before = Self.edges(of: scroll)
            if let placed, abs(before.top - placed) > 0.5 { jumps += 1 }
            placed = before.top
            observe(before)
            if waiting > 0 { waiting -= 1; return }
            if dragging, upward ? before.top <= 0.5 : before.bottom <= 0.5 {
                center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
                dragging = false
                upward.toggle()
                reversals += 1
                waiting = regrabFrames
                return
            }
            if !dragging {
                center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                dragging = true
                drags += 1
            }
            move(upward: upward, by: step)
            center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            let after = Self.edges(of: scroll)
            moved += abs(after.top - before.top)
            placed = after.top
            observe(after)
        }
        let dragHeight = height()
        await phase("drag", seconds: 10, frames: true, onFrame: drag)
        if dragging { center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) }
        var dragged = traveled(from: dragHeight)
        dragged["drags"] = drags
        dragged["jumps"] = jumps
        dragged["stepPoints"] = Int(step)
        if moved < 2_000 { problems.append("the drag moved the conversation only \(Int(moved)) pt (is the display asleep?)") }
        if Self.points(nearestToTop) >= 0, nearestToTop > 1 || nearestToEnd > 1 {
            problems.append("the drag got no nearer than \(Self.points(nearestToTop)) pt to the top and \(Self.points(nearestToEnd)) pt to the end")
        }
        if height() <= dragHeight { problems.append("no earlier turns came in as the knob reached the top") }

        move(upward: false, by: height())
        try? await Task.sleep(for: .seconds(1))
        restart()
        let keyFrames = 5
        let pagesPerRun = 10
        var key = ScrollKey.pageUp
        var pagesLeft = pagesPerRun
        var frame = 0
        var unanswered = 0
        var lastTop: CGFloat?
        var press: (key: ScrollKey, top: CGFloat, height: CGFloat, atEdge: Bool, moved: Bool)?
        var presses: [ScrollKey: (calls: Int, moved: Int, atEdge: Int)] = [:]
        func settle() {
            guard let press else { return }
            presses[press.key, default: (0, 0, 0)].calls += 1
            if press.moved {
                presses[press.key, default: (0, 0, 0)].moved += 1
            } else if press.atEdge {
                presses[press.key, default: (0, 0, 0)].atEdge += 1
            }
        }
        func send(_ key: ScrollKey) -> Bool {
            switch key {
            case .pageUp: return document.tryToPerform(#selector(NSResponder.pageUp(_:)), with: nil)
            case .pageDown: return document.tryToPerform(#selector(NSResponder.pageDown(_:)), with: nil)
            case .home, .end:
                move(upward: key == .home, by: height())
                return true
            }
        }
        let keys: (CADisplayLink) -> Void = { _ in
            let edges = Self.edges(of: scroll)
            let height = height()
            if let lastTop, lastHeight == height { moved += abs(edges.top - lastTop) }
            lastTop = edges.top
            observe(edges)
            if var current = press, !current.moved {
                let top = edges.top - (height - current.height)
                if current.key.isUpward ? top < current.top - 1 : top > current.top + 1 {
                    current.moved = true
                    press = current
                }
            }
            frame += 1
            guard frame % keyFrames == 1 else { return }
            if press?.key == .home, edges.top <= 0.5 { reversals += 1 }
            if press?.key == .end, edges.bottom <= 0.5 { reversals += 1 }
            settle()
            press = (key, edges.top, height, key.isUpward ? edges.top <= 0.5 : edges.bottom <= 0.5, false)
            if !send(key) { unanswered += 1 }
            switch key {
            case .pageUp, .pageDown:
                pagesLeft -= 1
                if pagesLeft == 0 { (key, pagesLeft) = (key == .pageUp ? .home : .end, pagesPerRun) }
            case .home: key = .pageDown
            case .end: key = .pageUp
            }
        }
        var answering: NSResponder? = document
        while let responder = answering, !responder.responds(to: #selector(NSResponder.pageUp(_:))) {
            answering = responder.nextResponder
        }
        let keysHeight = height()
        await phase("keys", seconds: 10, frames: true, onFrame: keys)
        settle()
        var pressed = traveled(from: keysHeight)
        pressed["keyEveryFrames"] = keyFrames
        pressed["pagesPerRun"] = pagesPerRun
        pressed["pageKeysAnsweredBy"] = answering.map { NSStringFromClass(type(of: $0)) } ?? "nothing"
        pressed["keys"] = Dictionary(uniqueKeysWithValues: presses.map { key, count in
            (key.rawValue, ["calls": count.calls, "moved": count.moved, "atEdge": count.atEdge])
        })
        if unanswered > 0 {
            problems.append("nothing from the conversation's document up the responder chain answered \(unanswered) page keys")
        }
        if moved < 2_000 { problems.append("the keys moved the conversation only \(Int(moved)) pt") }
        if reversals < 2 { problems.append("the keys turned at the conversation's ends only \(reversals) times") }
        for key in [ScrollKey.pageUp, .pageDown, .home, .end] {
            let count = presses[key] ?? (0, 0, 0)
            let couldMove = count.calls - count.atEdge
            if count.calls == 0 || count.moved * 2 < couldMove {
                problems.append("\(key.rawValue) moved the conversation for \(count.moved) of \(couldMove) presses away from its edge")
            }
        }
        record["conversation"] = ["scrollView": NSStringFromClass(type(of: scroll)), "visibleHeight": clip.bounds.height,
                                  "drag": dragged, "keys": pressed]
    }

    private func openBrowserTabs() async {
        guard MacBrowserHost.isAvailable, let base = BrowserHostQAFixture.argument("ui-fixture-browser-url") else {
            problems.append("no browser engine in this build, or no page server")
            return
        }
        let workspace = model.taskWorkspaces.state(for: PerfBenchFixture.shownTaskID)
        var loaded = 0
        for page in ["", "second", "a11y", "large", "tall", "login"] {
            guard let key = workspace.openBrowserTab(address: base + page) else { break }
            let shown = await waitUntil(.seconds(20)) {
                guard let pane = BrowserHostPaneController.current else { return false }
                return pane.key == key && pane.hasTab && !pane.isLoading
            }
            if shown { loaded += 1 }
        }
        record["browser"] = ["pagesLoaded": loaded, "hostTabs": MacBrowserHost.shared.client.openTabCount]
        if loaded < 6 { problems.append("only \(loaded) of 6 pages loaded") }
        try? await Task.sleep(for: .seconds(3))
        await phase("tabs-shown", seconds: 15)
        NotificationCenter.default.post(name: BrowserHostQAFixture.closeBrowserPanel, object: nil)
        try? await Task.sleep(for: .seconds(3))
        await phase("tabs-hidden", seconds: 10)
    }

    private func switchTasks() async {
        let tasks = await loadSwitchTasks()
        var opened: [Double] = []
        var longest: [Double] = []
        await phase("switch", seconds: 30, driving: { deadline in
            var index = 0
            while ContinuousClock.now + .milliseconds(1_500) <= deadline {
                let busy = self.steps.busyMilliseconds
                let passes = self.steps.passCount
                self.model.splits.activate(.session(tasks[index % tasks.count]))
                try? await Task.sleep(for: .milliseconds(1_500))
                opened.append(self.steps.busyMilliseconds - busy)
                longest.append(self.steps.longestPass(since: passes))
                index += 1
            }
        })
        if var entry = phases.popLast() {
            entry["switches"] = ["count": opened.count, "busyMedianMs": round2(median(opened)),
                                 "busyMaxMs": round2(opened.max() ?? 0), "longestPassMedianMs": round2(median(longest)),
                                 "longestPassMaxMs": round2(longest.max() ?? 0)]
            phases.append(entry)
        }

        let rounds = 3
        await phase("stream-switch", seconds: Double(rounds * 40), driving: { deadline in
            var index = 0
            for round in 0..<rounds {
                for slot in 0..<3 { await self.send("perf stream 30", to: tasks[(round * 3 + slot) % tasks.count]) }
                let end = min(deadline, ContinuousClock.now + .seconds(40))
                while ContinuousClock.now + .seconds(2) <= end {
                    self.model.splits.activate(.session(tasks[index % tasks.count]))
                    index += 1
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        })
    }

    private func loadSwitchTasks() async -> [UUID] {
        let tasks = (0..<PerfBenchFixture.switchTaskCount).map(PerfBenchFixture.switchTaskID)
        for task in tasks { await send("perf stream 1", to: task) }
        let loaded = await waitUntil(.seconds(60)) {
            tasks.allSatisfy { self.codexItems($0) > 500 && !self.isRunning($0) }
        }
        if !loaded { problems.append("threads loaded: \(tasks.map(codexItems))") }
        for task in tasks {
            model.splits.activate(.session(task))
            try? await Task.sleep(for: .milliseconds(500))
        }
        note("threads loaded: \(tasks.map(codexItems))")
        try? await Task.sleep(for: .seconds(2))
        return tasks
    }

    private func memoryCycles() async {
        let tasks = await loadSwitchTasks()
        let pulse = PerfBenchFixture.eventPulseEnabled ? BenchEventPulse() : nil
        defer { pulse?.stop() }
        let itemsBefore = tasks.map(codexItems)
        var switches = 0
        var measuredFrom = ContinuousClock.now
        var memoryPoints: [[String: Double]] = []
        var objectPoints: [[String: Any]] = []
        let revisit: (ContinuousClock.Instant) async -> Void = { deadline in
            var index = 0
            while ContinuousClock.now + .seconds(1) <= deadline {
                self.model.splits.activate(.session(tasks[index % tasks.count]))
                try? await Task.sleep(for: .seconds(1))
                pulse?.post()
                index += 1
                switches += 1
                if switches.isMultiple(of: 30) {
                    let elapsed = (ContinuousClock.now - measuredFrom) / .seconds(1)
                    if PerfMemoryCensus.isEnabled {
                        objectPoints.append(["seconds": round2(elapsed), "objects": PerfMemoryCensus.snapshot()])
                    }
                    let footprint = ProcessClock.footprintMiB()
                    memoryPoints.append(["seconds": round2(elapsed), "footprintMiB": round2(footprint)])
                    self.note("memory cycle \(switches) revisits, \(round2(footprint)) MiB")
                }
            }
        }
        await phase("warm", seconds: 30, driving: revisit)
        model.splits.activate(.session(tasks[0]))
        try? await Task.sleep(for: .seconds(3))
        if let pulse {
            pulse.post()
            if !(await waitUntil(.seconds(2), poll: .milliseconds(10), { pulse.received == pulse.posted })) {
                problems.append("AppKit did not consume the baseline event pulse")
            }
            await Task.yield()
        }
        if PerfMemoryCensus.isEnabled { objectPoints = [["seconds": 0, "objects": PerfMemoryCensus.snapshot()]] }
        let baseline = ProcessClock.footprintMiB()
        switches = 0
        measuredFrom = ContinuousClock.now
        memoryPoints = [["seconds": 0, "footprintMiB": round2(baseline)]]
        await phase("revisit", seconds: PerfBenchFixture.cycleSeconds, driving: revisit)
        guard let revisitEnd = (phases.last?["memory"] as? [String: Double])?["footprintEndMiB"],
              let revisitSeconds = phases.last?["seconds"] as? Double else {
            problems.append("memory cycle has no final revisit reading"); return
        }
        memoryPoints.append(["seconds": round2(revisitSeconds), "footprintMiB": revisitEnd])
        model.splits.activate(.session(tasks[0]))
        await phase("recovered", seconds: PerfBenchFixture.cycleRestSeconds, driving: { _ in
            guard let pulse else { return }
            try? await Task.sleep(for: .seconds(1))
            pulse.post()
            if !(await self.waitUntil(.seconds(2), poll: .milliseconds(10), { pulse.received == pulse.posted })) {
                self.problems.append("AppKit did not consume the recovery event pulse")
            }
        })
        guard let recoveredEnd = (phases.last?["memory"] as? [String: Double])?["footprintEndMiB"] else {
            problems.append("memory cycle has no recovered reading"); return
        }
        let retained = recoveredEnd - baseline
        record["memoryCycle"] = ["seconds": PerfBenchFixture.cycleSeconds, "restSeconds": PerfBenchFixture.cycleRestSeconds, "samples": memoryPoints,
                                  "itemsPerTask": itemsBefore, "revisits": switches, "objects": objectPoints,
                                  "eventsPosted": pulse?.posted ?? 0, "eventsReceived": pulse?.received ?? 0] as [String: Any]
        if let pulse, pulse.posted != pulse.received { problems.append("unconsumed AppKit event pulses") }
        if let pulse, pulse.failedPosts > 0 { problems.append("AppKit event pulse creation failed") }
        if var entry = phases.popLast() {
            var memory = entry["memory"] as? [String: Double] ?? [:]
            memory["retainedGrowthMiB"] = round2(retained)
            entry["memory"] = memory
            entry["switches"] = ["completedCount": switches]
            phases.append(entry)
        }
        if itemsBefore != tasks.map(codexItems) { problems.append("history changed during the fixed working-set memory cycle") }
        if switches < 5 { problems.append("too few memory-cycle revisits") }
    }

    private func composerInput() async {
        guard let window, let content = window.contentView else { problems.append("no composer window"); return }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let field = all(content).compactMap({ $0 as? ComposerMarkdownTextView }).filter({
            let frame = $0.convert($0.bounds, to: nil)
            return frame.width > 300 && frame.minY < 400
        }).min(by: { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }),
              window.makeFirstResponder(field) else { problems.append("composer field could not take its window's first responder"); return }
        let before = model.publicationCounts.transcripts
        await send("perf stream 50", to: PerfBenchFixture.shownTaskID)
        let running = await waitUntil(.seconds(20)) { self.model.publicationCounts.transcripts > before + 10 }
        if !running { problems.append("composer scene did not start streaming"); return }
        try? await Task.sleep(for: .seconds(2))
        guard let editor = window.firstResponder as? NSTextView, editor.isEditable else {
            problems.append("composer field editor missing"); return
        }
        var queueTimes: [Double] = [], layoutTimes: [Double] = [], responseTimes: [Double] = []
        await phase("typing", seconds: 20, frames: true, driving: { deadline in
            while ContinuousClock.now + .milliseconds(200) <= deadline {
                let useMarkedText = queueTimes.count.isMultiple(of: 2)
                let costs = await withCheckedContinuation { (continuation: CheckedContinuation<(Double, Double, Double), Never>) in
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
                        let queued = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                        DispatchQueue.main.async {
                            let entered = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                            let range = editor.string.utf16.count > 300 ? NSRange(location: 0, length: editor.string.utf16.count)
                                : NSRange(location: editor.string.utf16.count, length: 0)
                            if useMarkedText {
                                editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
                                editor.insertText("한글 ", replacementRange: NSRange(location: NSNotFound, length: 0))
                            } else {
                                editor.insertText("edit ", replacementRange: range)
                            }
                            content.layoutSubtreeIfNeeded()
                            window.displayIfNeeded()
                            let finished = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                            continuation.resume(returning: (Double(entered - queued) / 1e6, Double(finished - entered) / 1e6,
                                                            Double(finished - queued) / 1e6))
                        }
                    }
                }
                queueTimes.append(costs.0); layoutTimes.append(costs.1); responseTimes.append(costs.2)
            }
        })
        if queueTimes.count < 20 || editor.string.isEmpty { problems.append("composer scene did not apply enough edits") }
        if model.composerDrafts.tasks.draft(for: PerfBenchFixture.shownTaskID).text != editor.string {
            problems.append("composer edits did not reach the task draft")
        }
        func percentile(_ values: [Double], _ fraction: Double) -> Double {
            let sorted = values.sorted()
            return sorted.isEmpty ? 0 : round2(sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))])
        }
        if var entry = phases.popLast() {
            if (entry["published"] as? [String: Int])?["transcripts"] ?? 0 <= 0 {
                problems.append("no transcript was published during composer edits")
            }
            entry["input"] = ["editCount": Double(queueTimes.count), "queueP95Ms": percentile(queueTimes, 0.95),
                              "layoutP95Ms": percentile(layoutTimes, 0.95), "responseMedianMs": percentile(responseTimes, 0.5),
                              "responseP95Ms": percentile(responseTimes, 0.95), "responseMaxMs": round2(responseTimes.max() ?? 0)]
            phases.append(entry)
        }
    }

    private static let countedBodies: [ViewBodyCensus.Body] = [
        .mainWindow, .taskSurface, .sessionRail, .composer, .sidebarRow,
        .conversationTimeline, .conversationTurn, .conversationRowLaidOut, .conversationTurnHosting,
        .conversationLayout, .conversationTurnPlaced
    ]

    private func phase(_ name: String, seconds: Double, frames: Bool = false,
                       onFrame: ((CADisplayLink) -> Void)? = nil,
                       driving: ((ContinuousClock.Instant) async -> Void)? = nil) async {
        let marker = "\(phases.count + 1)-\(name)"
        let markers = output.appending(path: "markers")
        try? JSONSerialization.data(withJSONObject: ["name": name, "seconds": seconds] as [String: Any])
            .write(to: markers.appending(path: "\(marker).ready"), options: .atomic)
        note("phase \(marker) ready")
        let sampled = await waitUntil(.seconds(10), poll: .milliseconds(10)) {
            FileManager.default.fileExists(atPath: markers.appending(path: "\(marker).go").path)
        }
        let probe = frames || onFrame != nil ? FrameProbe() : nil
        probe?.onFrame = onFrame
        let counts = model.publicationCounts
        let shownItems = shownItemCount()
        steps.reset()
        EventCostLog.reset()
        ViewBodyCensus.isEnabled = true
        ViewBodyCensus.reset()
        let objectsAtStart = PerfMemoryCensus.isEnabled ? PerfMemoryCensus.snapshot() : nil
        let started = ContinuousClock.now
        let cpu = ProcessClock.threadCPUSeconds()
        let footprint = ProcessClock.footprintMiB()
        probe?.start()
        await driving?(started + .seconds(seconds))
        if ContinuousClock.now < started + .seconds(seconds) { try? await Task.sleep(until: started + .seconds(seconds)) }
        probe?.stop()
        let elapsed = (ContinuousClock.now - started) / .seconds(1)
        let threadCPU = ProcessClock.threadCPUSeconds() - cpu
        let objectsAtEnd = PerfMemoryCensus.isEnabled ? PerfMemoryCensus.snapshot() : nil
        let footprintAtEnd = ProcessClock.footprintMiB()
        var entry: [String: Any] = [
            "name": name, "seconds": elapsed, "sampled": sampled,
            "mainThread": steps.summary(seconds: elapsed, cpuSeconds: threadCPU),
            "published": [
                "transcripts": model.publicationCounts.transcripts - counts.transcripts,
                "codexStates": model.publicationCounts.codexStates - counts.codexStates
            ],
            "shownTaskItems": ["before": shownItems, "after": shownItemCount()],
            "shownTaskRunning": isRunning(PerfBenchFixture.shownTaskID),
            "memory": ["footprintStartMiB": round2(footprint), "footprintEndMiB": round2(footprintAtEnd),
                       "footprintGrowthMiB": round2(footprintAtEnd - footprint)],
            "events": EventCostLog.summary(),
            "bodies": Dictionary(uniqueKeysWithValues: Self.countedBodies.map { ("\($0)Count", ViewBodyCensus[$0]) })
        ]
        if let probe { entry["frames"] = probe.summary(seconds: elapsed) }
        if let objectsAtStart, let objectsAtEnd { entry["objectsAtStart"] = objectsAtStart; entry["objectsAtEnd"] = objectsAtEnd }
        phases.append(entry)
        if PerfBenchFixture.picturesEnabled, let content = window?.contentView,
           let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appending(path: "\(marker).png"))
        }
        try? Data().write(to: markers.appending(path: "\(marker).done"))
    }

    private func finish() {
        note("finished; problems: \(problems.joined(separator: "; "))")
        record["phases"] = phases
        record["problems"] = problems
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output.appending(path: "scene.json"))
        }
        try? Data().write(to: output.appending(path: "markers/finished"))
        if MacBrowserHost.isAvailable { MacBrowserHost.shared.client.terminateHost() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            _exit(0)
        }
    }

    private func send(_ text: String, to task: UUID) async {
        guard let session = model.store.sessions.first(where: { $0.id == task }) else {
            problems.append("no task \(task)")
            return
        }
        note("send \(text) to \(session.title)")
        Task { [model] in await model.send(text, to: session) }
    }

    private func note(_ text: String) {
        let line = String(format: "%.3f ", Date().timeIntervalSince1970) + text + "\n"
        let file = output.appending(path: "progress.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    private func isRunning(_ task: UUID) -> Bool {
        model.store.sessions.first { $0.id == task }?.status == .running
    }

    private func codexItems(_ task: UUID) -> Int {
        model.codexPresentationBySessionID[task]?.thread?.turns.reduce(0) { $0 + $1.items.count } ?? 0
    }

    private func shownItemCount() -> Int {
        let task = PerfBenchFixture.shownTaskID
        if model.store.sessions.first(where: { $0.id == task })?.harness == .codex { return codexItems(task) }
        return model.transcriptBySessionID[task]?.count ?? 0
    }

    private func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.sheetParent == nil }
    }

    private func sidebarScrollView(in window: NSWindow) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(window.contentView ?? NSView()).filter { scroll in
            let frame = scroll.convert(scroll.bounds, to: nil)
            return frame.minX <= 120 && 120 <= frame.maxX && frame.width <= SidebarWidth.maximum + 1
        }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private func conversationScrollView(in window: NSWindow) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(window.contentView ?? NSView()).filter { scroll in
            scroll.convert(scroll.bounds, to: nil).minX > SidebarWidth.minimum && !scroll.isHidden
        }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private func waitUntil(_ timeout: Duration, poll: Duration = .milliseconds(50),
                           _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: poll)
        }
        return true
    }

    private func milliseconds(_ date: Date, since start: Date?) -> Double {
        guard let start else { return -1 }
        return (date.timeIntervalSince(start) * 1000).rounded()
    }
}

@MainActor
private final class BenchEventPulse {
    private static let subtype: Int16 = 0x594C
    private var monitor: Any?
    private(set) var posted = 0
    private(set) var received = 0
    private(set) var failedPosts = 0

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { [weak self] event in
            MainActor.assumeIsolated {
                if event.subtype.rawValue == Self.subtype { self?.received += 1 }
            }
            return event
        }
    }

    func post() {
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                            context: nil, subtype: Self.subtype, data1: posted + 1, data2: 0) else {
            failedPosts += 1
            return
        }
        posted += 1
        NSApp.postEvent(event, atStart: false)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

@MainActor
private final class MainThreadSteps {
    private var observers: [CFRunLoopObserver] = []
    private var wokeAt: UInt64 = 0
    private var durations: [Double] = []
    private var lastLongStepAt: UInt64 = 0
    private let startedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

    func start() {
        let woke = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.wokeAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
        }
        let sleeps = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.passEnded() }
        }
        for observer in [woke, sleeps].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
    }

    private func passEnded() {
        guard wokeAt > 0 else { return }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let milliseconds = Double(now - wokeAt) / 1_000_000
        durations.append(milliseconds)
        if milliseconds > 16 { lastLongStepAt = now }
        wokeAt = 0
    }

    func quiet(for seconds: Double) -> Bool {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let window = UInt64(seconds * 1_000_000_000)
        return now - startedAt >= window && now - max(lastLongStepAt, startedAt) >= window
    }

    func reset() {
        durations.removeAll(keepingCapacity: true)
    }

    var passCount: Int { durations.count }
    var busyMilliseconds: Double {
        durations.reduce(0, +) + (wokeAt > 0 ? Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - wokeAt) / 1_000_000 : 0)
    }

    func longestPass(since count: Int) -> Double { durations.dropFirst(count).max() ?? 0 }

    func summary(seconds: Double, cpuSeconds: Double) -> [String: Any] {
        let sorted = durations.sorted()
        func percentile(_ fraction: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
        }
        let busy = durations.reduce(0, +)
        return [
            "passes": sorted.count,
            "passesPerSecond": round2(Double(sorted.count) / max(seconds, 0.001)),
            "passMedianMs": round2(percentile(0.5)), "passP95Ms": round2(percentile(0.95)),
            "passMaxMs": round2(sorted.last ?? 0),
            "passesOver16MsCount": sorted.filter { $0 > 16 }.count, "passesOver50MsCount": sorted.filter { $0 > 50 }.count,
            "busyPercent": round2(busy / (seconds * 1000) * 100),
            "cpuPercent": round2(cpuSeconds / max(seconds, 0.001) * 100)
        ]
    }
}

@MainActor
private final class FrameProbe: NSObject {
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var lateness: [Double] = []
    private(set) var frames = 0
    private var missed = 0
    private var longestGap: Double = 0
    var onFrame: ((CADisplayLink) -> Void)?

    func start() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        frames += 1
        if let lastTimestamp {
            let gap = link.timestamp - lastTimestamp
            longestGap = max(longestGap, gap)
            missed += max(0, Int((gap * 60).rounded()) - 1)
        }
        lastTimestamp = link.timestamp
        lateness.append(max(0, now - link.timestamp) * 1000)
        onFrame?(link)
    }

    func summary(seconds: Double) -> [String: Any] {
        let sorted = lateness.sorted()
        func percentile(_ fraction: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
        }
        let expected = max(1, frames + missed)
        return [
            "frames": frames, "missed": missed,
            "missedPercent": round2(Double(missed) / Double(expected) * 100),
            "latenessMedianMs": round2(percentile(0.5)), "latenessP95Ms": round2(percentile(0.95)),
            "longestGapMs": round2(longestGap * 1000)
        ]
    }
}

private func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }

private func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
}

private enum ProcessClock {
    static func startDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    static func threadCPUSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    static func footprintMiB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}
#endif
