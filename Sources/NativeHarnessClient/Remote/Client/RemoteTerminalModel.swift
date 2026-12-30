import Foundation
import Observation
import YardletRemote

@MainActor @Observable
final class RemoteTerminalModel {
    @ObservationIgnored weak var model: RemoteHostModel?
    @ObservationIgnored private var streams: [UUID: RemoteTerminalStream] = [:]
    @ObservationIgnored private var byTerminalID: [String: RemoteTerminalStream] = [:]
    @ObservationIgnored var workspaces: [String: TaskWorkspaceState] = [:]
    @ObservationIgnored private var openedTasks: Set<String> = []
    @ObservationIgnored private var resuming: [String: Int] = [:]
    @ObservationIgnored private var closing: [(taskID: String, terminalID: String)] = []
    @ObservationIgnored fileprivate var pace = RemoteTerminalPace()

    var keepsTerminals: Bool { model?.offersTerminalReattach == true }

    func makeStream(taskID: String) -> RemoteTerminalStream {
        let stream = RemoteTerminalStream(owner: self, taskID: taskID)
        if openedTasks.insert(taskID).inserted {
            stream.resumes = true
            stream.opensKeptTabs = true
        } else if let left = resuming[taskID], left > 0 {
            resuming[taskID] = left - 1
            stream.resumes = true
        }
        streams[stream.id] = stream
        return stream
    }

    func track(_ stream: RemoteTerminalStream) { streams[stream.id] = stream }
    func release(_ stream: RemoteTerminalStream) { streams[stream.id] = nil }
    func register(_ stream: RemoteTerminalStream, terminalID: String) { byTerminalID[terminalID] = stream }
    func unregister(_ terminalID: String?) { if let terminalID { byTerminalID[terminalID] = nil } }

    func receive(_ event: RemoteEvent) {
        guard let id = event.terminalId, let stream = byTerminalID[id], stream.taskID == event.taskId else { return }
        stream.receive(event)
    }

    func resumeKept(_ count: Int, taskID: String) {
        guard count > 0, let workspace = workspaces[taskID], let shown = workspace.shownTerminal else { return }
        let count = min(count, RemoteProtocol.maxTerminalsPerConnection - 1)
        resuming[taskID, default: 0] += count
        for _ in 0..<count {
            workspace.openTerminalTab(in: shown.workspaceURL, launch: .userLoginShell(), taskID: nil).start()
        }
        resuming[taskID] = nil
        workspace.showTerminalTab(shown)
    }

    func disconnected(final: Bool) {
        for stream in Array(streams.values) { stream.disconnected(waits: !final && keepsTerminals) }
    }

    func closeWhenConnected(taskID: String, terminalID: String) { closing.append((taskID, terminalID)) }

    func connected() {
        if let model {
            for kept in closing { model.requestInOrder(.closeTerminal(taskID: kept.taskID, terminalID: kept.terminalID)) }
        }
        closing.removeAll()
        let waiting = streams.values.filter(\.waitsForConnection).sorted { ($0.terminalID == nil ? 1 : 0) < ($1.terminalID == nil ? 1 : 0) }
        for stream in waiting { stream.reconnect() }
    }

    func removeTasks(_ ids: [String]) {
        for id in ids { workspaces.removeValue(forKey: id)?.endTerminal() }
    }

    func close() {
        if keepsTerminals { for stream in Array(streams.values) { stream.leave() } }
        for workspace in workspaces.values { workspace.endTerminal() }
        workspaces.removeAll()
        for stream in Array(streams.values) { stream.stop() }
        streams.removeAll()
        byTerminalID.removeAll()
        openedTasks.removeAll()
        closing.removeAll()
    }
}

