import Foundation

package protocol AgentToolInvoking: Sendable {
    var serverHasEnded: Bool { get }
    func call(tool: String, arguments: ToolJSON) async -> AgentToolResult
    func listTools() async -> AgentToolList?
    func waitForToolListChange(from fingerprint: String?) async -> AgentToolListWatch
}

extension AgentToolInvoking {
    package var serverHasEnded: Bool { false }
    package func listTools() async -> AgentToolList? { nil }
    package func waitForToolListChange(from fingerprint: String?) async -> AgentToolListWatch { .unavailable }
}

package enum AgentToolListWatch: Equatable, Sendable {
    case changed
    case unchanged
    case unavailable
    case released
}

package struct MCPServer: Sendable {
    package static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    package enum ErrorCode {
        package static let parseError: Int64 = -32700
        package static let invalidRequest: Int64 = -32600
        package static let methodNotFound: Int64 = -32601
        package static let invalidParams: Int64 = -32602
    }

    package let name: String
    package let version: String
    package let instructions: String?
    package let tools: [AgentToolDefinition]
    package let invoker: any AgentToolInvoking
    package let listing = MCPToolListing()

    package init(
        name: String = AgentToolEnvironment.serverName,
        version: String,
        instructions: String? = AgentToolCatalog.serverInstructions,
        tools: [AgentToolDefinition] = AgentToolCatalog.builtInTools,
        invoker: any AgentToolInvoking
    ) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
        self.invoker = invoker
    }

    package func handle(_ line: Data) async -> Data? {
        guard let message = try? JSONDecoder().decode(ToolJSON.self, from: line) else {
            return encode(errorReply(id: .null, code: ErrorCode.parseError, message: "Parse error"))
        }
        if case .array(let messages) = message {
            guard !messages.isEmpty else {
                return encode(errorReply(id: .null, code: ErrorCode.invalidRequest, message: "Empty batch"))
            }
            var replies: [ToolJSON] = []
            for message in messages {
                if let reply = await reply(to: message) { replies.append(reply) }
            }
            return replies.isEmpty ? nil : encode(.array(replies))
        }
        return await reply(to: message).map(encode)
    }

    private func reply(to message: ToolJSON) async -> ToolJSON? {
        guard case .object(let fields) = message else {
            return errorReply(id: .null, code: ErrorCode.invalidRequest, message: "Invalid request")
        }
        let id = fields["id"]
        guard let method = fields["method"]?.stringValue else {
            if fields["result"] != nil || fields["error"] != nil { return nil }
            return errorReply(id: id ?? .null, code: ErrorCode.invalidRequest, message: "Invalid request")
        }
        guard let id, id != .null else { return nil }
        let params = fields["params"] ?? .object([:])
        switch method {
        case "initialize":
            return resultReply(id: id, initializeResult(params))
        case "ping":
            return resultReply(id: id, .object([:]))
        case "tools/list":
            let app = await invoker.listTools()
            await listing.listed(fingerprint: app?.fingerprint, released: app?.released == true)
            return resultReply(id: id, .object(["tools": .array(app?.tools ?? tools.map(\.json))]))
        case "tools/call":
            guard let toolName = params["name"]?.stringValue else {
                return errorReply(id: id, code: ErrorCode.invalidParams, message: "tools/call needs a tool name")
            }
            if toolName.hasPrefix(AgentToolCatalog.browserToolPrefix), !tools.contains(where: { $0.name == toolName }),
               VaultToolCatalog.definition(named: toolName) == nil {
                let browserTools = AgentToolNames.family(of: toolName, in: tools.map(\.name))
                return errorReply(id: id, code: ErrorCode.invalidParams, message: "Unknown tool: \(toolName)."
                    + (browserTools.isEmpty ? "" : " Yardlet's browser tools are \(AgentToolNames.listed(browserTools))."))
            }
            let arguments = params["arguments"] ?? .object([:])
            guard case .object = arguments else {
                return errorReply(id: id, code: ErrorCode.invalidParams, message: "Tool arguments must be an object")
            }
            let result = await invoker.call(tool: toolName, arguments: arguments)
            return resultReply(id: id, Self.json(result))
        default:
            return errorReply(id: id, code: ErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    private func initializeResult(_ params: ToolJSON) -> ToolJSON {
        let requested = params["protocolVersion"]?.stringValue
        let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
            ?? Self.supportedProtocolVersions[0]
        var result: [String: ToolJSON] = [
            "protocolVersion": .string(version),
            "capabilities": .object(["tools": .object(["listChanged": .bool(true)])]),
            "serverInfo": .object(["name": .string(name), "title": .string("Yardlet"), "version": .string(self.version)])
        ]
        if let instructions, !invoker.serverHasEnded { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    package static func json(_ result: AgentToolResult) -> ToolJSON {
        var fields: [String: ToolJSON] = [
            "content": .array(result.content.map { content in
                switch content {
                case .text(let text):
                    .object(["type": .string("text"), "text": .string(text)])
                case .image(let data, let mimeType):
                    .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mimeType)])
                case .json(let item):
                    item
                }
            }),
            "isError": .bool(result.isError)
        ]
        if let structured = result.structuredContent { fields["structuredContent"] = structured }
        return .object(fields)
    }

    private func resultReply(id: ToolJSON, _ result: ToolJSON) -> ToolJSON {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }

    private func errorReply(id: ToolJSON, code: Int64, message: String) -> ToolJSON {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object(["code": .integer(code), "message": .string(message)])
        ])
    }

    private func encode(_ value: ToolJSON) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
    }
}

