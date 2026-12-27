import Foundation

extension MCPRegistryEntry {
    var isOutOfReach: Bool {
        if case .unavailable = reach { return true }
        return false
    }

    var need: String? {
        switch reach {
        case .signIn:
            return nil
        case .key(_, let header):
            return header.isBearer ? L10n.string("API key") : L10n.format("API key in the %@ header", header.name)
        case .local(let package):
            let runtime = switch package.kind {
            case .npm: "npx"
            case .pypi: "uvx"
            case .oci: "Docker"
            }
            return ConnectorProgramWords.runs(with: runtime, package: package.identifier)
        case .unavailable(let limitation):
            return switch limitation {
            case .oldTransport: L10n.string("Uses the old SSE transport, which Yardlet doesn't support")
            case .addressPerAccount: L10n.string("Each account has its own address: add yours by URL below")
            case .headers: L10n.string("Needs several headers: add it by URL below with a token")
            case .packageKind: L10n.string("A kind of program Yardlet doesn't run; use it in its own app")
            case .dockerOptions: L10n.string("Needs Docker options Yardlet doesn't use, such as mounting folders")
            case .nothingToRun: L10n.string("The registry gives nothing Yardlet can connect")
            }
        }
    }

    func isAdded(at addresses: Set<String>) -> Bool {
        remote.map { addresses.contains(MCPServerAddress.canonical($0.url)) } == true
    }
}

extension MCPRegistryDirectory {
    static let addressesInDirectory = Set(ConnectorPreset.all.map { MCPServerAddress.canonical($0.serverURL) })
}

extension ConnectorCenter {
    var addedAddresses: Set<String> {
        Set(connectors.map { MCPServerAddress.canonical($0.serverURL) })
    }

    func add(_ entry: MCPRegistryEntry, at url: URL, header: MCPRegistryEntry.KeyHeader?, key: String) async throws {
        let token = header == nil ? nil : key.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = try await add(name: entry.title, serverURL: url, token: token,
                                   tokenHeader: header.flatMap { $0.isBearer ? nil : $0.name },
                                   tokenPrefix: header.flatMap { $0.isBearer || $0.prefix.isEmpty ? nil : $0.prefix })
        connect(record.id)
    }

    func connect(_ suggestion: ConnectorImportSuggestion) async {
        guard let url = suggestion.serverURL,
              let record = try? await add(name: suggestion.name, serverURL: url, preset: suggestion.preset) else { return }
        connect(record.id)
    }

    func connectsAtOnce(_ suggestion: ConnectorImportSuggestion) -> Bool {
        suggestion.connectsInOneClick || (suggestion.preset?.id == "github" && canSignInToGitHub)
    }
}

extension ConnectorImportSuggestion {
    static let dismissedKey = "YardletConnectorImportDismissed"

    var preset: ConnectorPreset? {
        if case .preset(let preset) = target { return preset }
        return nil
    }

    var places: String {
        var words = [foundIn.joined(separator: ", ")]
        if case .program(_, let server, _) = target, !server.detail.isEmpty { words.append(server.detail) }
        return words.joined(separator: " · ")
    }

    func gone(from place: String) -> String { L10n.format("%@'s settings no longer have %@.", place, name) }
}
