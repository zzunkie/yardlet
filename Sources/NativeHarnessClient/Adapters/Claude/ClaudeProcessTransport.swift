import Foundation
import YardletAgentTools

protocol ClaudeTransport: Actor {
    func start(_ configuration: ClaudeLaunchConfiguration) async throws
    func request(_ value: JSONValue, id: String) async throws -> JSONValue
    func send(_ value: JSONValue) async throws
    func messages() async -> AsyncStream<ClaudeRawFrame>
    func ending() async -> HarnessAdapterError?
    func stop() async
}

extension ClaudeTransport {
    func ending() async -> HarnessAdapterError? { nil }
}

actor ClaudeProcessTransport: ClaudeTransport {
    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeoutTask: Task<Void, Never>
    }

    private let executableURL: URL
    private let environmentOverrides: [String: String]
    private let requestTimeout: Duration
    private let codec = ClaudeWireCodec()
    private let messageStream: AsyncStream<ClaudeRawFrame>
    private let messageContinuation: AsyncStream<ClaudeRawFrame>.Continuation

    private var channel: LineDelimitedProcessChannel?
    private var readerTask: Task<Void, Never>?
    private var pending: [String: PendingRequest] = [:]
    private var stopped = false
    private var ended: HarnessAdapterError?
    private let resourceOwner: TaskResourceOwner?
    private let processRegistry: TaskProcessRegistry

    init(executableURL: URL, environmentOverrides: [String: String] = [:], requestTimeout: Duration = .seconds(60),
         resourceOwner: TaskResourceOwner? = nil, processRegistry: TaskProcessRegistry = .shared) {
        self.executableURL = executableURL.standardizedFileURL
        self.environmentOverrides = environmentOverrides
        self.requestTimeout = requestTimeout
        self.resourceOwner = resourceOwner
        self.processRegistry = processRegistry
        let messages = AsyncStream<ClaudeRawFrame>.makeStream()
        self.messageStream = messages.stream
        self.messageContinuation = messages.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {
        await LoginShellPath.ready()
        if let channel, channel.isRunning { return }
        guard !stopped else {
            throw HarnessAdapterError.processExited(
                code: -1,
                message: "Claude transport cannot restart after being stopped"
            )
        }

        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: executableURL,
                  arguments: Self.arguments(for: configuration),
                  currentDirectoryURL: configuration.workspaceURL.standardizedFileURL,
                  environment: environment(for: configuration),
                  resourceOwner: resourceOwner,
                  processRegistry: processRegistry),
            stderrLimit: 16 * 1024
        )
        self.channel = channel
        let events = channel.events
        readerTask = Task { [weak self] in
            for await event in events {
                await self?.accept(event)
            }
        }
    }

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        guard let channel, channel.isRunning else {
            throw await exitError(fallback: "Claude CLI is not running")
        }
        let data = try codec.encodeLine(value)

        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = Task { [weak self, requestTimeout] in
                try? await Task.sleep(for: requestTimeout)
                guard !Task.isCancelled else { return }
                await self?.timeoutRequest(id)
            }
            pending[id] = PendingRequest(continuation: continuation, timeoutTask: timeoutTask)
            do {
                try channel.write(data)
            } catch {
                timeoutTask.cancel()
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    func send(_ value: JSONValue) async throws {
        guard let channel, channel.isRunning else {
            throw await exitError(fallback: "Claude CLI is not running")
        }
        try channel.write(codec.encodeLine(value))
    }

    func messages() async -> AsyncStream<ClaudeRawFrame> {
        messageStream
    }

    func ending() async -> HarnessAdapterError? { ended }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        readerTask?.cancel()
        let exitCode = channel?.stop() ?? 0
        failPending(
            HarnessAdapterError.processExited(code: exitCode, message: "Claude transport stopped")
        )
        messageContinuation.finish()
    }

    static func arguments(for configuration: ClaudeLaunchConfiguration) -> [String] {
        var arguments = [
            "--print",
            "--output-format", "stream-json",
            "--verbose",
            "--permission-prompt-tool", "stdio",
            "--permission-mode", ClaudePermissionMode.launchArgument(for: configuration.permissionMode),
            "--allow-dangerously-skip-permissions",
            "--include-partial-messages",
            "--input-format", "stream-json"
        ]
        if let source = configuration.forkSource {
            arguments.append(contentsOf: ["--resume=\(source.providerSessionID)", "--fork-session",
                "--session-id=\(configuration.providerSessionID)", "--resume-session-at=\(source.throughMessageID)"])
        } else if configuration.resumesExistingSession {
            arguments.append("--resume=\(configuration.providerSessionID)")
        } else {
            arguments.append("--session-id=\(configuration.providerSessionID)")
        }
        let additionalRoots = configuration.additionalRoots
            .map { $0.standardizedFileURL.programPath }
        if !additionalRoots.isEmpty {
            arguments.append("--add-dir")
            arguments.append(contentsOf: additionalRoots)
        }
        if configuration.chromeIntegration {
            arguments.append("--chrome")
        }
        if let model = ClaudeLaunchOption.launchModel(configuration.model) {
            arguments.append(contentsOf: ["--model", model])
        }
        if configuration.keepsNoHistory {
            arguments.append("--no-session-persistence")
        }
        if configuration.clean {
            return arguments + ["--safe-mode", "--disable-slash-commands", "--strict-mcp-config"]
        }
        arguments.append(contentsOf: YardletInstructionsLaunch.claudeArguments(
            configuration.appendSystemPrompt, file: configuration.appendSystemPromptPath))
        if configuration.botPolicy?.blocksShellAndWeb == true {
            arguments.removeAll { $0 == "--allow-dangerously-skip-permissions" }
        }
        arguments.append(contentsOf: HarnessBotLaunch.claudeArguments(configuration.botPolicy))
        if let settings = configuration.settings {
            arguments.append(contentsOf: ["--settings", settings])
        }
        if let path = configuration.agentToolConfigPath {
            let named = configuration.additionalClaudeAllowedToolNames.map { "mcp__\(AgentToolEnvironment.serverName)__\($0)" }
            let allowed = configuration.botPolicy == nil ? AgentToolServerLaunch.claudeAllowedTools + named : named
            if !allowed.isEmpty {
                arguments.append("--allowedTools")
                arguments.append(contentsOf: allowed)
            }
            arguments.append(contentsOf: ["--mcp-config", path])
        }
        return arguments
    }

    private func environment(for configuration: ClaudeLaunchConfiguration) -> [String: String] {
        var environment = Self.environment(base: RuntimeProcessEnvironment.app, overrides: environmentOverrides,
                                           claudeAIConnectors: ClaudeAIConnectorPreference.isEnabled(),
                                           contextLimit: configuration.contextLimit, sessionName: configuration.sessionName)
        if configuration.clean {
            ExecutableLookup.current.set("CLAUDE_CODE_DISABLE_AUTO_MEMORY", to: "1", in: &environment)
        }
        HarnessBotLaunch.claudeEnvironment(configuration.botPolicy, into: &environment)
        return environment
    }

    static let backgroundCommandCeilingMilliseconds = "2147483647"

    static func environment(base: [String: String], overrides: [String: String],
                            claudeAIConnectors: Bool = false, contextLimit: UInt64? = nil,
                            sessionName: String? = nil) -> [String: String] {
        var environment = base
        environment.removeValue(forKey: "CLAUDECODE")
        environment["CLAUDE_CODE_ENTRYPOINT"] = "native-harness-client"
        var scoped = RuntimeProcessEnvironment.accountScoped(environment.merging(overrides) { _, new in new })
        scoped["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] = "true"
        if scoped["BASH_MAX_TIMEOUT_MS"]?.isEmpty != false {
            scoped["BASH_MAX_TIMEOUT_MS"] = backgroundCommandCeilingMilliseconds
        }
        if !claudeAIConnectors {
            scoped[ClaudeAIConnectorPreference.environmentVariable] = "false"
        }
        if let contextLimit { scoped["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = String(contextLimit) }
        if let sessionName { scoped["CLAUDE_CODE_SESSION_NAME"] = sessionName }
        return scoped
    }

    private func accept(_ event: LineDelimitedProcessChannel.Event) {
        switch event {
        case let .line(line):
            do {
                let value = try codec.decodeLine(line)
                accept(value, rawData: line)
            } catch {
                messageContinuation.yield(
                    ClaudeRawFrame(
                        value: .object([
                            "type": .string("transport_error"),
                            "message": .string(error.localizedDescription)
                        ]),
                        data: line
                    )
                )
            }
        case let .exited(code, stderr):
            ended = Self.ending(code: code, printed: stderr)
            failPending(HarnessAdapterError.processExited(code: code, message: stderr))
            messageContinuation.finish()
        }
    }

    private func accept(_ value: JSONValue, rawData: Data) {
        if value["type"]?.stringValue == "control_response",
           let response = value["response"],
           let requestID = response["request_id"]?.stringValue,
           let pendingRequest = pending.removeValue(forKey: requestID) {
            pendingRequest.timeoutTask.cancel()
            if response["subtype"]?.stringValue == "error" {
                pendingRequest.continuation.resume(
                    throwing: HarnessAdapterError.invalidProviderEvent(
                        response["error"]?.stringValue ?? "Claude control request failed"
                    )
                )
            } else {
                pendingRequest.continuation.resume(returning: response["response"] ?? .object([:]))
            }
            return
        }
        messageContinuation.yield(ClaudeRawFrame(value: value, data: rawData))
    }

    static func ending(code: Int32, printed: String) -> HarnessAdapterError? {
        let lines = printed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let last = String(lines.filter { !$0.isEmpty }.suffix(8).joined(separator: "\n").suffix(800))
        return code == 0 && last.isEmpty ? nil : .processExited(code: code, message: last)
    }

    private func timeoutRequest(_ id: String) {
        guard let pendingRequest = pending.removeValue(forKey: id) else { return }
        pendingRequest.continuation.resume(
            throwing: HarnessAdapterError.invalidProviderEvent(
                "Claude control request \(id) timed out"
            )
        )
    }

    private func exitError(fallback: String) async -> HarnessAdapterError {
        await readerTask?.value
        let detail = channel?.stderrText ?? ""
        return HarnessAdapterError.processExited(
            code: channel?.exitCode ?? -1,
            message: detail.isEmpty ? fallback : detail
        )
    }

    private func failPending(_ error: Error) {
        let requests = pending.values
        pending.removeAll()
        for request in requests {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
    }
}
