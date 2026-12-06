import Foundation

actor CodexBrowserSignIn {
    enum Outcome: Equatable, Sendable {
        case signedIn
        case failed(String?)
        case cancelled
        case unavailable(String?)
    }

    private let transport: any CodexTransport
    private var loginID: String?
    private var isCancelled = false

    init(executableURL: URL, transport: (any CodexTransport)? = nil, environmentManager: CodexEnvironmentManager? = nil) {
        self.transport = transport ?? CodexProcessTransport(executableURL: executableURL, environmentManager: environmentManager)
    }

    func run(open: @escaping @Sendable (URL) async -> Void) async -> Outcome {
        await run(type: "chatgpt") { result in
            guard let address = result["authUrl"]?.stringValue.flatMap(URL.init(string:)), address.scheme == "https" else {
                return nil
            }
            return { await open(address) }
        }
    }

    func runDeviceCode(show: @escaping @Sendable (URL, String) async -> Void) async -> Outcome {
        await run(type: "chatgptDeviceCode") { result in
            guard let address = result["verificationUrl"]?.stringValue.flatMap(URL.init(string:)), address.scheme == "https",
                  let code = result["userCode"]?.stringValue, !code.isEmpty else { return nil }
            return { await show(address, code) }
        }
    }

    private func run(type: String, present: (JSONValue) -> (@Sendable () async -> Void)?) async -> Outcome {
        defer { loginID = nil }
        let notifications: AsyncStream<CodexRawFrame>
        let started: CodexRPCIncomingMessage
        do {
            try await transport.start()
            notifications = await transport.notifications()
            _ = try await transport.request(CodexProtocol.initialize(id: 1, clientVersion: "0.2"))
            started = try await transport.request(CodexRPCRequest(
                id: 2, method: "account/login/start", params: .object(["type": .string(type)])
            ))
        } catch {
            await transport.stop()
            return isCancelled ? .cancelled : .unavailable(error.localizedDescription)
        }
        guard let result = started.result, let id = result["loginId"]?.stringValue, let action = present(result) else {
            await transport.stop()
            return isCancelled ? .cancelled : .unavailable(started.error?["message"]?.stringValue)
        }
        loginID = id
        guard !isCancelled else { return await cancelled() }
        await action()
        for await frame in notifications where frame.message.method == "account/login/completed" {
            guard let params = frame.message.params, params["loginId"]?.stringValue ?? id == id else { continue }
            await transport.stop()
            return params["success"]?.boolValue == true ? .signedIn : .failed(params["error"]?.stringValue)
        }
        await transport.stop()
        return isCancelled ? .cancelled : .failed(nil)
    }

    func cancel() async {
        isCancelled = true
        _ = await cancelled()
    }

    private func cancelled() async -> Outcome {
        if let loginID {
            _ = try? await transport.request(CodexRPCRequest(
                id: 3, method: "account/login/cancel", params: .object(["loginId": .string(loginID)])
            ))
        }
        await transport.stop()
        return .cancelled
    }
}
