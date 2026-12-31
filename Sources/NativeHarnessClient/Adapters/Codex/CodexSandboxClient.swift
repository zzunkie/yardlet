import Foundation

struct CodexSandboxClient: Sendable {
    enum Outcome: Equatable, Sendable {
        case ready
        case failed(String?)
    }

    static let setupLimit = Duration.seconds(600)
    private let makeTransport: @Sendable () -> any CodexTransport

    init(executableURL: URL, environmentManager: CodexEnvironmentManager?, environmentScope: SessionEnvironmentScope = .native) {
        self.init {
            CodexProcessTransport(executableURL: executableURL, environmentManager: environmentManager,
                                  environmentScope: environmentScope)
        }
    }

    init(makeTransport: @escaping @Sendable () -> any CodexTransport) {
        self.makeTransport = makeTransport
    }

    func readiness() async throws -> CodexSandboxReadiness? {
        let transport = makeTransport()
        let status: Result<String?, any Error>
        do {
            try await transport.start()
            _ = try await transport.request(CodexProtocol.initialize(id: 1, clientVersion: "0.2"))
            status = .success(try await transport.request(CodexProtocol.windowsSandboxReadiness(id: 2)).result?["status"]?.stringValue)
        } catch is CodexRPCRequestFailure {
            status = .success(nil)
        } catch {
            status = .failure(error)
        }
        await transport.stop()
        return try status.get().flatMap(CodexSandboxReadiness.init(rawValue:))
    }

    func setUp(_ mode: CodexSandboxMode, folder: URL?, limit: Duration = Self.setupLimit) async -> Outcome {
        let transport = makeTransport()
        let outcome = await outcome(of: mode, folder: folder, limit: limit, over: transport)
        await transport.stop()
        return outcome
    }

    private func outcome(of mode: CodexSandboxMode, folder: URL?, limit: Duration, over transport: any CodexTransport) async -> Outcome {
        let notifications: AsyncStream<CodexRawFrame>
        do {
            try await transport.start()
            notifications = await transport.notifications()
            _ = try await transport.request(CodexProtocol.initialize(id: 1, clientVersion: "0.2"))
            let answer = try await transport.request(CodexProtocol.windowsSandboxSetup(id: 2, mode: mode, folder: folder))
            guard answer.result?["started"]?.boolValue == true else {
                return .failed(answer.error?["message"]?.stringValue)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        let ending = Task {
            try await Task.sleep(for: limit)
            await transport.stop()
        }
        defer { ending.cancel() }
        for await frame in notifications where frame.message.method == "windowsSandbox/setupCompleted" {
            guard let params = frame.message.params, params["mode"]?.stringValue ?? mode.rawValue == mode.rawValue else { continue }
            return params["success"]?.boolValue == true ? .ready : .failed(params["error"]?.stringValue)
        }
        return .failed(nil)
    }
}