@MainActor @Observable
final class RemoteTerminalStream {
    enum Phase: Equatable { case stopped, opening, running, ended, failed(String) }
    let id = UUID()
    let taskID: String
    private(set) var terminalID: String?
    private(set) var phase: Phase = .stopped
    private(set) var isShortlyAway = false
    private(set) var foreground: RemoteTerminalStatus?
    private(set) var workspaceURL: URL?
    private(set) var closeReason: String?
    @ObservationIgnored weak var owner: RemoteTerminalModel?
    @ObservationIgnored var onOutput: ((Data) -> Void)?
    @ObservationIgnored var onResize: ((_ columns: Int, _ rows: Int) -> Void)?
    @ObservationIgnored var onReady: (() -> Void)?
    @ObservationIgnored var onExit: ((Int32?) -> Void)?
    @ObservationIgnored var resumes = false
    @ObservationIgnored var opensKeptTabs = false
    @ObservationIgnored private(set) var keepsRunning = false
    @ObservationIgnored private(set) var waitsForConnection = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var columns = 80
    @ObservationIgnored private var rows = 24
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var acknowledgement: Task<Void, Never>?
    @ObservationIgnored private var absence: Task<Void, Never>?
    @ObservationIgnored private var outbox = RemoteTerminalOutbox()
    @ObservationIgnored private var sizeWaits = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var staleTyping: Task<Void, Never>?
    @ObservationIgnored private(set) var keepsTyping = true
    @ObservationIgnored private var unanswered = 0
    @ObservationIgnored var typingPause: Duration = .seconds(1)
    @ObservationIgnored private var lastDropped: ContinuousClock.Instant?

    init(owner: RemoteTerminalModel?, taskID: String) { self.owner = owner; self.taskID = taskID }

    func start() {
        guard phase != .opening, phase != .running else { return }
        guard let model = owner?.model, model.isConnected else { fail(RemoteError(.unavailable)); return }
        keepsTyping = true
        lastDropped = nil
        open(on: model)
    }

    private func open(on model: RemoteHostModel) {
        owner?.track(self)
        owner?.pace.note()
        unanswered = 0
        generation += 1
        let current = generation
        let taskID = self.taskID
        let keeps = owner?.keepsTerminals == true
        let attaching = keeps ? terminalID : nil
        let resuming = keeps && attaching == nil && resumes
        let opensKeptTabs = resuming && self.opensKeptTabs
        resumes = false
        self.opensKeptTabs = false
        keepsRunning = keeps
        waitsForConnection = false
        phase = .opening
        model.requestInOrder(.openTerminal(taskID: taskID, columns: columns, rows: rows, keepRunning: keeps,
                                           terminalID: attaching, resume: resuming)) { [weak self, weak model] response in
            guard let self, current == self.generation else {
                if let id = response.terminalId { model?.requestInOrder(.closeTerminal(taskID: taskID, terminalID: id)) }
                return
            }
            if attaching != nil, !response.ok, response.error?.code == .notFound {
                self.terminalID = nil
                self.phase = .ended
                self.forgetTyping()
                self.owner?.release(self)
                self.onExit?(nil)
                return
            }
            guard response.ok, let id = response.terminalId else { self.terminalID = nil; self.fail(response.error); return }
            self.terminalID = id
            self.owner?.register(self, terminalID: id)
            self.sequence = 0
            self.keepsTyping = true
            self.phase = .running
            self.sendSize()
            if attaching == nil { self.onReady?() }
            Task { [weak self] in _ = await self?.readForeground() }
            if opensKeptTabs, let more = response.detachedTerminals { self.owner?.resumeKept(more, taskID: taskID) }
        }
    }

    func send(_ data: Data, isTyped: Bool = true) {
        switch phase {
        case .running where !followsDropped:
            foreground = nil
            outbox.add(data)
            sendWaiting()
        case .opening where keepsTyping && outbox.count + data.count <= RemoteTerminalOutbox.mostWhileOpening:
            outbox.add(data)
        case .running where isTyped:
            lastDropped = .now
        case .opening where isTyped:
            dropTyping()
        default:
            break
        }
    }

    private var followsDropped: Bool { lastDropped.map { $0.duration(to: .now) < typingPause } ?? false }

