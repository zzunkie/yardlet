import Foundation
import YardletAgentTools

@MainActor
final class ConnectorViewHost {
    let taskID: UUID
    private weak var center: ConnectorCenter?
    private let context: @MainActor () -> ConnectorToolContext
    private let ask: @MainActor (_ connector: String, _ tool: String, _ arguments: ToolJSON) async -> Bool

    init(taskID: UUID, center: ConnectorCenter, context: @escaping @MainActor () -> ConnectorToolContext,
         ask: @escaping @MainActor (_ connector: String, _ tool: String, _ arguments: ToolJSON) async -> Bool) {
        self.taskID = taskID
        self.center = center
        self.context = context
        self.ask = ask
    }

    func result(for view: ConversationConnectorView) -> ToolJSON? {
        if let kept = center?.appCalls.result(task: taskID, tool: view.tool, arguments: view.arguments) { return kept }
        return view.readOnly ? view.harnessResult : nil
    }

    func load(_ view: ConversationConnectorView, openLink: @escaping @MainActor (URL) -> Void) async throws
        -> (view: MCPAppView, host: MCPAppBridge.Host) {
        guard let center, let result = result(for: view) else { throw MCPAppViewFailure.noView }
        let (read, tool) = try await center.appView(forTool: view.tool)
        let viewTool = view.tool
        let host = MCPAppBridge.Host(
            tool: tool, arguments: view.arguments ?? .object([:]), result: result, version: center.clientVersion,
            callTool: { [weak self] name, arguments in
                guard let self, let center = self.center else { throw MCPAppViewFailure.noView }
                return try await center.callFromView(viewTool: viewTool, tool: name, arguments: arguments,
                                                     context: self.context(), ask: self.ask)
            },
            readResource: { [weak self] uri in
                guard let center = self?.center else { throw MCPAppViewFailure.noView }
                return try await center.readFromView(viewTool: viewTool, uri: uri)
            },
            openLink: openLink
        )
        return (read, host)
    }
}
