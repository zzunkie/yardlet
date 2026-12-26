import Foundation
import YardletRemote

@MainActor
final class RemoteTerminalBridge {
    static let isAvailable = true

    final class Entry {
        let taskID: String
        let session: NativeTerminalSession
        fileprivate(set) var permit: RemoteTerminalPermit?
        fileprivate var output: (@Sendable (RemoteTerminalUpdate) async -> Void)?
        fileprivate var pending: [RemoteTerminalUpdate] = []
        fileprivate var delivery: Task<Void, Never>?
        fileprivate var ended: (@Sendable () async -> Void)?

        init(taskID: String, session: NativeTerminalSession) {
            self.taskID = taskID
            self.session = session
        }
    }
    private(set) var sessions: [String: Entry] = [:]
    lazy var launch: ShellLaunchEnvironment = .userLoginShell()

    func open(in workspace: TaskWorkspaceState, task: SessionRecord, terminalID: String, columns: Int, rows: Int,
              permit: RemoteTerminalPermit, output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError? {
        guard permit.isValid else { return RemoteError(.notAllowed) }
        guard sessions[terminalID] == nil else { return RemoteError(.badRequest) }
        let session = workspace.openTerminalTab(in: task.workspaceURL, launch: launch, taskID: task.id, allowsClipboard: false)
        session.markRemoteOrigin()
        let entry = Entry(taskID: task.id.uuidString, session: session)
        entry.permit = permit
        entry.output = output
        sessions[terminalID] = entry
        session.outputConsumer = { [weak self] update in
            await self?.consume(update, terminalID: terminalID)
        }
        guard session.outputConsumer != nil else {
            session.end(); sessions[terminalID] = nil; return RemoteError(.unavailable)
        }
        session.onStop = { [weak self] in self?.stopped(terminalID) }
        session.onOutput = { [weak entry] bytes in
            guard let entry, entry.output != nil else { return }
            entry.pending.append(.output(Data(bytes)))
        }
        session.onResize = { [weak entry] size in
            guard let entry, entry.output != nil else { return }
            entry.pending.append(.resized(columns: size.columns, rows: size.rows))
        }
        session.request(.remote(terminalID), columns: columns, rows: rows)
        session.use(.remote(terminalID))
        entry.pending = [.resized(columns: session.size.columns, rows: session.size.rows)]
        guard permit.isValid else { close(taskID: task.id.uuidString, terminalID: terminalID); return RemoteError(.notAllowed) }
        session.start()
        await session.finishStarting()
        guard sessions[terminalID] === entry else { return RemoteError(.unavailable) }
        guard permit.isValid else { close(taskID: task.id.uuidString, terminalID: terminalID); return RemoteError(.notAllowed) }
        guard session.isRunning else { close(taskID: task.id.uuidString, terminalID: terminalID); return RemoteError(.unavailable) }
        return nil
    }

    func attach(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) -> RemoteError? {
        guard permit.isValid else { return RemoteError(.notAllowed) }
        guard let entry = sessions[terminalID], entry.taskID == taskID, entry.session.isRunning else { return RemoteError(.notFound) }
        entry.permit?.revoke()
        entry.session.request(.remote(terminalID), columns: columns, rows: rows)
        entry.session.use(.remote(terminalID))
        guard let repaint = entry.session.screenRepaint else { return RemoteError(.notFound) }
        entry.permit = permit
        entry.output = output
        entry.pending = [.resized(columns: entry.session.size.columns, rows: entry.session.size.rows), .output(repaint)]
        Task { await deliver(terminalID) }
        return nil
    }

    func detach(taskID: String, terminalID: String, permit: RemoteTerminalPermit, ended: @escaping @Sendable () async -> Void) {
        guard let entry = sessions[terminalID], entry.taskID == taskID, entry.session.isRunning else {
            Task { await ended() }
            return
        }
        entry.ended = ended
        guard entry.permit === permit else { return }
        entry.permit = nil
        entry.output = nil
        entry.pending.removeAll()
        entry.session.removeViewer(.remote(terminalID))
    }

    private func consume(_ update: TerminalStreamUpdate, terminalID: String) async {
        guard let entry = sessions[terminalID] else { return }
        if case let .exited(status) = update {
            guard entry.output != nil else {
                let ended = entry.ended
                close(taskID: entry.taskID, terminalID: terminalID)
                await ended?()
                return
            }
            entry.pending.append(.exited(status))
        }
        await deliver(terminalID)
    }

    private func deliver(_ terminalID: String) async {
        while let entry = sessions[terminalID] {
            if let running = entry.delivery {
                await running.value
                continue
            }
            guard !entry.pending.isEmpty, entry.output != nil else { return }
            let delivery = Task { @MainActor [weak entry] in
                while let entry, let output = entry.output, let permit = entry.permit, !entry.pending.isEmpty {
                    let update = entry.pending.removeFirst()
                    guard case let .output(data) = update else { await output(update); continue }
                    for offset in stride(from: 0, to: data.count, by: RemoteProtocol.maxTerminalChunkBytes) {
                        guard permit.isValid else { break }
                        await output(.output(data.subdata(in: offset..<min(data.count, offset + RemoteProtocol.maxTerminalChunkBytes))))
                    }
                }
                entry?.delivery = nil
            }
            entry.delivery = delivery
            await delivery.value
        }
    }

    private func stopped(_ terminalID: String) {
        guard let entry = sessions.removeValue(forKey: terminalID) else { return }
        entry.session.removeViewer(.remote(terminalID))
        entry.permit?.revoke()
        if let output = entry.output { Task { await output(.exited(nil)) } }
        if let ended = entry.ended { Task { await ended() } }
        release(entry)
    }

    func input(taskID: String, terminalID: String, data: Data, permit: RemoteTerminalPermit) -> RemoteError? {
        guard let entry = sessions[terminalID], entry.taskID == taskID, entry.permit === permit,
              permit.isValid else { return RemoteError(.notAllowed) }
        guard entry.session.isRunning else { return RemoteError(.unavailable) }
        entry.session.use(.remote(terminalID))
        entry.session.send(Array(data)[...])
        return nil
    }

    func resize(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit) -> RemoteError? {
        guard let entry = sessions[terminalID], entry.taskID == taskID, entry.permit === permit,
              permit.isValid else { return RemoteError(.notAllowed) }
        entry.session.request(.remote(terminalID), columns: columns, rows: rows)
        return nil
    }

    func status(taskID: String, terminalID: String, permit: RemoteTerminalPermit) -> Result<RemoteTerminalStatus, RemoteError> {
        guard let entry = sessions[terminalID], entry.taskID == taskID, entry.permit === permit,
              permit.isValid else { return .failure(RemoteError(.notAllowed)) }
        return .success(RemoteTerminalStatus(isAtPrompt: entry.session.isAtPrompt, isRunningProgram: entry.session.isRunningProgram, workspaceRoot: entry.session.workspaceURL.path(percentEncoded: false)))
    }

    func close(taskID: String, terminalID: String) {
        guard let entry = sessions[terminalID], entry.taskID == taskID else { return }
        sessions[terminalID] = nil
        entry.session.removeViewer(.remote(terminalID))
        entry.permit?.revoke()
        release(entry)
        if entry.session.isRunning || entry.session.isStarting || !entry.session.hasVisiblePanel { entry.session.end() }
    }

    private func release(_ entry: Entry) {
        entry.output = nil
        entry.pending.removeAll()
        entry.ended = nil
        entry.session.onOutput = nil
        entry.session.onExit = nil
        entry.session.onStop = nil
        entry.session.onResize = nil
        entry.session.outputConsumer = nil
    }
}