    private func sendWaiting() {
        while pause == nil, phase == .running, sizeWaits || !outbox.isEmpty, let terminalID, let owner, let model = owner.model {
            guard owner.pace.take() else { return rest(for: Self.paceStep) }
            let current = generation
            if sizeWaits {
                sizeWaits = false
                model.requestInOrder(.terminalResize(taskID: taskID, terminalID: terminalID, columns: columns, rows: rows)) {
                    [weak self] response in
                    guard let self, self.generation == current, Self.goesAgain(response) else { return }
                    self.sizeWaits = true
                    self.rest(for: Self.refusalRest)
                }
            } else if let piece = outbox.take() {
                unanswered += 1
                model.requestInOrder(.terminalInput(taskID: taskID, terminalID: terminalID, data: piece.bytes)) {
                    [weak self] response in
                    guard let self, self.generation == current else { return }
                    self.unanswered -= 1
                    guard self.phase == .running, !response.ok else { return }
                    guard Self.goesAgain(response) else { return self.fail(response.error) }
                    self.outbox.giveBack(piece)
                    self.rest(for: Self.refusalRest)
                }
            }
        }
    }

    private static let paceStep = Duration.milliseconds(25)
    private static let refusalRest = Duration.milliseconds(100)

    private static func goesAgain(_ response: RemoteResponse) -> Bool {
        response.error?.code == .rateLimited || response.error == RemoteHostModel.notConnected
    }

