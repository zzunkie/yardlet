import Foundation
import Observation
import YardletAgentTools

enum ExternalAgentBridgePreference {
    static let key = "YardletExternalAgentBridge"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? false
    }
}

struct ExternalAgentApproval: Identifiable, Equatable, Sendable {
    let id: UUID
    let client: String
    let tool: String
    let target: String
    let preview: String

    var title: String {
        tool == SessionToolCatalog.createTask
            ? L10n.format("“%@” wants to start a task", client)
            : L10n.format("“%@” wants to message a task", client)
    }

    var message: String {
        [target, preview, L10n.format("Denied automatically in %lld minutes if you don't answer.",
                                      Int64(ExternalAgentToolCatalog.approvalMinutes))]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct ExternalAgentApprovalCard: Equatable, Sendable {
    var target: String
    var preview: String
    var arguments: ToolJSON?
}

@MainActor
protocol ExternalAgentHosting: AnyObject {
    func externalAgentApprovalCard(tool: String, arguments: ToolJSON, client: String,
                                   callerID: UUID) async -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal>
    func callExternalAgentTool(named name: String, arguments: ToolJSON, client: String, callerID: UUID) async
        -> AgentToolResult
    func externalAgentApprovalsChanged(added: ExternalAgentApproval?, removed: [UUID],
                                       isPending: @escaping @MainActor (UUID) -> Bool)
}

struct ExternalAgentRefusal: Error, Equatable, Sendable {
    var result: AgentToolResult
}

@MainActor
protocol ExternalAgentListening: AnyObject {
    func stop()
}

#if canImport(Darwin) || canImport(Glibc)
extension UnixSocketListener: ExternalAgentListening {}
#elseif os(Windows)
extension WindowsExternalAgentListener: ExternalAgentListening {}
#endif

@MainActor
@Observable
final class ExternalAgentBridge {
    struct Environment {
        var directory: URL
        var defaults: UserDefaults = .yardlet
        var helperPath: String?
        var approvalTimeout: Duration = .seconds(ExternalAgentToolCatalog.approvalMinutes * 60)
        var maximumPendingPerClient = 5
        var maximumPending = 10
        var listen: @MainActor (_ path: String, _ handler: @escaping @Sendable (Data, Int32?) async -> Data) throws
            -> any ExternalAgentListening
    }

    private(set) var isOn: Bool
    private(set) var approvals: [ExternalAgentApproval] = []
    private(set) var problem: String?

    @ObservationIgnored weak var host: (any ExternalAgentHosting)?
    @ObservationIgnored var vaultValues: @MainActor () -> VaultScrubList = { VaultScrubList() }
    @ObservationIgnored let environment: Environment
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listener: (any ExternalAgentListening)?
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored private var expiries: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var callerIDs: [String: UUID] = [:]

    init(environment: Environment) {
        self.environment = environment
        isOn = ExternalAgentBridgePreference.isOn(in: environment.defaults)
    }

    var socketURL: URL { environment.directory.appending(path: ExternalAgentToolCatalog.socketName) }
    var tokenURL: URL { environment.directory.appending(path: ExternalAgentToolCatalog.tokenName) }

    func start() {
        if isOn { open(keepingToken: true) }
    }

    func setOn(_ on: Bool) {
        guard on != isOn || (on && listener == nil) else { return }
        environment.defaults.set(on, forKey: ExternalAgentBridgePreference.key)
        isOn = on
        if on {
            open()
        } else {
            close()
            removeTraces()
        }
    }

    func rotateToken() {
        guard isOn else { return }
        guard listener != nil else { return open() }
        generation += 1
        denyAll()
        callerIDs = [:]
        do {
            try Self.preparePrivateDirectory(environment.directory)
            token = try Self.writeNewToken(to: tokenURL, directory: environment.directory)
            problem = nil
        } catch {
            token = nil
            problem = error.localizedDescription
        }
    }

    func shutDown() {
        listener?.stop()
        listener = nil
        denyAll()
    }

    func answer(_ id: UUID, allow: Bool) {
        finish(id, allowed: allow)
    }

    func command(client: String) -> String {
        let helper = environment.helperPath ?? AgentToolEnvironment.executableName
        return Self.shellQuoted(helper) + " \(ExternalAgentToolCatalog.clientFlag) " + Self.shellQuoted(client)
    }

    func configuration(client: String) -> String {
        let helper = environment.helperPath ?? AgentToolEnvironment.executableName
        let server: ToolJSON = .object([
            "command": .string(helper),
            "args": .array([.string(ExternalAgentToolCatalog.clientFlag), .string(client)])
        ])
        let document: ToolJSON = .object(["mcpServers": .object([AgentToolEnvironment.serverName: server])])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(document)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    private static func shellQuoted(_ text: String) -> String {
        #if os(Windows)
        guard text.contains(where: { !($0.isLetter || $0.isNumber || #"\/:._-"#.contains($0)) }) else { return text }
        return "\"\(text)\""
        #else
        guard text.contains(where: { !($0.isLetter || $0.isNumber || "/._-".contains($0)) }) else { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        #endif
    }

    private func open(keepingToken: Bool = false) {
        generation += 1
        do {
            try Self.preparePrivateDirectory(environment.directory)
            token = try (keepingToken ? Self.keptToken(at: tokenURL) : nil)
                ?? Self.writeNewToken(to: tokenURL, directory: environment.directory)
            listener?.stop()
            listener = try environment.listen(socketURL.path(percentEncoded: false)) { [weak self] body, peer in
                guard let self else { return Data() }
                return await self.respond(to: body, peer: peer)
            }
            problem = nil
        } catch {
            listener?.stop()
            listener = nil
            token = nil
            problem = error.localizedDescription
        }
    }

    private func close() {
        generation += 1
        problem = nil
        token = nil
        callerIDs = [:]
        listener?.stop()
        listener = nil
        denyAll()
    }

    private func removeTraces() {
        let directory = environment.directory
        var path = directory.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory
        else { return }
        for name in [ExternalAgentToolCatalog.socketName, ExternalAgentToolCatalog.tokenName] {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func preparePrivateDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        #if canImport(Darwin) || canImport(Glibc)
        var path = directory.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        try UnixDomainSocket.preparePrivateDirectory(path)
        #elseif os(Windows)
        try WindowsPrivateFolder.prepare(directory.path(percentEncoded: false))
        #else
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #endif
    }

    static func keptToken(at url: URL) -> String? {
        let path = url.path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              isPrivate(path, attributes),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.count == 64 && token.allSatisfy(\.isHexDigit) ? token : nil
    }

    private static func isPrivate(_ path: String, _ attributes: [FileAttributeKey: Any]) -> Bool {
        #if canImport(Darwin) || canImport(Glibc)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600
            && (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        #elseif os(Windows)
        return WindowsPrivateFolder.isPrivate(path)
        #else
        return false
        #endif
    }

    static func writeNewToken(to url: URL, directory: URL) throws -> String {
        let token = AgentToolBroker.newToken()
        let path = url.path(percentEncoded: false)
        #if os(Windows)
        try WindowsPrivateFolder.write(Data((token + "\n").utf8), to: path)
        return token
        #else
        let staged = directory.appending(path: ".\(ExternalAgentToolCatalog.tokenName)-\(UUID().uuidString)")
        let stagedPath = staged.path(percentEncoded: false)
        guard FileManager.default.createFile(atPath: stagedPath, contents: Data((token + "\n").utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedPath)
            #if canImport(Darwin)
            var excluded = staged
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            #endif
            #if canImport(Darwin) || canImport(Glibc)
            guard rename(stagedPath, path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
            }
            #else
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
            #endif
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        return token
        #endif
    }

    func respond(to body: Data, peer: Int32? = nil) async -> Data {
        guard let call = try? JSONDecoder().decode(AgentToolCall.self, from: body) else {
            return Self.encode(AgentToolResult.error("Yardlet could not read this tool call."))
        }
        let started = generation
        guard isOn, let token else { return Self.encode(ExternalAgentToolCatalog.bridgeOff) }
        guard AgentToolBroker.constantTimeEqual(token, call.token) else { return Self.encode(Self.unrecognizedToken) }
        guard let client = ExternalAgentToolCatalog.client(inSession: call.session) else {
            return Self.encode(Self.invalidClient)
        }
        switch call.method {
        case AgentToolCall.listMethod?:
            let tools = ExternalAgentToolCatalog.tools.map(\.json)
            return Self.encode(AgentToolList(tools: tools, fingerprint: AgentToolListWatching.fingerprint(of: tools)))
        case AgentToolCall.watchMethod?:
            return Self.encode(AgentToolListWatchReply(changed: false))
        default:
            return Self.encode(await run(call, client: client, generation: started))
        }
    }

    private func run(_ call: AgentToolCall, client: String, generation started: Int) async -> AgentToolResult {
        guard ExternalAgentToolCatalog.toolNames.contains(call.tool) else {
            return ExternalAgentToolCatalog.unavailable(call.tool)
        }
        if let failure = ExternalAgentToolCatalog.unexpectedArguments(tool: call.tool, arguments: call.arguments) {
            return failure
        }
        guard let host else { return .failure("Yardlet is still starting.", .unreachable, retry: .later) }
        let callerID = callerIDs[client] ?? UUID()
        callerIDs[client] = callerID
        var arguments = call.arguments
        if ExternalAgentToolCatalog.writeToolNames.contains(call.tool) {
            guard roomToAsk(for: client) else { return Self.tooManyWaiting }
            let card: ExternalAgentApprovalCard
            switch await host.externalAgentApprovalCard(tool: call.tool, arguments: call.arguments, client: client,
                                                        callerID: callerID) {
            case let .success(value): card = value
            case let .failure(refusal): return await scrubbed(refusal.result)
            }
            guard stillOpen(since: started) else { return ExternalAgentToolCatalog.bridgeOff }
            guard roomToAsk(for: client) else { return Self.tooManyWaiting }
            guard await ask(client: client, tool: call.tool, card: card), !Task.isCancelled else {
                return .failure("Not done: the person denied it, or did not answer within "
                    + "\(ExternalAgentToolCatalog.approvalMinutes) minutes.", .refused, retry: .no)
            }
            guard stillOpen(since: started) else { return ExternalAgentToolCatalog.bridgeOff }
            arguments = card.arguments ?? arguments
        }
        let result = await host.callExternalAgentTool(named: call.tool, arguments: arguments, client: client,
                                                      callerID: callerID)
        guard ExternalAgentToolCatalog.writeToolNames.contains(call.tool) || stillOpen(since: started) else {
            return ExternalAgentToolCatalog.bridgeOff
        }
        return await scrubbed(result)
    }

    private func roomToAsk(for client: String) -> Bool {
        approvals.count < environment.maximumPending
            && approvals.count(where: { $0.client == client }) < environment.maximumPendingPerClient
    }

    private static let tooManyWaiting = AgentToolResult.failure(
        "Not done: too many requests already wait for the person. Try again once they answer.", .refused, retry: .later)

    private func stillOpen(since started: Int) -> Bool {
        isOn && token != nil && generation == started
    }

    private func ask(client: String, tool: String, card: ExternalAgentApprovalCard) async -> Bool {
        let id = UUID()
        let timeout = environment.approvalTimeout
        let approval = ExternalAgentApproval(id: id, client: client, tool: tool, target: card.target,
                                             preview: card.preview)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: false) }
                waiters[id] = continuation
                approvals.append(approval)
                expiries[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.finish(id, allowed: false)
                }
                host?.externalAgentApprovalsChanged(added: approval, removed: [], isPending: pendingCheck)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, allowed: false) }
        }
    }

    private func finish(_ id: UUID, allowed: Bool) {
        expiries.removeValue(forKey: id)?.cancel()
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        approvals.removeAll { $0.id == id }
        host?.externalAgentApprovalsChanged(added: nil, removed: [id], isPending: pendingCheck)
        waiter.resume(returning: allowed)
    }

    private var pendingCheck: @MainActor (UUID) -> Bool {
        { [weak self] id in self?.waiters[id] != nil }
    }

    private func denyAll() {
        for id in approvals.map(\.id) { finish(id, allowed: false) }
    }

    private func scrubbed(_ result: AgentToolResult) async -> AgentToolResult {
        await BrowserAgentScrub(vault: vaultValues(), hidesCredentials: true).result(result)
    }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static let unrecognizedToken = AgentToolResult.failure(
        "Yardlet does not recognise this external agent's token. The token changes when the bridge is turned on "
            + "again or rotated in Settings → Connectors.", .refused, retry: .no)

    static let invalidClient = AgentToolResult.failure(
        "Yardlet refused this call: the external agent's name must be 1 to "
            + "\(ExternalAgentToolCatalog.maximumNameLength) ASCII letters, digits, spaces or - _ . ( ).",
        .invalidArguments, retry: .no)
}
