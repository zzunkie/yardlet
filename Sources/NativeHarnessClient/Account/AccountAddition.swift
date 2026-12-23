import Foundation

@MainActor
struct AccountAddition {
    static let piProviders: [(id: String, title: String)] = [
        ("anthropic", "Anthropic"), ("openai-codex", "OpenAI / ChatGPT"), ("github-copilot", "GitHub Copilot"),
        ("openai", "OpenAI API"), ("google", "Google Gemini"), ("openrouter", "OpenRouter")
    ]

    var harness: HarnessKind
    var name = ""
    var providerID = ""
    var home: URL?

    static func harnesses(runtimeSelections: RuntimeSelectionStore) -> [HarnessKind] {
        HarnessCatalog.builtIns.map(\.id).filter {
            HarnessConnectionCapabilities.capabilities(for: $0).supportsSeparateHome && runtimeSelections.knownURL(for: $0) != nil
        }
    }

    var takesProvider: Bool { harness == .pi }

    func isFor(_ harness: HarnessKind) -> Bool { self.harness == harness }

    var linkNote: String? {
        harness == .claudeCode && home == nil && !FileLinks.linksFiles ? AccountHomeSharing.fileLinkNote : nil
    }

    func canAdd(runtimeSelections: RuntimeSelectionStore) -> Bool {
        runtimeSelections.knownURL(for: harness) != nil && !(takesProvider && providerID.isEmpty && home == nil)
    }

    func save(to store: ProviderConnectionStore) throws -> ProviderConnection {
        let root = try home ?? store.makeAccountHome(for: harness)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try store.add(name: label.isEmpty ? harness.displayName : label, harness: harness, home: root,
                             providerID: takesProvider && !providerID.isEmpty ? providerID : nil)
    }

    static func select(_ connection: ProviderConnection, in store: ProviderConnectionStore,
                       runtimeSelections: RuntimeSelectionStore) async -> Bool {
        await store.inspectRegistrations(for: connection.harness, runtimeSelections: runtimeSelections)
        guard store.connections.contains(connection) else { return false }
        store.selection[connection.harness] = store.startConnection(connection)?.id
        return true
    }
}
