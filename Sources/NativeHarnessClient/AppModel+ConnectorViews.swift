import Foundation
import YardletAgentTools

extension AppModel {
    func connectorViewHost(for taskID: UUID) -> ConnectorViewHost? {
        guard let center = connectorCenter else { return nil }
        if let host = connectorViewHosts[taskID] { return host }
        let host = ConnectorViewHost(
            taskID: taskID, center: center,
            context: { [weak self] in
                let session = self?.store.sessions.first { $0.id == taskID }
                return ConnectorToolContext(
                    taskID: taskID,
                    scope: self?.connectorScopeBySessionID[taskID],
                    workspaceRoots: session.map { [$0.workspaceURL] + $0.additionalRootURLs } ?? [])
            },
            ask: { [weak self] connector, tool, arguments in
                await self?.askAboutViewCall(in: taskID, connector: connector, tool: tool, arguments: arguments) ?? false
            })
        if store.sessions.contains(where: { $0.id == taskID }) { connectorViewHosts[taskID] = host }
        return host
    }

    func askAboutViewCall(in taskID: UUID, connector: String, tool: String, arguments: ToolJSON) async -> Bool {
        let request = PermissionRequest(
            id: SessionToolApproval.idPrefix + UUID().uuidString.lowercased(),
            title: L10n.format("Allow the %@ view to %@?", connector, ConnectorToolLabels.spaced(tool)),
            detail: JSONValue(arguments).readableText ?? "",
            command: nil)
        return await sessionTools.ask(request, in: taskID) { [weak self] in
            self?.sessionToolApprovalsChanged(in: taskID)
        }
    }
}