package enum MCPStdioLoop {
    package static let keepAliveInterval: Duration = .seconds(20)

    package static func run(_ server: MCPServer) async {
        let writer = LineWriter()
        await serve(server, lines: standardInputLines()) { await writer.write($0) }
    }

    package static func serve(
        _ server: MCPServer,
        lines: AsyncStream<String>,
        keepAliveInterval: Duration = keepAliveInterval,
        watchFirstDelay: Duration = AgentToolListWatching.firstWatchDelay,
        write: @escaping @Sendable (Data) async -> Void
    ) async {
        let (activeLines, activeContinuation) = AsyncStream.makeStream(of: String.self)
        let forward = Task {
            for await line in lines {
                activeContinuation.yield(line)
            }
            activeContinuation.finish()
        }
        let watch = Task {
            await server.watchToolList(firstDelay: watchFirstDelay, notify: write) {
                activeContinuation.finish()
            }
        }
        defer {
            watch.cancel()
            forward.cancel()
            activeContinuation.finish()
        }
        await withDiscardingTaskGroup { group in
            for await line in activeLines {
                guard !line.allSatisfy(\.isWhitespace) else { continue }
                group.addTask {
                    let message = Data(line.utf8)
                    let keepAlive = MCPServer.progressToken(inToolCall: message).map { token in
                        Task {
                            var progress: Int64 = 0
                            while true {
                                try? await Task.sleep(for: keepAliveInterval)
                                guard !Task.isCancelled else { return }
                                progress += 1
                                await write(MCPServer.progressNotification(token: token, progress: progress))
                            }
                        }
                    }
                    let reply = await server.handle(message)
                    keepAlive?.cancel()
                    await keepAlive?.value
                    if let reply { await write(reply) }
                }
            }
        }
    }

    private static func standardInputLines() -> AsyncStream<String> {
        AsyncStream { continuation in
            let thread = Thread {
                while let line = readLine(strippingNewline: true) { continuation.yield(line) }
                continuation.finish()
            }
            thread.start()
        }
    }

    private actor LineWriter {
        func write(_ message: Data) {
            var data = message
            data.append(0x0A)
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}

extension MCPServer {
    package static func progressToken(inToolCall line: Data) -> ToolJSON? {
        guard let message = try? JSONDecoder().decode(ToolJSON.self, from: line),
              message["method"]?.stringValue == "tools/call", let id = message["id"], id != .null,
              let token = message["params"]?["_meta"]?["progressToken"] else { return nil }
        switch token {
        case .string, .integer: return token
        default: return nil
        }
    }

    package static func progressNotification(token: ToolJSON, progress: Int64) -> Data {
        let value: ToolJSON = .object([
            "jsonrpc": .string("2.0"),
            "method": .string("notifications/progress"),
            "params": .object(["progressToken": token, "progress": .integer(progress)])
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data()
    }
}

package actor MCPToolListing {
    package struct Listed: Equatable, Sendable {
        package var number: Int
        package var fingerprint: String?
        package var released: Bool = false
    }

    package private(set) var latest: Listed?
    private var waiters: [UUID: (after: Int, continuation: CheckedContinuation<Listed?, Never>)] = [:]

    package init() {}

    func listed(fingerprint: String?, released: Bool = false) {
        let listed = Listed(number: (latest?.number ?? 0) + 1, fingerprint: fingerprint, released: released)
        latest = listed
        for (id, waiter) in waiters where waiter.after < listed.number {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: listed)
        }
    }

    package func next(after number: Int) async -> Listed? {
        if let latest, latest.number > number { return latest }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    waiters[id] = (number, continuation)
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(returning: nil)
    }
}

extension MCPServer {
    package static let toolListChangedNotification = Data(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8)

    package func watchToolList(
        firstDelay: Duration = AgentToolListWatching.firstWatchDelay,
        retryDelay: Duration = .seconds(15),
        maximumRetryDelay: Duration = .seconds(300),
        minimumInterval: Duration = .seconds(2),
        notify: @escaping @Sendable (Data) async -> Void,
        onReleased: @escaping @Sendable () -> Void = {}
    ) async {
        guard var listed = await listing.next(after: 0) else { return }
        if listed.released {
            onReleased()
            return
        }
        try? await Task.sleep(for: firstDelay)
        var retry = retryDelay
        var lastTold: ContinuousClock.Instant?
        while !Task.isCancelled {
            if let latest = await listing.latest { listed = latest }
            switch await invoker.waitForToolListChange(from: listed.fingerprint) {
            case .changed:
                retry = retryDelay
                if let latest = await listing.latest, latest.number > listed.number { continue }
                if let lastTold, lastTold.duration(to: .now) < minimumInterval {
                    try? await Task.sleep(for: minimumInterval - lastTold.duration(to: .now))
                }
                guard !Task.isCancelled else { return }
                await notify(Self.toolListChangedNotification)
                lastTold = .now
                guard let next = await listing.next(after: listed.number) else { return }
                listed = next
            case .unchanged:
                retry = retryDelay
            case .unavailable:
                try? await Task.sleep(for: retry)
                retry = min(retry * 2, maximumRetryDelay)
            case .released:
                onReleased()
                return
            }
        }
    }
}
