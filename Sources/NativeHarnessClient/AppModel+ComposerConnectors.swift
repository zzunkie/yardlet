import Foundation

extension AppModel {
    func composerConnectorList(for session: SessionRecord, slot: ComposerConnectorsSlot?) -> ComposerConnectorList? {
        let center = connectorCenter
        let scope = connectorScopeBySessionID[session.id] ?? ConnectorTaskScope(harness: session.harness)
        return ComposerConnectorList.make(slot, connectors: center?.agentConnectors ?? [],
                                          taskState: { center?.state(of: $0, inTask: session.id, scope: scope) ?? .on },
                                          isOn: { center?.isOn($0.id) ?? true },
                                          standInServerNames: Set(scope.leftOutNativeServers.map(\.name)))
    }
}
