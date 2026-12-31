import Foundation
import Synchronization

struct ACPLaunchConfiguration: Sendable {
    let arguments: [String]
    let workspaceURL: URL
    let environmentOverrides: [String: String]
    let wrap: (@Sendable (BotProcessLaunch) throws -> BotFencedLaunch)?

    init(
        arguments: [String],
        workspaceURL: URL,
        environmentOverrides: [String: String] = [:],
        wrap: (@Sendable (BotProcessLaunch) throws -> BotFencedLaunch)? = nil
    ) {
        self.arguments = arguments
        self.workspaceURL = workspaceURL
        self.environmentOverrides = environmentOverrides
        self.wrap = wrap
    }
}

protocol ACPTransport: Actor {
    func start(_ configuration: ACPLaunchConfiguration) async throws
    func request(_ value: JSONValue, id: Int64) async throws -> JSONValue
    func requestWithoutTimeout(_ value: JSONValue, id: Int64) async throws -> JSONValue
    func send(_ value: JSONValue) async throws
    func messages() async -> AsyncStream<ACPRawFrame>
    func ending() async -> HarnessAdapterError?
    func stop() async
}

extension ACPTransport {
    func ending() async -> HarnessAdapterError? { nil }

    func requestWithoutTimeout(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        try await request(value, id: id)
    }
}

actor ACPProcessTransport: ACPTransport {
    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeoutTask: Task<Void, Never>?
    }

    private let executableURL: URL
    private let requestTimeout: Duration
    private let resourceOwner: TaskResourceOwner?
    private let codec = ACPWireCodec()
    private let messageStream: AsyncStream<ACPRawFrame>
    private let messageContinuation: AsyncStream<ACPRawFrame>.Continuation

    private var channel: LineDelimitedProcessChannel?
    private var readerTask: Task<Void, Never>?
    private var pending: [Int64: PendingRequest] = [:]
    private var stopped = false
    private var ended: HarnessAdapterError?
    private let _runningPID = Mutex<Int32?>(nil)

    init(executableURL: URL, requestTimeout: Duration = .seconds(300), resourceOwner: TaskResourceOwner? = nil) {
        self.executableURL = executableURL.standardizedFileURL
        self.requestTimeout = requestTimeout
        self.resourceOwner = resourceOwner
        let messages = AsyncStream<ACPRawFrame>.makeStream()
        self.messageStream = messages.stream
        self.messageContinuation = messages.continuation
    }

    nonisolated var runningProcessID: Int32? {
        _runningPID.withLock { $0 }
    }

    func start(_ configuration: ACPLaunchConfiguration) async throws {
        await LoginShellPath.ready()
        if let channel, channel.isRunning { return }
        guard !stopped else {
            throw HarnessAdapterError.processExited(
                code: -1,
                message: L10n.string("ACP transport cannot restart after being stopped")
            )
        }

        var environment = RuntimeProcessEnvironment.app
        for (key, value) in configuration.environmentOverrides {
            environment[key] = value
        }
        var executable = executableURL
        var launch = BotFencedLaunch(executable: executableURL.nativePath, arguments: configuration.arguments,
                                     environment: RuntimeProcessEnvironment.accountScoped(environment))
        if let wrap = configuration.wrap {
            launch = try wrap(BotProcessLaunch(executable: launch.executable, arguments: launch.arguments,
                                               environment: launch.environment,
                                               workspace: configuration.workspaceURL.standardizedFileURL.nativePath))
            executable = URL(filePath: launch.executable)
        }
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: executable,
                  arguments: launch.arguments,
                  currentDirectoryURL: configuration.workspaceURL.standardizedFileURL,
                  environment: launch.environment,
                  resourceOwner: resourceOwner),
            stderrLimit: 64 * 1024
        )
        self.channel = channel
        _runningPID.withLock { $0 = channel.processIdentifier }
        let events = channel.events
        readerTask = Task { [weak self] in
            for await event in events {
                await self?.accept(event)
            }
        }
    }

    func request(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        try await request(value, id: id, timeout: requestTimeout)
    }

    func requestWithoutTimeout(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        try await request(value, id: id, timeout: nil)
    }

    private func request(
        _ value: JSONValue,
        id: Int64,
        timeout: Duration?
    ) async throws -> JSONValue {
        let channel = try runningChannel()
        let data = try codec.encodeLine(value)
        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = timeout.map { timeout in
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    await self?.timeoutRequest(id)
                }
            }
            pending[id] = PendingRequest(continuation: continuation, timeoutTask: timeoutTask)
            do {
                try channel.write(data)
            } catch {
                timeoutTask?.cancel()
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    func send(_ value: JSONValue) async throws {
        try runningChannel().write(codec.encodeLine(value))
    }

    func messages() async -> AsyncStream<ACPRawFrame> { messageStream }

    func ending() async -> HarnessAdapterError? { ended }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        _runningPID.withLock { $0 = nil }
        readerTask?.cancel()
        let exitCode = channel?.stop() ?? 0
        failPending(
            HarnessAdapterError.processExited(code: exitCode, message: "ACP transport stopped")
        )
        messageContinuation.finish()
    }

    private func accept(_ event: LineDelimitedProcessChannel.Event) {
        switch event {
        case let .line(line):
            do {
                let value = try codec.decodeLine(line)
                accept(value, rawData: line)
            } catch {
                messageContinuation.yield(
                    ACPRawFrame(
                        value: .object([
                            "method": .string("transport/error"),
                            "params": .object(["message": .string(error.localizedDescription)])
                        ]),
                        data: line
                    )
                )
            }
        case let .exited(code, stderr):
            ended = .ending(code: code, printed: channel?.lastWords ?? "")
            _runningPID.withLock { $0 = nil }
            failPending(HarnessAdapterError.processExited(code: code, message: stderr))
            messageContinuation.finish()
        }
    }

    private func accept(_ value: JSONValue, rawData: Data) {
        if let id = value["id"]?.integerValue,
           value["method"] == nil,
           let pendingRequest = pending.removeValue(forKey: id) {
            pendingRequest.timeoutTask?.cancel()
            if let error = value["error"] {
                pendingRequest.continuation.resume(
                    throwing: HarnessAdapterError.invalidProviderEvent(
                        error["message"]?.stringValue ?? L10n.string("ACP request failed")
                    )
                )
            } else {
                pendingRequest.continuation.resume(returning: value["result"] ?? .object([:]))
            }
            return
        }
        messageContinuation.yield(ACPRawFrame(value: value, data: rawData))
    }

    private func runningChannel() throws -> LineDelimitedProcessChannel {
        guard let channel, channel.isRunning else {
            let stderrText = channel?.stderrText ?? ""
            throw HarnessAdapterError.processExited(
                code: channel?.exitCode ?? -1,
                message: stderrText.isEmpty ? L10n.string("ACP agent is not running") : stderrText
            )
        }
        return channel
    }

    private func timeoutRequest(_ id: Int64) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.continuation.resume(
            throwing: HarnessAdapterError.invalidProviderEvent(
                L10n.string("ACP request timed out")
            )
        )
    }

    private func failPending(_ error: Error) {
        let requests = pending.values
        pending.removeAll()
        for request in requests {
            request.timeoutTask?.cancel()
            request.continuation.resume(throwing: error)
        }
    }
}
