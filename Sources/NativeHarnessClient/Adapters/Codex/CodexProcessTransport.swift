import Foundation

struct CodexRawFrame: Equatable, Sendable {
    let message: CodexRPCIncomingMessage
    let data: Data
}

protocol CodexTransport: Actor {
    func start() async throws
    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage
    func sendResponse(_ response: CodexRPCResponse) async throws
    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws
    func notifications() async -> AsyncStream<CodexRawFrame>
    func ending() async -> HarnessAdapterError?
    func stop() async
}

extension CodexTransport {
    func ending() async -> HarnessAdapterError? { nil }
}

actor CodexProcessTransport: CodexTransport {
    private struct PendingRequest {
        let method: String
        let launch: Int
        let continuation: CheckedContinuation<CodexRPCIncomingMessage, Error>
        let timeoutTask: Task<Void, Never>
    }

    private let executableURL: URL
    private let requestTimeout: Duration
    private let environmentManager: CodexEnvironmentManager?
    private let environmentScope: SessionEnvironmentScope
    private let codec = CodexRPCCodec()
    private let notificationStream: AsyncStream<CodexRawFrame>
    private let notificationContinuation: AsyncStream<CodexRawFrame>.Continuation

    private var channel: LineDelimitedProcessChannel?
    private var launches = 0
    private var readerTask: Task<Void, Never>?
    private var pending: [Int64: PendingRequest] = [:]
    private var stopped = false
    private var ended: HarnessAdapterError?
    private let resourceOwner: TaskResourceOwner?
    private let processRegistry: TaskProcessRegistry

    init(
        executableURL: URL,
        requestTimeout: Duration = .seconds(30),
        environmentManager: CodexEnvironmentManager? = nil,
        environmentScope: SessionEnvironmentScope = .native,
        resourceOwner: TaskResourceOwner? = nil,
        processRegistry: TaskProcessRegistry = .shared
    ) {
        self.executableURL = executableURL.standardizedFileURL
        self.requestTimeout = requestTimeout
        self.environmentManager = environmentManager
        self.environmentScope = environmentScope
        self.resourceOwner = resourceOwner
        self.processRegistry = processRegistry
        let notifications = AsyncStream<CodexRawFrame>.makeStream()
        self.notificationStream = notifications.stream
        self.notificationContinuation = notifications.continuation
    }

    func start() async throws {
        await LoginShellPath.ready()
        if let channel, channel.isRunning { return }
        try requireNotStopped()

        let environment = try await environmentManager?.processEnvironment(scope: environmentScope).values
        if let channel, channel.isRunning { return }
        try requireNotStopped()
        var arguments = ["app-server", "--stdio"]
        if case .codexAppServer = resourceOwner {
            arguments += ["-c", "thread_unload_delay_secs=0"]
        }
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: executableURL,
                  arguments: arguments,
                  environment: environment,
                  resourceOwner: resourceOwner,
                  processRegistry: processRegistry),
            stderrLimit: 16 * 1024
        )
        launches += 1
        let launch = launches
        self.channel = channel
        let events = channel.events
        readerTask = Task { [weak self] in
            for await event in events {
                await self?.accept(event, from: launch)
            }
        }
    }

    private func requireNotStopped() throws {
        guard !stopped else {
            throw HarnessAdapterError.processExited(
                code: -1,
                message: "Codex transport cannot restart after being stopped"
            )
        }
    }

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        if request.method == "turn/interrupt" { _ = try runningChannel() } else { try await start() }
        guard case let .integer(id) = request.id else {
            throw HarnessAdapterError.invalidProviderEvent("Client request ID must be numeric")
        }
        let data = try codec.encodeLine(request)

        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = Task { [weak self, requestTimeout] in
                try? await Task.sleep(for: requestTimeout)
                guard !Task.isCancelled else { return }
                await self?.timeoutRequest(id)
            }
            pending[id] = PendingRequest(
                method: request.method,
                launch: launches,
                continuation: continuation,
                timeoutTask: timeoutTask
            )

            do {
                try channel?.write(data)
            } catch {
                timeoutTask.cancel()
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {
        try runningChannel().write(codec.encodeLine(response))
    }

    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {
        try runningChannel().write(codec.encodeLine(response))
    }

    func notifications() async -> AsyncStream<CodexRawFrame> {
        notificationStream
    }

    func ending() async -> HarnessAdapterError? { ended }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        readerTask?.cancel()
        let exitCode = channel?.stop() ?? 0
        failPending(
            HarnessAdapterError.processExited(
                code: exitCode,
                message: "Codex transport stopped"
            )
        )
        notificationContinuation.finish()
    }

    private func runningChannel() throws -> LineDelimitedProcessChannel {
        guard let channel, channel.isRunning else {
            throw HarnessAdapterError.notRunning(channel?.exitCode, printed: channel?.lastWords ?? "",
                                                 L10n.string("Codex App Server is not running"))
        }
        return channel
    }

    private func accept(_ event: LineDelimitedProcessChannel.Event, from launch: Int) {
        switch event {
        case let .line(line):
            do {
                let message = try codec.decodeLine(line)
                accept(message: message, rawData: line)
            } catch {
                notificationContinuation.yield(
                    CodexRawFrame(
                        message: CodexRPCIncomingMessage(
                            id: nil,
                            method: "transport/decodeError",
                            params: .object(["message": .string(error.localizedDescription)]),
                            result: nil,
                            error: nil,
                            emittedAtMs: nil
                        ),
                        data: line
                    )
                )
            }
        case let .exited(code, stderr):
            ended = ended ?? .ending(code: code, printed: launch == launches ? channel?.lastWords ?? "" : "")
            failPending(HarnessAdapterError.processExited(code: code, message: stderr), sentTo: launch)
            notificationContinuation.finish()
        }
    }

    private func accept(message: CodexRPCIncomingMessage, rawData: Data) {
        if message.method == nil, case let .integer(id)? = message.id,
           let pendingRequest = pending.removeValue(forKey: id) {
            pendingRequest.timeoutTask.cancel()
            if let error = message.error {
                pendingRequest.continuation.resume(
                    throwing: CodexRPCRequestFailure(requestID: id, payload: error)
                )
            } else {
                pendingRequest.continuation.resume(returning: message)
            }
            return
        }

        notificationContinuation.yield(CodexRawFrame(message: message, data: rawData))
    }

    private func timeoutRequest(_ id: Int64) {
        guard let pendingRequest = pending.removeValue(forKey: id) else { return }
        pendingRequest.continuation.resume(
            throwing: HarnessAdapterError.invalidProviderEvent(
                L10n.format("Codex did not answer %@ within %lld seconds.",
                            pendingRequest.method, requestTimeout.components.seconds)
            )
        )
    }

    private func failPending(_ error: Error, sentTo launch: Int? = nil) {
        let ended = pending.filter { launch == nil || $0.value.launch == launch }
        for id in ended.keys { pending.removeValue(forKey: id) }
        for request in ended.values {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
    }
}