    private func rest(for duration: Duration) {
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.pause = nil
            self.sendWaiting()
        }
    }

    private func stopResting() {
        pause?.cancel()
        pause = nil
    }

    private func forgetTyping() {
        stopResting()
        outbox.clear()
        sizeWaits = false
    }

    private func dropTyping() {
        keepsTyping = false
        lastDropped = .now
        forgetTyping()
    }

    func readForeground() async -> RemoteTerminalStatus? {
        guard phase == .running, let terminalID, let model = owner?.model else { return nil }
        let current = generation
        owner?.pace.note()
        let response = await model.response(to: .terminalStatus(taskID: taskID, terminalID: terminalID))
        guard current == generation, phase == .running, response.ok,
              let atPrompt = response.isAtPrompt, let runningProgram = response.isRunningProgram else {
            foreground = nil
            return nil
        }
        if let root = response.workspaceRoot, root.hasPrefix("/") { workspaceURL = URL(filePath: root) }
        let state = RemoteTerminalStatus(isAtPrompt: atPrompt, isRunningProgram: runningProgram, workspaceRoot: response.workspaceRoot)
        foreground = state
        return state
    }

    func resize(columns: Int, rows: Int) {
        let columns = max(2, min(columns, 500)), rows = max(2, min(rows, 300))
        guard self.columns != columns || self.rows != rows else { return }
        self.columns = columns; self.rows = rows
        sendSize()
    }

    private func sendSize() {
        guard phase == .running else { return }
        sizeWaits = true
        sendWaiting()
    }

    private func acknowledge(_ sequence: Int, terminalID: String) {
        acknowledgement?.cancel()
        acknowledgement = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .running, self.terminalID == terminalID,
                      self.sequence == sequence, let model = self.owner?.model else { return }
                let response: RemoteResponse = await withCheckedContinuation { continuation in
                    model.requestInOrder(.terminalOutputAck(taskID: self.taskID, terminalID: terminalID, sequence: sequence)) {
                        continuation.resume(returning: $0)
                    }
                }
                guard !Task.isCancelled, self.phase == .running, self.terminalID == terminalID else { return }
                if response.ok { return }
                guard Self.goesAgain(response) else { self.fail(response.error); return }
                try? await Task.sleep(for: Self.refusalRest)
            }
        }
    }

    func stop() {
        let wasActive = phase == .opening || phase == .running
        generation += 1
        acknowledgement?.cancel()
        forgetTyping()
        if let terminalID {
            if waitsForConnection { owner?.closeWhenConnected(taskID: taskID, terminalID: terminalID) }
            else { owner?.model?.requestInOrder(.closeTerminal(taskID: taskID, terminalID: terminalID)) }
        }
        waitsForConnection = false
        owner?.unregister(terminalID)
        owner?.release(self)
        terminalID = nil
        foreground = nil
        phase = .stopped
        if wasActive { onExit?(nil) }
    }

    private func goShortlyAway() {
        guard phase == .running else { return }
        absence?.cancel()
        isShortlyAway = true
        absence = Task { [weak self] in
            try? await Task.sleep(for: RemoteHostModel.behindGrace)
            guard !Task.isCancelled else { return }
            self?.isShortlyAway = false
        }
    }

    private func dropTypingLater() {
        staleTyping?.cancel()
        guard let grace = owner?.model?.awayGrace else { return }
        staleTyping = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, self.waitsForConnection else { return }
            if self.keepsTyping, !self.outbox.isEmpty { return self.dropTyping() }
            self.keepsTyping = false
            self.forgetTyping()
        }
    }

    func leave() {
        guard keepsRunning, phase == .opening || phase == .running || waitsForConnection else { return }
        generation += 1
        acknowledgement?.cancel()
        forgetTyping()
        waitsForConnection = false
        owner?.unregister(terminalID)
        owner?.release(self)
        terminalID = nil
        foreground = nil
        phase = .stopped
    }

    func disconnected(waits: Bool) {
        guard phase == .opening || phase == .running || waitsForConnection else { return }
        generation += 1
        acknowledgement?.cancel()
        stopResting()
        owner?.unregister(terminalID)
        foreground = nil
        if waits, keepsRunning {
            if unanswered > 0 { dropTyping() }
            goShortlyAway()
            if !waitsForConnection { dropTypingLater() }
            phase = .opening
            waitsForConnection = true
            if terminalID == nil { resumes = true }
            return
        }
        waitsForConnection = false
        forgetTyping()
        owner?.release(self)
        terminalID = nil
        phase = .failed(L10n.string("Connection lost"))
        onExit?(nil)
    }

    func reconnect() {
        guard waitsForConnection, let model = owner?.model, model.isConnected else { return }
        guard owner?.keepsTerminals == true else {
            waitsForConnection = false
            terminalID = nil
            fail(RemoteError(.unavailable))
            return
        }
        open(on: model)
    }

    fileprivate func receive(_ event: RemoteEvent) {
        guard phase == .running, let terminalID else { return }
        switch event.event {
        case .terminalOutput:
            guard let data = event.data, let next = event.sequence, next == sequence + 1,
                  data.count <= RemoteProtocol.maxTerminalChunkBytes else {
                stop(); fail(RemoteError(.unavailable)); return
            }
            sequence = next
            if let columns = event.columns, let rows = event.rows, RemoteProtocol.terminalColumns.contains(columns),
               RemoteProtocol.terminalRows.contains(rows) {
                onResize?(columns, rows)
            }
            onOutput?(data)
            acknowledge(next, terminalID: terminalID)
        case .terminalClosed where event.reason == "outputTimeout" && keepsRunning:
            acknowledgement?.cancel()
            owner?.unregister(terminalID)
            foreground = nil
            if unanswered > 0 { dropTyping() }
            if let model = owner?.model, model.isConnected {
                open(on: model)
            } else {
                waitsForConnection = true
                phase = .opening
                dropTypingLater()
            }
        case .terminalClosed:
            acknowledgement?.cancel()
            forgetTyping()
            closeReason = event.reason
            owner?.unregister(terminalID)
            owner?.release(self)
            self.terminalID = nil
            foreground = nil
            phase = event.reason == "exited" || event.reason == "closed" ? .ended
                : .failed(L10n.string("The remote terminal was closed."))
            onExit?(event.exitCode)
        default: break
        }
    }

    private func fail(_ error: RemoteError?) {
        acknowledgement?.cancel()
        forgetTyping()
        if let terminalID { owner?.model?.requestInOrder(.closeTerminal(taskID: taskID, terminalID: terminalID)) }
        owner?.unregister(terminalID)
        owner?.release(self)
        terminalID = nil
        let message = error?.code == .notAllowed
            ? L10n.string("Allow Terminal for this device in the host's Remote Connections settings.")
            : error?.code == .rateLimited && phase == .opening
                ? L10n.string("The host's remote terminal limit has been reached. Close an unused terminal.")
                : L10n.string("The remote terminal is unavailable.")
        phase = .failed(message)
        onExit?(nil)
    }
}
