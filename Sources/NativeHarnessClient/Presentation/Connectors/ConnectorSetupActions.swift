import Foundation

extension ConnectorCenter {
    var slackConnector: ConnectorRecord? {
        connectors.first { $0.presetID == "slack" && $0.preset != nil }
    }

    var zoomConnectors: [ConnectorRecord] {
        connectors.filter { $0.preset?.isZoom == true }
    }

    var appStoreConnectKeys: [ConnectorRecord] {
        connectors.filter { $0.localService == .appStoreConnect }
    }

    func signInToSlack(clientID: String, secret: String) async throws {
        guard let preset = ConnectorPreset.preset(id: "slack") else { return }
        let id = Self.entered(clientID)
        if let slack = slackConnector {
            if let id {
                try await useRegisteredClient(id: id, secret: Self.entered(secret), for: slack.id)
            } else {
                reconnect(slack.id)
            }
        } else if let id {
            let record = try await add(name: preset.name, serverURL: preset.serverURL,
                                       client: (id: id, secret: Self.entered(secret)), preset: preset)
            connect(record.id)
        }
    }

    func connectZoom(_ products: [ConnectorPreset], clientID: String, secret: String) async throws {
        guard let id = Self.entered(clientID) else { return }
        let secret = Self.entered(secret)
        for preset in products {
            if let existing = zoomConnectors.first(where: { $0.presetID == preset.id }) {
                try await useRegisteredClient(id: id, secret: secret, for: existing.id)
                try await finishConnecting(existing.id)
            } else {
                let record = try await add(name: preset.name, serverURL: preset.serverURL,
                                           client: (id: id, secret: secret), preset: preset)
                connect(record.id)
                try await finishConnecting(record.id)
            }
        }
    }

    func connectAppStoreConnect(keyFile: URL, keyID: String, issuerID: String?) async throws {
        let pem: String
        do {
            pem = try await Task.detached(priority: .userInitiated) { try String(contentsOf: keyFile, encoding: .utf8) }.value
        } catch let failure as CocoaError where failure.code == .fileReadNoPermission || failure.code == .fileReadNoSuchFile {
            throw ConnectorSetupProblem.unreadableKeyFile
        }
        let record = try await addAppStoreConnectKey(privateKey: pem, keyID: keyID, issuerID: issuerID)
        try await finishConnecting(record.id)
    }

    private func finishConnecting(_ id: UUID) async throws {
        await waitForConnection(id)
        guard record(id)?.status == .connected, failures[id] == nil else {
            throw ConnectorSetupProblem.refused(failures[id] ?? ConnectorSettingsState.notConnected.word)
        }
    }

    private static func entered(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

enum ConnectorSetupProblem: LocalizedError, Equatable {
    case unreadableKeyFile
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .unreadableKeyFile: L10n.string("Yardlet couldn't read that file. Choose it again.")
        case .refused(let reason): reason
        }
    }
}
