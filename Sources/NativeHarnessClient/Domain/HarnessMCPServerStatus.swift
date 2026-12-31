import Foundation

struct HarnessMCPServerStatus: Equatable, Sendable, Identifiable {
    enum State: String, Equatable, Sendable {
        case connected
        case pending
        case needsAuthentication
        case failed
        case disabled
    }

    var name: String
    var state: State
    var toolCount: Int?
    var failure: String?

    var id: String { name }

    init(name: String, state: State, toolCount: Int? = nil, failure: String? = nil) {
        self.name = name
        self.state = state
        self.toolCount = toolCount
        self.failure = state == .failed ? Self.words(failure) : nil
    }

    private static let longestFailure = 300

    private static func words(_ failure: String?) -> String? {
        let words = failure?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return words.isEmpty ? nil : words.count > longestFailure ? words.prefix(longestFailure) + "…" : words
    }

    var needsAttention: Bool { state == .failed || state == .needsAuthentication }
}

protocol HarnessMCPServerStatusReading: Actor {
    func mcpServers(for session: HarnessSessionHandle) async throws -> [HarnessMCPServerStatus]
    func reportedMCPServers(for localSessionID: UUID) async -> [HarnessMCPServerStatus]?
}

enum ClaudeMCPServers {
    static func mcpStatusRequest(id: String) -> JSONValue {
        .object(["type": .string("control_request"), "request_id": .string(id),
                 "request": .object(["subtype": .string("mcp_status")])])
    }

    static func fromInit(_ frame: JSONValue) -> [HarnessMCPServerStatus]? {
        guard frame["type"]?.stringValue == "system", frame["subtype"]?.stringValue == "init",
              frame["parent_tool_use_id"]?.stringValue?.isEmpty != false,
              let servers = frame["mcp_servers"]?.arrayValue else { return nil }
        return decode(servers)
    }

    static func fromStatus(_ response: JSONValue) -> [HarnessMCPServerStatus]? {
        guard let servers = response["mcpServers"]?.arrayValue else { return nil }
        return decode(servers)
    }

    private static func decode(_ rows: [JSONValue]) -> [HarnessMCPServerStatus] {
        rows.compactMap { row in
            guard let name = row["name"]?.stringValue, !name.isEmpty else { return nil }
            let state: HarnessMCPServerStatus.State = switch row["status"]?.stringValue {
            case "connected": .connected
            case "failed": .failed
            case "needs-auth": .needsAuthentication
            case "disabled": .disabled
            default: .pending
            }
            let tools = row["tools"]?.arrayValue?.count
            return HarnessMCPServerStatus(name: name, state: state, toolCount: state == .connected ? tools : nil,
                                          failure: row["error"]?.stringValue)
        }
    }
}

enum CodexMCPServers {
    static func listParams(threadID: String?, cursor: String?) -> JSONValue {
        var params: [String: JSONValue] = [
            "cursor": cursor.map(JSONValue.string) ?? .null, "limit": .integer(100),
            "detail": .string("toolsAndAuthOnly")
        ]
        if let threadID { params["threadId"] = .string(threadID) }
        return .object(params)
    }

    static func decode(_ result: JSONValue) -> (servers: [HarnessMCPServerStatus], nextCursor: String?) {
        let servers: [HarnessMCPServerStatus] = (result["data"]?.arrayValue ?? []).compactMap { row in
            guard let name = row["name"]?.stringValue, !name.isEmpty else { return nil }
            let tools = row["tools"]?.objectValue?.count ?? row["tools"]?.arrayValue?.count
            let hasError = row["toolsError"].map { $0 != .null } ?? false
            let state: HarnessMCPServerStatus.State
            switch row["runtimeStatus"]?.stringValue {
            case "connected": state = .connected
            case "starting", "notStarted": state = .pending
            case "authenticationRequired": state = .needsAuthentication
            case "failed", "cancelled": state = .failed
            case "disabled": state = .disabled
            default:
                if row["authStatus"]?.stringValue == "notLoggedIn" { state = .needsAuthentication }
                else if hasError { state = .failed }
                else { state = .connected }
            }
            return HarnessMCPServerStatus(name: name, state: state, toolCount: state == .connected ? tools : nil,
                                          failure: row["toolsError"]?.stringValue)
        }
        return (servers, result["nextCursor"]?.stringValue)
    }
}
