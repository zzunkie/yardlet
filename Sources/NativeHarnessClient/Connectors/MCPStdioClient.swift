import Foundation
import YardletAgentTools

protocol MCPStdioChannel: AnyObject, Sendable {
    var lines: AsyncStream<String> { get }
    func send(_ message: Data) throws
    func errorTail() -> String
    func terminate()
}

protocol MCPStdioLaunching: Sendable {
    func launch() throws -> any MCPStdioChannel
}

enum MCPStdioError: Error, Equatable, LocalizedError {
    case cannotStart(String)
    case exited(String)
    case rpc(code: Int64, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .cannotStart(let reason): "The server could not start: \(reason)"
        case .exited(let reason): reason.isEmpty ? "The server stopped." : reason
        case .rpc(_, let message): message
        case .invalidResponse: "The server's answer could not be read."
        }
    }
}

actor MCPStdioClient {
    private let launcher: any MCPStdioLaunching
    private let clientVersion: String
    private var channel: (any MCPStdioChannel)?
    private var reader: Task<Void, Never>?
    private var pending: [Int64: CheckedContinuation<ToolJSON, Error>] = [:]
    private var initialized = false
    private var initialization: Task<Void, Error>?
    private var nextID: Int64 = 1
    private var lastReason = ""

    init(launcher: any MCPStdioLaunching, clientVersion: String) {
        self.launcher = launcher
        self.clientVersion = clientVersion
    }

    func listTools() async throws -> [ToolJSON] {
        var tools: [ToolJSON] = []
        var cursor: String?
        repeat {
            let params: ToolJSON = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let result = try await request("tools/list", params)
            tools += result["tools"]?.arrayValue ?? []
            cursor = result["nextCursor"]?.stringValue
        } while cursor != nil && tools.count < 2_000
        return tools
    }

    func callTool(name: String, arguments: ToolJSON) async throws -> ToolJSON {
        try await request("tools/call", .object(["name": .string(name), "arguments": arguments]))
    }

    func readResource(uri: String) async throws -> ToolJSON {
        try await request("resources/read", .object(["uri": .string(uri)]))
    }

    func close() {
        let channel = channel
        stop(MCPStdioError.exited(""))
        channel?.terminate()
    }

    private func request(_ method: String, _ params: ToolJSON) async throws -> ToolJSON {
        try await initializeIfNeeded()
        return try await send(method, params)
    }

    private func initializeIfNeeded() async throws {
        guard !initialized else { return }
        let task: Task<Void, Error>
        if let initialization {
            task = initialization
        } else {
            task = Task {
                defer { self.initialization = nil }
                try await self.start()
            }
            initialization = task
        }
        let (outcome, report) = AsyncThrowingStream.makeStream(of: Void.self)
        Task {
            do {
                try await task.value
                report.finish()
            } catch {
                report.finish(throwing: error)
            }
        }
        for try await _ in outcome {}
        try Task.checkCancellation()
    }

    private func start() async throws {
        if channel == nil {
            let channel: any MCPStdioChannel
            do {
                channel = try launcher.launch()
            } catch {
                throw MCPStdioError.cannotStart((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            self.channel = channel
            reader = Task { [weak self] in
                for await line in channel.lines {
                    await self?.receive(line)
                }
                await self?.serverExited(channel)
            }
        }
        _ = try await send("initialize", .object([
            "protocolVersion": .string(MCPHTTPClient.protocolVersion),
            "capabilities": .object([:]),
            "clientInfo": .object([
                "name": .string("yardlet"),
                "title": .string("Yardlet"),
                "version": .string(clientVersion)
            ])
        ]))
        try write(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
        initialized = true
    }

    private func send(_ method: String, _ params: ToolJSON) async throws -> ToolJSON {
        let id = nextID
        nextID += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                pending[id] = continuation
                do {
                    try write(.object([
                        "jsonrpc": .string("2.0"),
                        "id": .integer(id),
                        "method": .string(method),
                        "params": params
                    ]))
                } catch {
                    pending.removeValue(forKey: id)?.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: Int64) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        try? write(.object([
            "jsonrpc": .string("2.0"),
            "method": .string("notifications/cancelled"),
            "params": .object(["requestId": .integer(id), "reason": .string("The caller cancelled the request.")])
        ]))
        continuation.resume(throwing: CancellationError())
    }

    private func write(_ message: ToolJSON) throws {
        guard let channel else { throw MCPStdioError.exited(lastReason) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        do {
            try channel.send(encoder.encode(message))
        } catch {
            throw MCPStdioError.exited(Self.reason(channel.errorTail()))
        }
    }

    private func receive(_ line: String) {
        guard let message = try? JSONDecoder().decode(ToolJSON.self, from: Data(line.utf8)) else { return }
        let id: Int64? = if case .integer(let value) = message["id"] { value } else { nil }
        if let method = message["method"]?.stringValue {
            guard let requestID = message["id"], requestID != .null else { return }
            let reply: ToolJSON = method == "ping"
                ? .object(["jsonrpc": .string("2.0"), "id": requestID, "result": .object([:])])
                : .object(["jsonrpc": .string("2.0"), "id": requestID,
                           "error": .object(["code": .integer(-32601), "message": .string("Method not found")])])
            try? write(reply)
            return
        }
        guard let id, let continuation = pending.removeValue(forKey: id) else { return }
        if let error = message["error"] {
            let code: Int64 = if case .integer(let value) = error["code"] { value } else { 0 }
            continuation.resume(throwing: MCPStdioError.rpc(code: code, message: error["message"]?.stringValue ?? "Error \(code)"))
        } else if let result = message["result"] {
            continuation.resume(returning: result)
        } else {
            continuation.resume(throwing: MCPStdioError.invalidResponse)
        }
    }

    private func serverExited(_ exited: any MCPStdioChannel) {
        guard channel === exited else { return }
        lastReason = Self.reason(exited.errorTail())
        stop(MCPStdioError.exited(lastReason))
    }

    private func stop(_ failure: Error) {
        channel = nil
        reader = nil
        initialized = false
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: failure) }
    }

    static func reason(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let last = lines.last else { return "" }
        for prefix in ["error: ", "Error: "] where last.hasPrefix(prefix) { return String(last.dropFirst(prefix.count)) }
        return last
    }
}

struct ProcessMCPStdioLauncher: MCPStdioLaunching {
    let executable: URL
    var arguments: [String] = []
    var environment: [String: String]? = nil
    var directory: URL? = nil

    func launch() throws -> any MCPStdioChannel {
        try ProcessMCPStdioChannel(executable: executable, arguments: arguments, environment: environment, directory: directory)
    }
}

final class ProcessMCPStdioChannel: MCPStdioChannel, @unchecked Sendable {
    let lines: AsyncStream<String>
    private let channel: LineDelimitedProcessChannel
    private static let errorLimit = 4_096

    init(executable: URL, arguments: [String], environment: [String: String]? = nil, directory: URL? = nil) throws {
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: executable, arguments: arguments, currentDirectoryURL: directory,
                  environment: environment),
            stderrLimit: Self.errorLimit
        )
        self.channel = channel
        let events = channel.events
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        self.lines = lines
        Task {
            for await event in events {
                if case let .line(line) = event { continuation.yield(String(decoding: line, as: UTF8.self)) }
            }
            continuation.finish()
        }
    }

    func send(_ message: Data) throws {
        try channel.write(message + Data("\n".utf8))
    }

    func errorTail() -> String {
        channel.stderrText
    }

    func terminate() {
        channel.end(after: .seconds(1))
    }

    deinit {
        terminate()
    }
}
